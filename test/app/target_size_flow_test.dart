import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';
import '../video_plan_test.dart' show FakeRuntime, videoInfo;

void main() {
  late SessionFixture fixture;
  setUp(() async {
    fixture = await SessionFixture.create();
    fixture.engine.onProbe = (_) async => videoInfo();
    await fixture.session.acquire(InputKind.files);
  });
  tearDown(() => fixture.dispose());

  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Future<JobRecord> failedTarget() async {
    final real = FfmpegMediaEngine(runtime: FakeRuntime([420000]));
    fixture.engine.onVideo = (input, output, settings) => real.convertVideo(
      input: input,
      outputDirectory: output,
      settings: settings,
    );
    // Seed an earlier engine-supported request, outside product admission.
    // New product requests cannot create this legacy state.
    try {
      await fixture.session.jobs.createAndRun(
        fixture.session.source!.input.file,
        const JobRequest.video(
          VideoSettings(
            encoder: VideoEncoder.mediaCodec,
            maxLongEdge: 1280,
            maxShortEdge: 720,
            videoBitrate: VideoPlan.minimumVideoBitrate,
            audioBitrate: 128000,
            targetBytes: 300000,
            retainOversized: true,
          ),
        ),
      );
    } on MediaFailure catch (error) {
      expect(error.code, MediaError.targetUnreachable);
    }
    return fixture.session.jobs.records.single;
  }

  testWidgets('launch compression offers presets without a target-size entry', (
    tester,
  ) async {
    ConversionPlan? reviewed;
    await pumpMediaSetup(
      tester,
      fixture.session,
      MaterialApp(
        home: ConfigurePage(
          session: fixture.session,
          compression: true,
          onStart: (plan) async => reviewed = plan,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Target size'), findsNothing);
    expect(find.byKey(const Key('target-size-mb')), findsNothing);
    for (final label in ['Smaller', 'Balanced', 'Higher quality']) {
      await revealMediaSetup(tester, find.text(label));
      expect(find.text(label), findsOneWidget);
    }
    final start = find.widgetWithText(FilledButton, 'Make smaller');
    await reveal(tester, start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(reviewed!.request.videoSettings!.targetBytes, isNull);
    expect(reviewed!.request.videoSettings!.retainOversized, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'direct product target-size plans are rejected before creating a job',
    () async {
      expect(
        () => ConversionPlan.targetSize(
          source: fixture.session.source!,
          capabilities: const EngineInfo(
            ffmpegVersion: 'test',
            wrapperVersion: 'test',
            encoders: {},
            externalLibraries: [],
          ),
          encoder: VideoEncoder.mediaCodec,
          megabytes: '4',
        ),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.targetSizeUnavailable,
          ),
        ),
      );
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.engine.videoCount, 0);
    },
  );

  testWidgets(
    'larger alternative requires confirmation and stays visibly outside the target',
    (tester) async {
      final job = (await tester.runAsync(failedTarget))!;
      expect(job.state, JobState.failed);
      await tester.pumpWidget(
        MaterialApp(
          home: ProcessingPage(session: fixture.session, jobId: job.id),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Size limit not met'), findsOneWidget);
      expect(find.text('Restart conversion'), findsNothing);
      expect(
        find.textContaining('Custom target sizes are not available'),
        findsOneWidget,
      );
      expect(find.textContaining('Measured result: 420.0 KB'), findsOneWidget);
      await reveal(tester, find.text('Use larger result'));
      await tester.tap(find.text('Use larger result'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('exceeds your 300.0 KB limit'),
        findsOneWidget,
      );
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.byType(ResultPage), findsNothing);
      expect(fixture.platform.writeCount + fixture.platform.openCount, 0);
      await tester.tap(find.text('Use larger result'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('View larger alternative'));
      await tester.pump();
      // Advance Flutter's fake frame queue while the real filesystem read
      // checks both deletion authorization and the full candidate receipt.
      for (
        var i = 0;
        i < 500 && find.byKey(const Key('result-open')).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        find.text('Larger alternative'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' | '),
      );
      expect(
        find.textContaining('Saving or sharing uses this larger file'),
        findsOneWidget,
      );
      expect(find.text('Verified'), findsNothing);
      expect(find.textContaining('over your'), findsOneWidget);
      expect(fixture.session.jobs.records.single.state, JobState.failed);
      expect(fixture.engine.videoCount, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'different settings revalidate the retained input without reopening a provider or encoding',
    (tester) async {
      final job = (await tester.runAsync(failedTarget))!;
      final imports = fixture.input.acquireCount;
      await tester.pumpWidget(
        MaterialApp(
          home: ProcessingPage(session: fixture.session, jobId: job.id),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Try different settings'));
      await tester.runAsync(() async {
        await tester.tap(find.text('Try different settings'));
      });
      for (var i = 0; i < 80 && find.text('Quality').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('Quality'), findsOneWidget);
      expect(
        tester.widget<ConfigurePage>(find.byType(ConfigurePage)).compression,
        isTrue,
      );
      expect(fixture.input.acquireCount, imports);
      expect(fixture.engine.videoCount, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'changed retained input is rejected without replacing an earlier selection',
    () async {
      final job = await failedTarget();
      final previous = fixture.session.source;
      await fixture.session.jobs.store.file(job.inputPath).writeAsBytes([7]);
      await fixture.session.reviewJobInput(job.id);
      expect(fixture.session.source, same(previous));
      expect(fixture.engine.videoCount, 1);
    },
  );

  testWidgets(
    'larger-alternative explanation stays readable at 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final job = (await tester.runAsync(failedTarget))!;
      await tester.pumpWidget(
        MaterialApp(
          home: ProcessingPage(session: fixture.session, jobId: job.id),
        ),
      );
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Use larger result'));
      await tester.tap(find.text('Use larger result'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final explanation = tester.renderObject<RenderParagraph>(
        find.textContaining('exceeds your 300.0 KB limit'),
      );
      expect(
        explanation.size.height,
        greaterThanOrEqualTo(
          explanation.getMaxIntrinsicHeight(explanation.size.width),
        ),
      );
      await tester.ensureVisible(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.text('Not now').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(fixture.platform.chooseCount + fixture.platform.shareCount, 0);
      expect(fixture.engine.videoCount, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
