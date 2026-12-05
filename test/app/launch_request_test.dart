import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/launch_features.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import 'lifecycle_flow_test.dart' show TestLease;

void main() {
  late SessionFixture fixture;
  late TestLease lease;
  late JobController controller;
  const legacy = JobRequest.video(
    VideoSettings(
      encoder: VideoEncoder.mediaCodec,
      targetBytes: 300000,
      retainOversized: true,
    ),
  );
  final denied = throwsA(
    isA<MediaFailure>().having(
      (error) => error.code,
      'code',
      MediaError.targetSizeUnavailable,
    ),
  );
  setUp(() async {
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
    lease = TestLease();
    controller = JobController(
      fixture.session.jobs.store,
      fixture.engine,
      lifecycle: lease,
      admitRequest: LaunchFeatures.requireRequest,
    );
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await fixture.dispose();
  });

  test(
    'new cap requests are rejected without a job, probe, lease or output',
    () async {
      await expectLater(
        controller.createAndRun(fixture.session.source!.input.file, legacy),
        denied,
      );
      expect(controller.records, isEmpty);
      expect(await controller.store.recordsDirectory.list().toList(), isEmpty);
      expect(fixture.engine.probeCount, 1); // Only the explicit initial import.
      expect(fixture.engine.videoCount, 0);
      expect(lease.began, isEmpty);
    },
  );

  for (final state in [
    JobState.ready,
    JobState.interrupted,
    JobState.failed,
    JobState.canceled,
  ]) {
    test(
      'saved $state cap requests preserve every private byte when blocked',
      () async {
        final created = await controller.store.create(
          fixture.session.source!.input.file,
          legacy,
        );
        await controller.store.save(created.update(state: state));
        await controller.initialize();
        final before = <String, List<int>>{};
        await for (final file in fixture.root.list(recursive: true)) {
          if (file is File) before[file.path] = await file.readAsBytes();
        }
        await expectLater(controller.run(created.id), denied);
        await fixture.session.jobs.initialize();
        await fixture.session.restartJob(created.id);
        expect(
          fixture.session.conversionError,
          MediaError.targetSizeUnavailable,
        );
        final after = <String, List<int>>{};
        await for (final file in fixture.root.list(recursive: true)) {
          if (file is File) after[file.path] = await file.readAsBytes();
        }
        expect(after, before);
        expect(fixture.engine.videoCount, 0);
        expect(fixture.engine.probeCount, 1);
        expect(lease.began, isEmpty);
        expect(controller.isRunning, isFalse);
        expect(fixture.session.isBusy, isFalse);
      },
    );
  }

  test(
    'regular MP4, presets and audio still enter the normal engine path',
    () async {
      final source = fixture.session.source!.input.file;
      await controller.createAndRun(
        source,
        const JobRequest.video(VideoSettings(encoder: VideoEncoder.mediaCodec)),
      );
      await controller.createAndRun(
        source,
        const JobRequest.audio(AudioTarget.mp3),
      );
      await controller.createAndRun(
        source,
        const JobRequest.audio(AudioTarget.m4a),
      );
      expect(fixture.engine.videoCount, 1);
      expect(fixture.engine.audioCount, 2);
      expect(lease.began.length, 3);
      expect(
        controller.records.every((job) => job.state == JobState.completed),
        isTrue,
      );
    },
  );
}
