import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late AudioConversionPlan plan;
  setUp(() async {
    f = await SessionFixture.create();
    await f.session.acquire(InputKind.files);
    plan = AudioConversionPlan.create(
      source: f.session.source!,
      capabilities: await f.engine.initialize(),
      target: AudioTarget.m4a,
    );
  });
  tearDown(() => f.dispose());
  test('source changes and changed private bytes cannot start audio', () async {
    await f.session.source!.input.file.writeAsBytes([5, 6, 7, 8]);
    await f.session.convertAudio(plan);
    expect(f.session.conversionError, MediaError.inputUnavailable);
    expect(f.engine.audioCount, 0);
    await f.session.acquire(InputKind.files);
    await f.session.convertAudio(plan);
    expect(f.engine.audioCount, 0);
    expect(f.session.jobs.records, isEmpty);
  });
  test(
    'duplicate Start owns one job, exact format and canonical result',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      f.engine.onAudio = (input, directory, target) async {
        entered.complete();
        await release.future;
        return f.engine.publishAudio(input, directory, target);
      };
      final running = f.session.convertAudio(plan);
      await entered.future;
      await f.session.convertAudio(plan);
      expect(f.engine.audioCount, 1);
      release.complete();
      await running;
      expect(f.session.jobs.records, hasLength(1));
      expect(f.session.currentJob!.state, JobState.completed);
      expect(f.session.currentJob!.request.audioTarget, AudioTarget.m4a);
      expect(f.session.currentJob!.compressionPreset, isNull);
      expect(f.session.result!.file.path, endsWith('/result.m4a'));
      expect(f.session.preferredAudioTarget, AudioTarget.m4a);
      expect(await f.session.source!.input.file.readAsBytes(), [1, 2, 3, 4]);
      final artifact = await f.session.jobs.readResult(
        f.session.currentJob!.id,
      );
      expect(artifact.result.media.video, isNull);
      expect(artifact.result.media.streams.single.codec, 'aac');
    },
  );
  test('relaunch recovers the exact audio result without encoding or external access', () async {
    await f.session.convertAudio(plan);
    final id = f.session.currentJob!.id;
    final restored = JobController(
      JobStore(f.root),
      f.engine,
      platform: f.platform,
    );
    try {
      await restored.initialize();
      final artifact = await restored.readResult(id);
      expect(restored.records.single.state, JobState.completed);
      expect(restored.records.single.request.audioTarget, AudioTarget.m4a);
      expect(artifact.result.media.streams.single.codec, 'aac');
      expect(f.engine.audioCount, 1);
      expect(
        f.platform.chooseCount + f.platform.openCount + f.platform.shareCount,
        0,
      );
      expect(f.input.acquireCount, 1);
    } finally {
      restored.dispose();
    }
  });

  test('cancel before processing creates no attempt', () async {
    final running = f.session.convertAudio(plan);
    await f.session.cancelConversion();
    await running;
    expect(f.session.conversionError, MediaError.canceled);
    expect(f.engine.audioCount, 0);
    expect(f.session.jobs.records, isEmpty);
  });
  test('audio callback without a committed receipt is rejected', () async {
    f.engine.onAudio = (input, directory, target) async =>
        ConversionResult(file: input, media: sampleVideo, bytes: 4);
    await f.session.convertAudio(plan);
    expect(f.session.currentJob!.state, JobState.failed);
    expect(f.session.result, isNull);
    expect(f.session.conversionError, MediaError.validationFailed);
  });
}
