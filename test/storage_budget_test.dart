import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:video_converter/diagnostics/diagnostic_report.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/storage/storage_budget.dart';

import 'video_plan_test.dart' show FakeRuntime, videoInfo;

class CapacityRuntime extends FakeRuntime {
  CapacityRuntime(super.sizes);
  int free = 1 << 40, cancelCalls = 0;
  Object? queryError;
  Future<NativeCommandResult> Function(List<String>)? operation;
  void Function()? onCancel;
  @override
  Future<int> availableBytes(Directory directory) async {
    if (queryError != null) throw queryError!;
    return free;
  }

  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) =>
      operation?.call(arguments) ??
      super.execute(arguments, duration: duration, onProgress: onProgress);
  @override
  Future<void> cancel() async {
    cancelCalls++;
    onCancel?.call();
  }
}

class FullRecordStore extends JobStore {
  FullRecordStore(super.root);
  bool full = false;
  @override
  Future<void> save(JobRecord record) async {
    if (full) {
      throw const FileSystemException(
        'synthetic metadata full',
        '',
        OSError('full', 28),
      );
    }
    await super.save(record);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, output;
  late File input;
  setUp(() async {
    final base = await Directory('.build/storage-budget-tests')
        .create(recursive: true);
    root = (await base.createTemp('case-')).absolute;
    input = await File(p.join(root.path, 'source.mp4'))
        .writeAsBytes([1, 2, 3, 4]);
    output = Directory(p.join(root.path, 'results'));
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  Matcher code(MediaError value) =>
      throwsA(isA<MediaFailure>().having((e) => e.code, 'code', value));
  Future<void> preserved() async {
    expect(await input.readAsBytes(), [1, 2, 3, 4]);
    if (await output.exists()) expect(await output.list().toList(), isEmpty);
  }

  test('working estimate includes both streams, mux headroom and reserve without integer overflow', () {
    expect(
      StorageBudget.conversionBytes(const Duration(seconds: 3), 2128000),
      2 * 798000 + 2 * 1024 * 1024 + StorageBudget.reserveBytes,
    );
    expect(
      () => StorageBudget.conversionBytes(
        const Duration(microseconds: 0x7fffffffffffffff),
        0x7fffffffffffffff,
      ),
      code(MediaError.unsupportedProfile),
    );
    expect(
      () => StorageBudget.require(-1, 1),
      code(MediaError.storageUnavailable),
    );
    expect(
      () => StorageBudget.require(0, 1),
      code(MediaError.insufficientStorage),
    );
  });
  test(
    'video reserves three times the payload, audio two; both stay exact',
    () {
      const duration = Duration(seconds: 3);
      const bitrate = 2128000;
      const payload = 798000;
      const fixed = 2 * 1024 * 1024 + StorageBudget.reserveBytes;
      expect(StorageBudget.audioPayloadFactor, 2);
      expect(StorageBudget.videoPayloadFactor, 3);
      expect(
        StorageBudget.conversionBytes(
          duration,
          bitrate,
          payloadFactor: StorageBudget.videoPayloadFactor,
        ),
        3 * payload + fixed,
      );
      // The retained worst case is 2.62x the estimate, which is the payload
      // plus 3% container. Three times covers it; two times did not.
      const worst = payload * 1.03 * 2.62;
      expect(2 * payload, lessThan(worst));
      expect(3 * payload, greaterThan(worst));
    },
  );
  test(
    'video admission needs three times the payload before encoding starts',
    () async {
      final plan = VideoPlan.create(
        videoInfo(),
        const VideoSettings(),
        VideoEncoder.mediaCodec,
      );
      final required = StorageBudget.conversionBytes(
        plan.duration,
        plan.videoBitrate + plan.audioBitrate,
        payloadFactor: StorageBudget.videoPayloadFactor,
      );
      final twice = StorageBudget.conversionBytes(
        plan.duration,
        plan.videoBitrate + plan.audioBitrate,
      );
      expect(required, greaterThan(twice));
      // Enough for the old two-times reserve, short of the three-times one.
      final runtime = CapacityRuntime([200000])..free = required - 1;
      final engine = FfmpegMediaEngine(runtime: runtime);
      await expectLater(
        engine.convertVideo(input: input, outputDirectory: output),
        code(MediaError.insufficientStorage),
      );
      expect(runtime.encodeCount, 0);
      await preserved();
      // Space is queried fresh for the next explicit attempt.
      runtime.free = required;
      expect(
        (await engine.convertVideo(
          input: input,
          outputDirectory: output,
        )).bytes,
        200000,
      );
    },
  );
  test(
    'insufficient admission never starts encoding or creates a pending result',
    () async {
      final runtime = CapacityRuntime([200000])
        ..free = StorageBudget.reserveBytes;
      final engine = FfmpegMediaEngine(runtime: runtime);
      await expectLater(
        engine.convertVideo(input: input, outputDirectory: output),
        code(MediaError.insufficientStorage),
      );
      expect(runtime.encodeCount, 0);
      expect(runtime.cancelCalls, 0);
      await preserved();
    },
  );
  test(
    'unknown capacity is distinct; a new explicit attempt can succeed',
    () async {
      final runtime = CapacityRuntime([200000])
        ..queryError = const MediaFailure(MediaError.storageUnavailable);
      final engine = FfmpegMediaEngine(runtime: runtime);
      await expectLater(
        engine.convertVideo(input: input, outputDirectory: output),
        code(MediaError.storageUnavailable),
      );
      await preserved();
      runtime.queryError = null;
      expect(
        (await engine.convertVideo(
          input: input,
          outputDirectory: output,
        )).bytes,
        200000,
      );
    },
  );
  test('pressure during native encode stops the worker, removes pending output and cannot cancel a later operation', () async {
    final runtime = CapacityRuntime([200000]);
    final started = Completer<void>(),
        stopped = Completer<NativeCommandResult>();
    runtime.operation = (args) async {
      await File(args.last).writeAsBytes([9]);
      started.complete();
      final result = await stopped.future;
      if (result.code == 255) throw const MediaFailure(MediaError.canceled);
      return result;
    };
    runtime.onCancel = () {
      if (!stopped.isCompleted) {
        stopped.complete(const NativeCommandResult(255));
      }
    };
    final engine = FfmpegMediaEngine(runtime: runtime);
    final running = engine.convertVideo(input: input, outputDirectory: output);
    final assertion = expectLater(
      running,
      code(MediaError.insufficientStorage),
    );
    await started.future;
    runtime.free = 0;
    await assertion;
    expect(runtime.cancelCalls, 1);
    await preserved();
    runtime.free = 1 << 40;
    runtime.operation = null;
    runtime.onCancel = null;
    await engine.convertVideo(input: input, outputDirectory: output);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(runtime.cancelCalls, 1);
  });
  test('a correction rechecks newly available capacity after removing its first candidate', () async {
    final runtime = CapacityRuntime([600000, 200000]);
    runtime.operation = (args) async {
      runtime.operation = null;
      final result = await runtime.execute(args);
      runtime.free = StorageBudget.reserveBytes + 1;
      return result;
    };
    final engine = FfmpegMediaEngine(runtime: runtime);
    await expectLater(
      engine.convertVideo(
        input: input,
        outputDirectory: output,
        settings: const VideoSettings(targetBytes: 250000),
      ),
      code(MediaError.insufficientStorage),
    );
    expect(runtime.encodeCount, 1);
    await preserved();
  });
  test(
    'storage pressure during full decode cannot publish a plausible result',
    () async {
      final runtime = CapacityRuntime([200000]);
      final stopped = Completer<NativeCommandResult>();
      runtime.operation = (args) async {
        if (args.last == '-') {
          runtime.free = 0;
          return stopped.future;
        }
        runtime.operation = null;
        final result = await runtime.execute(args);
        runtime.operation = (args) async {
          runtime.free = 0;
          return stopped.future;
        };
        return result;
      };
      runtime.onCancel = () {
        if (!stopped.isCompleted) {
          stopped.complete(const NativeCommandResult(255));
        }
      };
      await expectLater(
        FfmpegMediaEngine(runtime: runtime)
            .convertVideo(input: input, outputDirectory: output),
        code(MediaError.insufficientStorage),
      );
      expect(runtime.cancelCalls, 1);
      await preserved();
    },
  );
  test('typed filesystem errno and native failed-write diagnostics use the storage category', () async {
    final runtime = CapacityRuntime([])
      ..operation = (_) async => throw const FileSystemException(
        'synthetic write',
        '',
        OSError('full', 28),
      );
    await expectLater(
      FfmpegMediaEngine(runtime: runtime)
          .convertVideo(input: input, outputDirectory: output),
      code(MediaError.insufficientStorage),
    );
    await preserved();
    runtime.operation = (_) async => const NativeCommandResult(
      1,
      '[out#0/mp4] Error muxing a packet: No space left on device\n',
    );
    await expectLater(
      FfmpegMediaEngine(runtime: runtime)
          .convertVideo(input: input, outputDirectory: output),
      code(MediaError.insufficientStorage),
    );
    await preserved();
    runtime.operation = (_) async => const NativeCommandResult(
      1,
      'Cannot read input /private/No space left on device',
    );
    await expectLater(
      FfmpegMediaEngine(runtime: runtime)
          .convertVideo(input: input, outputDirectory: output),
      code(MediaError.processingFailed),
    );
  });
  test(
    'closing the watch drains in-flight capacity and cancellation callbacks',
    () async {
      final reading = Completer<void>(),
          capacity = Completer<int>(),
          cancellation = Completer<void>();
      var cancels = 0;
      final watch = StorageWatch(
        interval: const Duration(milliseconds: 1),
        available: () {
          reading.complete();
          return capacity.future;
        },
        cancel: () {
          cancels++;
          return cancellation.future;
        },
      );
      watch.start();
      await reading.future;
      var closed = false;
      final closing = watch.close().then((_) => closed = true);
      capacity.complete(0);
      await Future<void>.delayed(Duration.zero);
      expect(cancels, 1);
      expect(closed, isFalse);
      cancellation.complete();
      await closing;
      expect(watch.failure, MediaError.insufficientStorage);
      expect(closed, isTrue);
    },
  );
  test('native capacity missing, negative or inaccessible is never treated as a free-space measurement', () async {
    const channel = MethodChannel('video_converter/media_platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final response in [null, -1]) {
      messenger.setMockMethodCallHandler(channel, (call) async => response);
      await expectLater(
        FfmpegRuntime().availableBytes(root),
        code(MediaError.storageUnavailable),
      );
    }
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(
        code: 'permissionDenied',
        message: 'PRIVATE-PATH',
      ),
    );
    await expectLater(
      FfmpegRuntime().availableBytes(root),
      code(MediaError.storageUnavailable),
    );
    messenger.setMockMethodCallHandler(channel, null);
  });
  test('metadata ENOSPC before admission and during a job revision remains retryable with a typed error', () async {
    final store = FullRecordStore(root)..full = true;
    final controller = JobController(
      store,
      FfmpegMediaEngine(runtime: CapacityRuntime([200000])),
    );
    await expectLater(
      controller.createAndRun(input, const JobRequest.video(VideoSettings())),
      code(MediaError.insufficientStorage),
    );
    expect(controller.isRunning, isFalse);
    await preserved();
    store.full = false;
    final ready = await store.create(
      input,
      const JobRequest.video(VideoSettings()),
    );
    await controller.initialize();
    store.full = true;
    await expectLater(
      controller.run(ready.id),
      code(MediaError.insufficientStorage),
    );
    expect(controller.isRunning, isFalse);
    expect((await store.load(ready.id)).state, JobState.ready);
    store.full = false;
    await controller.initialize();
    expect(controller.records.single.state, JobState.ready);
    controller.dispose();
  });

  test('capacity-derived failures and operation summaries stay out of generated reports', () {
    final jobs = [
      for (final error in [
        MediaError.insufficientStorage,
        MediaError.storageUnavailable,
      ])
        JobRecord(
          id: error.name,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          request: const JobRequest.audio(AudioTarget.mp3),
          inputPath: 'private',
          sourceBytes: 42,
          sourceSha256: 'private',
          state: JobState.failed,
          error: error,
        ),
    ];
    final report = DiagnosticReport.build(
      const DiagnosticEnvironment('ios', '26.4', '1.0.0', '1'),
      null,
      jobs,
    );
    expect(report, isNot(contains('insufficientStorage')));
    expect(report, isNot(contains('storageUnavailable')));
    expect(report, contains('"states": {}'));
    expect(report, contains('"types": {}'));
  });
}
