import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';

import 'video_plan_test.dart' show FakeRuntime;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File input;
  late Lease lease;
  setUp(() async {
    final parent = await Directory('.build/lifecycle-tests')
        .create(recursive: true);
    root = (await parent.createTemp('case-')).absolute;
    input = await File('${root.path}/inputs/source.mp4')
        .create(recursive: true);
    await input.writeAsBytes([1, 2, 3, 4]);
    lease = Lease();
  });
  tearDown(() => root.delete(recursive: true));
  JobController jobs(FakeRuntime runtime, {JobStore? store}) => JobController(
    store ?? JobStore(root),
    FfmpegMediaEngine(runtime: runtime),
    lifecycle: lease,
  );
  const request = JobRequest.video(VideoSettings());

  test('a committed oversized alternative keeps cap failure ahead of a late OS interruption', () async {
    final runtime = FakeRuntime([420000]);
    lease.queryReason = ProcessingStop.interrupted;
    final controller = jobs(runtime);
    try {
      await controller.initialize();
      await expectLater(
        controller.createAndRun(
          input,
          const JobRequest.video(
            VideoSettings(
              videoBitrate: 64000,
              targetBytes: 300000,
              retainOversized: true,
            ),
          ),
        ),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.targetUnreachable,
          ),
        ),
      );
      final record = controller.records.single;
      expect(record.state, JobState.failed);
      expect(record.error, MediaError.targetUnreachable);
      expect(record.oversizedBytes, 420000);
      expect(record.resultPath, isNull);
      expect(await controller.store.oversizedArtifact(record), isNotNull);
      expect(lease.success, isFalse);
      expect(await input.readAsBytes(), [1, 2, 3, 4]);
    } finally {
      controller.dispose();
    }
  });

  test(
    'target-size correction uses a bounded two-pass system-progress budget',
    () async {
      final runtime = FakeRuntime([420000, 280000]);
      final controller = jobs(runtime);
      try {
        await controller.initialize();
        await controller.createAndRun(
          input,
          const JobRequest.video(VideoSettings(targetBytes: 300000)),
        );
        expect(runtime.encodeCount, 2);
        final index = lease.stages.indexOf(MediaStage.correction);
        expect(index, greaterThanOrEqualTo(0));
        expect(
          lease.stages.skip(index),
          isNot(contains(MediaStage.processing)),
        );
        expect(lease.fractions.take(index).every((f) => f <= .49), isTrue);
        expect(
          lease.fractions.skip(index).every((f) => f >= .5 && f < 1),
          isTrue,
        );
        expect(lease.success, isTrue);
      } finally {
        controller.dispose();
      }
    },
  );

  test(
    'native lease denial prevents encoding and keeps a restartable request',
    () async {
      final runtime = FakeRuntime([200000]);
      lease.deny = true;
      final controller = jobs(runtime);
      await controller.initialize();
      await expectLater(
        controller.createAndRun(input, request),
        throwsA(isA<MediaFailure>()),
      );
      expect(runtime.encodeCount, 0);
      expect(controller.records.single.state, JobState.failed);
      expect(controller.records.single.error, MediaError.lifecycleUnavailable);
      expect(controller.records.single.canRestart, isTrue);
      expect(controller.records.single.request.toJson(), request.toJson());
      expect(lease.success, isFalse);
      expect(await input.readAsBytes(), [1, 2, 3, 4]);
      controller.dispose();
    },
  );
  for (final reason in ProcessingStop.values) {
    test(
      'native $reason wins when cancellation beats the stop event',
      () async {
        final runtime = PausedRuntime();
        final controller = jobs(runtime);
        await controller.initialize();
        final operation = controller.createAndRun(input, request);
        final assertion = expectLater(
          operation,
          throwsA(
            isA<MediaFailure>().having(
              (e) => e.code,
              'code',
              reason == ProcessingStop.interrupted
                  ? MediaError.interrupted
                  : MediaError.canceled,
            ),
          ),
        );
        await runtime.started.future;
        lease.queryReason = reason;
        await runtime
            .cancel(); // Native callback, deliberately no Dart stop event.
        await assertion;
        expect(
          controller.records.single.state,
          reason == ProcessingStop.interrupted
              ? JobState.interrupted
              : JobState.canceled,
        );
        expect(lease.success, isFalse);
        controller.dispose();
      },
    );
  }
  for (final reason in ProcessingStop.values) {
    test('$reason drains encoding and removes unpublished output', () async {
      final runtime = PausedRuntime();
      final controller = jobs(runtime);
      await controller.initialize();
      final operation = controller.createAndRun(input, request);
      final assertion = expectLater(
        operation,
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            reason == ProcessingStop.interrupted
                ? MediaError.interrupted
                : MediaError.canceled,
          ),
        ),
      );
      await runtime.started.future;
      lease.stop!(reason);
      await assertion;
      final record = controller.records.single;
      expect(
        record.state,
        reason == ProcessingStop.interrupted
            ? JobState.interrupted
            : JobState.canceled,
      );
      expect(runtime.canceled, isTrue);
      expect(runtime.completed, isTrue);
      expect(lease.success, isFalse);
      expect(
        await controller.store.outputDirectory(record.id).list().length,
        0,
      );
      expect(await input.readAsBytes(), [1, 2, 3, 4]);
      controller.dispose();
    });
  }
  test(
    'an old lease cannot interrupt an explicit restart of the same job',
    () async {
      final runtime = FakeRuntime([200000]);
      final controller = jobs(runtime);
      await controller.initialize();
      lease.onBegin = () => lease.stop!(ProcessingStop.interrupted);
      await expectLater(
        controller.createAndRun(input, request),
        throwsA(isA<MediaFailure>()),
      );
      expect(runtime.encodeCount, 0);
      final old = lease.stop!;
      lease.onBegin = () => old(ProcessingStop.interrupted);
      final result = await controller.run(controller.records.single.id);
      expect(result.bytes, 200000);
      expect(controller.records.single.state, JobState.completed);
      expect(controller.records.single.runCount, 2);
      expect(runtime.encodeCount, 1);
      expect(lease.success, isTrue);
      expect(lease.stages, contains(MediaStage.validating));
      controller.dispose();
    },
  );
  test(
    'a committed result wins over expiration during its final metadata write',
    () async {
      final store = CommitBoundaryStore(
        root,
        () => lease.stop!(ProcessingStop.interrupted),
      );
      final controller = jobs(FakeRuntime([200000]), store: store);
      await controller.initialize();
      final result = await controller.createAndRun(input, request);
      expect(controller.records.single.state, JobState.completed);
      expect(await store.artifact(controller.records.single), isNotNull);
      expect(await result.file.exists(), isTrue);
      expect(lease.success, isTrue);
      controller.dispose();
    },
  );
  test('lease-release failure cannot discard committed completion', () async {
    lease.failFinish = true;
    final controller = jobs(FakeRuntime([200000]));
    await controller.initialize();
    final result = await controller.createAndRun(input, request);
    expect(controller.records.single.state, JobState.completed);
    expect(
      await fileSha256(result.file),
      controller.records.single.resultSha256,
    );
    expect(controller.isRunning, isFalse);
    controller.dispose();
  });

  test(
    'native progress is monotonic, below completion, drained and token-bound',
    () async {
      const channel = MethodChannel('test/lifecycle');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'begin') return 'continuedProcessing';
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final native = NativeProcessingLifecycle(channel: channel);
      var stops = 0;
      await native.begin('current-token-123', (_) => stops++);
      Future<void> event(String token) => messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('stop', {'token': token, 'reason': 'interrupted'}),
        ),
        (_) {},
      );
      await event('old-token-123');
      expect(stops, 0);
      native.progress('old-token-123', .5, MediaStage.processing);
      native.progress('current-token-123', .8, MediaStage.processing);
      native.progress('current-token-123', .2, MediaStage.processing);
      native.progress('current-token-123', 1, MediaStage.validating);
      await native.finish('current-token-123', success: true);
      final updates = calls.where((c) => c.method == 'progress').toList();
      expect(updates.map((c) => (c.arguments as Map)['percent']), [80, 99]);
      expect(calls.last.method, 'finish');
      await event('current-token-123');
      expect(stops, 0);
    },
  );
  test(
    'failed progress interrupts once and release retries without restarting',
    () async {
      const channel = MethodChannel('test/lifecycle/failure');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var begins = 0, releases = 0, stops = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'begin') {
          begins++;
          return 'foregroundOnly';
        }
        if (call.method == 'progress') {
          throw PlatformException(code: 'unavailable');
        }
        if (call.method == 'finish' && ++releases == 1) {
          throw PlatformException(code: 'unavailable');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final native = NativeProcessingLifecycle(channel: channel);
      await native.begin('active-token-123', (_) => stops++);
      native.progress('active-token-123', .1, MediaStage.processing);
      native.progress('active-token-123', .2, MediaStage.processing);
      await native.finish('active-token-123', success: false);
      expect(stops, 1);
      expect(releases, 2);
      expect(begins, 1);
    },
  );
}

