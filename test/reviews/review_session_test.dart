import 'dart:io';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'only live completed verified result counts; startup/reopen never replay',
    () async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final fixture = await SessionFixture.create();
      ConverterSession? recovered;
      try {
        await fixture.session.acquire(InputKind.files);
        await fixture.session.convertVideo(
          ConversionPlan.mp4(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            encoder: VideoEncoder.mediaCodec,
          ),
        );
        final job = fixture.session.currentJob!;
        final verified = await fixture.session.jobs.readResult(job.id);
        await fixture.session.considerReview(job.id, verified, () => true);
        final policy = File('${fixture.root.path}/review-policy-v1.json');
        expect(jsonDecode(await policy.readAsString())['completions'], [
          job.id,
        ]);
        final bytes = await policy.readAsBytes();
        await fixture.session.considerReview(job.id, verified, () => true);
        expect(await policy.readAsBytes(), bytes);
        recovered = ConverterSession(
          inputs: InputController(InputStore(fixture.root), fixture.input),
          jobs: JobController(
            JobStore(fixture.root),
            fixture.engine,
            platform: fixture.platform,
          ),
          engine: fixture.engine,
        );
        await recovered.initialize();
        await recovered.considerReview(job.id, verified, () => true);
        expect(await policy.readAsBytes(), bytes);
        expect(fixture.input.acquireCount, 1);
        expect(fixture.platform.chooseCount, 0);
        expect(fixture.platform.shareCount, 0);
      } finally {
        recovered?.dispose();
        await fixture.dispose();
      }
    },
  );
}
