import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture fixture;
  late ConversionPlan plan;
  setUp(() async {
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
    plan = ConversionPlan.mp4(
      source: fixture.session.source!,
      capabilities: await fixture.engine.initialize(),
      encoder: VideoEncoder.mediaCodec,
    );
  });
  tearDown(() => fixture.dispose());

  test(
    'changed imported bytes cannot be silently snapshotted into a new job',
    () async {
      await fixture.session.source!.input.file.writeAsBytes([5, 6, 7, 8]);
      await fixture.session.convertVideo(plan);
      expect(fixture.session.conversionError, MediaError.inputUnavailable);
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.engine.videoCount, 0);
    },
  );

  test('a plan from a previous selection cannot start', () async {
    await fixture.session.acquire(InputKind.photos);
    await fixture.session.convertVideo(plan);
    expect(fixture.session.conversionError, MediaError.inputUnavailable);
    expect(fixture.engine.videoCount, 0);
  });

  test(
    'repeated Start requests create one job and publish one verified result',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      fixture.engine.onVideo = (input, directory, settings) async {
        entered.complete();
        await release.future;
        return fixture.engine.publishVideo(input, directory, settings);
      };
      final running = fixture.session.convertVideo(plan);
      await entered.future;
      await fixture.session.convertVideo(plan);
      expect(fixture.engine.videoCount, 1);
      expect(fixture.session.jobs.records, hasLength(1));
      expect(fixture.session.isBusy, isTrue);
      release.complete();
      await running;
      expect(fixture.session.currentJob!.state, JobState.completed);
      expect(fixture.session.result, isNotNull);
      expect(await fixture.session.result!.file.readAsBytes(), [9, 8, 7, 6]);
      expect(fixture.session.conversionError, isNull);
    },
  );

  test(
    'a successful engine callback without a receipt is not completion',
    () async {
      fixture.engine.onVideo = (input, directory, settings) async {
        final output = await File('${directory.path}/uncommitted.mp4')
            .create(recursive: true);
        return ConversionResult(file: output, media: sampleVideo, bytes: 0);
      };
      await fixture.session.convertVideo(plan);
      expect(fixture.session.result, isNull);
      expect(fixture.session.currentJob!.state, JobState.failed);
      expect(fixture.session.conversionError, MediaError.validationFailed);
    },
  );

  test(
    'cancel during revalidation never creates a processing attempt',
    () async {
      final running = fixture.session.convertVideo(plan);
      await fixture.session.cancelConversion();
      await running;
      expect(fixture.session.conversionError, MediaError.canceled);
      expect(fixture.engine.videoCount, 0);
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.session.isBusy, isFalse);
    },
  );
}