class Lease implements ProcessingLifecycle {
  void Function(ProcessingStop)? stop;
  void Function()? onBegin;
  bool deny = false, failFinish = false;
  bool? success;
  final stages = <MediaStage>[];
  final fractions = <double>[];
  @override
  Future<ProcessingStop?> stopReason(String token) async => queryReason;
  ProcessingStop? queryReason;
  @override
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) callback,
  ) async {
    stop = callback;
    if (deny) throw const MediaFailure(MediaError.lifecycleUnavailable);
    onBegin?.call();
    return ProcessingPolicy.foregroundService;
  }

  @override
  void progress(String token, double fraction, MediaStage stage) {
    stages.add(stage);
    fractions.add(fraction);
  }

  @override
  Future<void> finish(String token, {required bool success}) async {
    this.success = success;
    if (failFinish) throw StateError('Synthetic release failure');
  }
}

class PausedRuntime extends FakeRuntime {
  PausedRuntime() : super([200000]);
  final started = Completer<void>(), release = Completer<void>();
  bool canceled = false, completed = false;
  @override
  Future<NativeCommandResult> execute(
    List<String> args, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    final result = await super.execute(
      args,
      duration: duration,
      onProgress: onProgress,
    );
    if (args.last.endsWith('.mp4')) {
      started.complete();
      await release.future;
      completed = true;
      if (canceled) return const NativeCommandResult(255);
    }
    return result;
  }

  @override
  Future<void> cancel() async {
    canceled = true;
    if (!release.isCompleted) release.complete();
  }
}

class CommitBoundaryStore extends JobStore {
  CommitBoundaryStore(super.root, this.before);
  final void Function() before;
  @override
  Future<void> save(JobRecord record) async {
    if (record.state == JobState.completed) {
      before();
    }
    await super.save(record);
  }
}
