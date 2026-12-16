import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/l10n/app_strings.dart';
import 'package:video_converter/features/configure/target_size.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/file_types.dart';

import 'job_recovery_test.dart' show RecoveryWriteFaultStore;
import 'result_export_test.dart' show FakeResultPlatform;
import 'video_plan_test.dart' show FakeRuntime, videoInfo;

void main() {
  test('either decimal separator gives the same bytes', () {
    expect(TargetSize.parse('5.2'), 5200000);
    expect(TargetSize.parse('5,2'), 5200000);
    expect(TargetSize.parse('0,5'), 500000);
    expect(TargetSize.parse(',5'), 500000);
    expect(TargetSize.parse('.5'), 500000);
    expect(TargetSize.parse('5,'), 5000000);
    expect(TargetSize.parse('0,000001'), 1);
    expect(TargetSize.parse('9007199254,740991'), 9007199254740991);
    // One separator with three digits is a decimal, never a thousands group.
    expect(TargetSize.parse('1,234'), 1234000);
    for (final raw in [
      '1,234.5',
      '1.234,5',
      '1.2.3',
      '1,2,3',
      '1,,2',
      ',',
      '0,0000001',
      '5 ,2',
      '5,2e1',
    ]) {
      expect(
        () => TargetSize.parse(raw),
        throwsA(isA<TargetSizeInputFailure>()),
        reason: raw,
      );
    }
    try {
      TargetSize.parse('1,234.5');
    } on TargetSizeInputFailure catch (failure) {
      expect(failure.message, isNot(contains('decimal point')));
    }
  });

  testWidgets('German entry "5,2" is 5.2 MB and shows back with a comma', (
    tester,
  ) async {
    const locale = Locale('de');
    await tester.runAsync(() => AppStrings.delegate.load(locale));
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    int? bytes;
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        supportedLocales: const [locale],
        localizationsDelegates: const [
          AppStrings.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextField(
                  key: const ValueKey('size'),
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onSubmitted: (text) => bytes = TargetSize.parse(text),
                ),
                Text(
                  TargetSize.field(5200000, context.numbers),
                  key: const ValueKey('shown'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byKey(const ValueKey('size')), '5,2');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(bytes, 5200000);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('shown'))).data,
      '5,2',
    );
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('size'))).keyboardType,
      const TextInputType.numberWithOptions(decimal: true),
    );
  });

  test(
    'decimal MB entry and display preserve exact caps without rounding upward',
    () {
      expect(TargetSize.parse('25'), 25000000);
      expect(TargetSize.parse(' .1 '), 100000);
      expect(TargetSize.parse('0.000001'), 1);
      const maximum = 9007199254740991;
      expect(TargetSize.parse('9007199254.740991'), maximum);
      expect(TargetSize.parse(TargetSize.mb(maximum)), maximum);
      for (final raw in [
        '',
        '0',
        '-1',
        'NaN',
        'Infinity',
        '1e3',
        '0.0000001',
        '9007199254.740992',
      ]) {
        expect(
          () => TargetSize.parse(raw),
          throwsA(isA<TargetSizeInputFailure>()),
          reason: raw,
        );
      }
    },
  );
  test('feasibility includes audio and container reserve, and a loose cap never inflates bitrate', () {
    final min = TargetSize.minimumBytes(const Duration(seconds: 3), 128000);
    expect(min, 88384);
    expect(TargetSize.minimumBytes(const Duration(seconds: 3), 0), 40384);
    expect(
      () => TargetSize.minimumBytes(
        const Duration(microseconds: 9223372036854775807),
        128000,
      ),
      throwsA(isA<TargetSizeInputFailure>()),
    );
    expect(
      () => VideoPlan.create(
        videoInfo(),
        VideoSettings(targetBytes: min - 1),
        VideoEncoder.mediaCodec,
      ),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.code,
          'code',
          MediaError.targetTooSmall,
        ),
      ),
    );
    expect(
      VideoPlan.create(
        videoInfo(),
        VideoSettings(targetBytes: min),
        VideoEncoder.mediaCodec,
      ).videoBitrate,
      64000,
    );
    expect(
      VideoPlan.create(
        videoInfo(),
        const VideoSettings(
          targetBytes: 9007199254740991,
          videoBitrate: 128000,
        ),
        VideoEncoder.mediaCodec,
      ).videoBitrate,
      128000,
    );
  });

  late Directory root;
  late File input;
  late FakeRuntime runtime;
  late FfmpegMediaEngine engine;
  late JobController jobs;
  late FakeResultPlatform platform;
  const request = JobRequest.video(
    VideoSettings(
      targetBytes: 300000,
      retainOversized: true,
      encoder: VideoEncoder.mediaCodec,
    ),
  );
  setUp(() async {
    final parent = await Directory('.build/target-tests')
        .create(recursive: true);
    root = (await parent.createTemp('case-')).absolute;
    input = await File('${root.path}/inputs/source.mp4')
        .create(recursive: true);
    await input.writeAsBytes([1, 2, 3, 4]);
    runtime = FakeRuntime([450000, 420000, 280000]);
    engine = FfmpegMediaEngine(runtime: runtime);
    platform = FakeResultPlatform();
    jobs = JobController(JobStore(root), engine, platform: platform);
    await jobs.initialize();
  });
  tearDown(() async {
    jobs.dispose();
    await root.delete(recursive: true);
  });
  Future<JobRecord> miss() async {
    await expectLater(
      jobs.createAndRun(input, request),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.code,
          'code',
          MediaError.targetUnreachable,
        ),
      ),
    );
    return jobs.records.single;
  }

  test('validated oversized output stays failed, uses a separate receipt and requires opt-in for every action', () async {
    final job = await miss();
    expect(job.state, JobState.failed);
    expect(job.oversizedBytes, 420000);
    expect(job.encodeAttempts, 2);
    expect(job.oversizedPath, contains('/run-1/'));
    expect(await jobs.store.artifact(job), isNull);
    for (final action in [
      () => jobs.readResult(job.id),
      () => jobs.saveResult(job.id),
      () => jobs.shareResult(job.id),
      () => jobs.openResult(job.id),
    ]) {
      await expectLater(action(), throwsA(isA<FileActionFailure>()));
    }
    expect(platform.chooseCalls + platform.writeCalls + platform.openCalls, 0);
    final candidate = await jobs.readResult(job.id, oversized: true);
    expect(candidate.disposition, ArtifactDisposition.oversized);
    expect(candidate.result.bytes, 420000);
    await expectLater(
      ResultArtifact.read(candidate.result.file.parent),
      throwsA(anything),
    );
    expect(
      await jobs.saveResult(job.id, name: 'Larger.mp4', oversized: true),
      FileActionOutcome.saved,
    );
    expect(
      await jobs.checkSavedCopy(job.id, oversized: true),
      SaveCheckStatus.verified,
    );
    await jobs.openResult(job.id, oversized: true);
    await jobs.shareResult(job.id, oversized: true);
    expect(jobs.records.single.state, JobState.failed);
    expect(jobs.records.single.error, MediaError.targetUnreachable);
    expect(runtime.encodeCount, 2);
    expect(await fileSha256(input), job.sourceSha256);
  });

  test(
    'a corrected output that meets the cap alone becomes completed',
    () async {
      runtime.sizes[1] = 280000;
      final result = await jobs.createAndRun(input, request);
      expect(result.attempts, 2);
      expect(result.bytes, lessThanOrEqualTo(300000));
      expect(jobs.records.single.state, JobState.completed);
      expect(jobs.records.single.oversizedPath, isNull);
      expect(jobs.isCorrectionPass, isTrue);
      expect(await jobs.store.oversizedArtifact(jobs.records.single), isNull);
    },
  );

  test('a published candidate recovers before failure metadata, even when repair remains unwritable', () async {
    final job = await miss();
    final lagging = job.update(
      state: JobState.validating,
      clearError: true,
      clearOversized: true,
    );
    await jobs.store.save(lagging);
    final fault = RecoveryWriteFaultStore(root)..blockWrites = true;
    final recovered = (await fault.recover()).single;
    expect(recovered.state, JobState.failed);
    expect(recovered.error, MediaError.targetUnreachable);
    expect(recovered.oversizedBytes, 420000);
    expect(recovered.revision, lagging.revision);
    expect(fault.warnings, isNotEmpty);
    expect(runtime.encodeCount, 2);
    fault.blockWrites = false;
    final repaired = (await fault.recover()).single;
    expect(repaired.revision, lagging.revision + 1);
    final stable = (await fault.recover()).single;
    expect(stable.revision, repaired.revision);
  });

  test('restart cannot adopt a previous run alternative and does not delete that retained file', () async {
    final failed = await miss();
    final old = jobs.store.file(failed.oversizedPath!);
    await jobs.saveResult(failed.id, name: 'Previous.mp4', oversized: true);
    expect(jobs.records.single.exportVerified, isTrue);
    final met = await jobs.run(failed.id);
    expect(met.file.path, contains('/run-2/'));
    expect(met.bytes, 280000);
    expect(jobs.records.single.state, JobState.completed);
    expect(jobs.records.single.oversizedPath, isNull);
    expect(await old.exists(), isTrue);
    expect(runtime.encodeCount, 3);
    expect(jobs.records.single.exportState, ExportState.none);
    expect(jobs.records.single.exportAttemptId, isNull);
    expect(jobs.records.single.exportVerified, isFalse);
    await expectLater(
      jobs.openResult(failed.id, savedCopy: true),
      throwsA(isA<FileActionFailure>()),
    );
    await expectLater(
      jobs.readResult(failed.id, oversized: true),
      throwsA(isA<FileActionFailure>()),
    );
  });

  test('a committed alternative survives a late native cleanup cancellation without becoming success', () async {
    jobs.dispose();
    runtime = _LateCleanupFailureRuntime([450000, 420000]);
    jobs = JobController(
      JobStore(root),
      FfmpegMediaEngine(runtime: runtime),
      platform: platform,
    );
    await jobs.initialize();
    final job = await miss();
    expect(job.state, JobState.failed);
    expect(job.error, MediaError.targetUnreachable);
    expect(
      (await jobs.readResult(job.id, oversized: true)).result.bytes,
      420000,
    );
  });

  test('restart retains earlier uncertain export warnings without replaying or opening them as the new result', () async {
    final failed = await miss();
    await jobs.store.save(
      failed.update(
        exportState: ExportState.interrupted,
        exportKind: ExportKind.save,
        exportAttemptId: 'earlier-uncertain-1',
        exportDestination: 'opaque:prior',
        exportVerified: false,
      ),
    );
    await jobs.initialize();
    await jobs.run(failed.id);
    final current = jobs.records.single;
    expect(current.state, JobState.completed);
    expect(current.exportState, ExportState.interrupted);
    expect(current.exportAttemptId, 'earlier-uncertain-1');
    expect(current.exportVerified, isFalse);
    expect(platform.chooseCalls + platform.writeCalls, 0);
    await expectLater(
      jobs.openResult(failed.id, savedCopy: true),
      throwsA(isA<FileActionFailure>()),
    );
  });

  test('a failed initial job revision exposes a retryable failure at the real durable revision', () async {
    jobs.dispose();
    final store = RecoveryWriteFaultStore(root);
    final ready = await store.create(input, request);
    jobs = JobController(store, engine, platform: platform);
    await jobs.initialize();
    store.blockWrites = true;
    await expectLater(
      jobs.run(ready.id),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.code,
          'code',
          MediaError.insufficientStorage,
        ),
      ),
    );
    expect(jobs.records.single.state, JobState.failed);
    expect(jobs.records.single.revision, ready.revision);
    expect(jobs.records.single.runCount, 0);
    expect(runtime.encodeCount, 0);
    store.blockWrites = false;
    runtime.sizes[0] = 280000;
    await jobs.run(ready.id);
    expect(jobs.records.single.state, JobState.completed);
    expect(jobs.records.single.runCount, 1);
    expect(runtime.encodeCount, 1);
  });

  test(
    'live completion survives a metadata write failure after publication',
    () async {
      jobs.dispose();
      final store = RecoveryWriteFaultStore(root);
      runtime = _AfterPublicationRuntime([
        280000,
      ], () => store.blockWrites = true);
      jobs = JobController(
        store,
        FfmpegMediaEngine(runtime: runtime),
        platform: platform,
      );
      await jobs.initialize();
      final result = await jobs.createAndRun(input, request);
      final memory = jobs.records.single,
          durable = await store.load(jobs.records.single.id);
      expect(result.bytes, 280000);
      expect(memory.state, JobState.completed);
      expect(durable.state, isNot(JobState.completed));
      expect(memory.revision, durable.revision);
      expect(store.warnings, isNotEmpty);
      store.blockWrites = false;
      await jobs.initialize();
      expect(jobs.records.single.state, JobState.completed);
      expect(runtime.encodeCount, 1);
    },
  );

  test('changed alternative bytes cannot be viewed or exported', () async {
    final job = await miss();
    await jobs.store.file(job.oversizedPath!).writeAsBytes([9]);
    await expectLater(
      jobs.readResult(job.id, oversized: true),
      throwsA(isA<FileActionFailure>()),
    );
    expect(jobs.records.single.oversizedPath, isNull);
    expect(jobs.records.single.state, JobState.failed);
    expect(jobs.records.single.error, MediaError.validationFailed);
    expect(platform.writeCalls, 0);
  });

  test(
    'renaming an oversized receipt cannot turn it into completion',
    () async {
      final job = await miss();
      final directory = jobs.store.file(job.oversizedPath!).parent;
      await File('${directory.path}/oversized.json')
          .copy('${directory.path}/artifact.json');
      expect(await jobs.store.artifact(job), isNull);
      final raw = jsonDecode(
        await File('${directory.path}/artifact.json').readAsString(),
      ) as Map<String, dynamic>..remove('disposition');
      await File('${directory.path}/artifact.json')
          .writeAsString(jsonEncode(raw));
      expect(await jobs.store.artifact(job), isNull);
      expect((await jobs.store.recover()).single.state, JobState.failed);
    },
  );

  test('an uncorrectable bitrate floor retains measured failure after only one encode', () async {
    final tight = const JobRequest.video(
      VideoSettings(
        targetBytes: 90000,
        videoBitrate: 64000,
        retainOversized: true,
        encoder: VideoEncoder.mediaCodec,
      ),
    );
    await expectLater(
      jobs.createAndRun(input, tight),
      throwsA(isA<MediaFailure>()),
    );
    expect(runtime.encodeCount, 1);
    expect(jobs.records.single.oversizedBytes, 450000);
    expect(jobs.records.single.encodeAttempts, 1);
    expect(jobs.isCorrectionPass, isFalse);
  });

  test('cancellation before candidate publication leaves neither success nor alternative receipt', () async {
    await expectLater(
      engine.convertVideo(
        input: input,
        outputDirectory: Directory('${root.path}/out'),
        settings: request.videoSettings!,
        onStage: (stage) {
          if (stage == MediaStage.validating) engine.cancel();
        },
      ),
      throwsA(
        isA<MediaFailure>().having((e) => e.code, 'code', MediaError.canceled),
      ),
    );
    expect(await Directory('${root.path}/out').list().length, 0);
  });
}

class _LateCleanupFailureRuntime extends FakeRuntime {
  _LateCleanupFailureRuntime(super.sizes);
  @override
  Future<void> clear() async => throw const MediaFailure(MediaError.canceled);
}

class _AfterPublicationRuntime extends FakeRuntime {
  _AfterPublicationRuntime(super.sizes, this.after);
  final void Function() after;
  @override
  Future<void> clear() async {
    after();
  }
}
