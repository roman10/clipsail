import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

void main() {
  late SessionFixture fixture;
  late ConversionPlan plan;
  var ownedByApp = false;
  setUp(() async {
    ownedByApp = false;
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
    plan = ConversionPlan.mp4(
      source: fixture.session.source!,
      capabilities: await fixture.engine.initialize(),
      encoder: VideoEncoder.mediaCodec,
    );
  });
  tearDown(() => fixture.dispose(disposeSession: !ownedByApp));

  testWidgets(
    'progress never reaches completion before validation and cancellation waits for the engine',
    (tester) async {
      late Completer<void> entered;
      late Completer<ConversionResult> finish;
      fixture.engine.onVideo = (input, directory, settings) {
        entered.complete();
        return finish.future;
      };
      late Future<void> running;
      await tester.runAsync(() async {
        entered = Completer<void>();
        finish = Completer<ConversionResult>();
        running = fixture.session.convertVideo(plan);
        await entered.future;
      });
      await tester.pumpWidget(
        MaterialApp(home: ProcessingPage(session: fixture.session)),
      );
      await tester.pumpAndSettle();
      expect(find.text('50% of processing'), findsOneWidget);
      fixture.engine.reportProgress!(1);
      await tester.pump();
      expect(find.text('99% of processing'), findsOneWidget);
      fixture.engine.reportProgress!(double.nan);
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        isNull,
      );
      await tester.runAsync(
        () async => fixture.engine.reportStage!(MediaStage.validating),
      );
      await tester.pump();
      expect(find.text('Verifying result'), findsOneWidget);
      expect(find.textContaining('% of processing'), findsNothing);
      await tester.ensureVisible(find.byTooltip('Cancel conversion'));
      await tester.tap(find.byTooltip('Cancel conversion'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Stop conversion'));
      await tester.pump();
      expect(fixture.session.isBusy, isTrue);
      expect(find.text('Stopping safely…'), findsOneWidget);
      finish.completeError(const MediaFailure(MediaError.canceled));
      await tester.runAsync(() => running);
      await tester.pumpAndSettle();
      expect(find.text('Conversion canceled'), findsOneWidget);
      expect(fixture.session.result, isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Queue can reopen active work without starting another job', (
    tester,
  ) async {
    late Completer<void> entered;
    late Completer<void> release;
    fixture.engine.onVideo = (input, directory, settings) async {
      entered.complete();
      await release.future;
      return fixture.engine.publishVideo(input, directory, settings);
    };
    late Future<void> running;
    await tester.runAsync(() async {
      entered = Completer<void>();
      release = Completer<void>();
      running = fixture.session.convertVideo(plan);
      await entered.future;
    });
    ownedByApp = true;
    await tester.pumpWidget(
      ConverterApp(loadSession: () async => fixture.session),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Queue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Video conversion'));
    await tester.pumpAndSettle();
    expect(find.text('50% of processing'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Back to Library'), 200);
    await tester.ensureVisible(find.text('Back to Library'));
    await tester.tap(find.text('Back to Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Video conversion'));
    await tester.pumpAndSettle();
    expect(fixture.engine.videoCount, 1);
    expect(fixture.session.jobs.records, hasLength(1));
    release.complete();
    await tester.runAsync(() => running);
    await tester.pumpAndSettle();
    expect(find.text('Conversion complete'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'startup exposes interrupted work but never starts processing or export',
    () async {
      final store = JobStore(fixture.root);
      final original = await store.create(
        fixture.session.source!.input.file,
        plan.request,
      );
      await store.save(
        original.update(
          state: JobState.processing,
          runCount: 1,
          exportState: ExportState.interrupted,
        ),
      );
      final engine = TestMediaEngine();
      final recovered = ConverterSession(
        inputs: InputController(
          InputStore(fixture.root),
          TestInputPlatform(fixture.root),
        ),
        jobs: JobController(store, engine),
        engine: engine,
      );
      await recovered.initialize();
      expect(recovered.jobs.records.single.state, JobState.interrupted);
      expect(engine.videoCount, 0);
      expect(
        recovered.jobs.records.single.exportState,
        ExportState.interrupted,
      );
      await recovered.restartJob(original.id);
      expect(engine.videoCount, 1);
      expect(recovered.currentJob!.state, JobState.completed);
      expect(recovered.currentJob!.runCount, 2);
      expect(recovered.currentJob!.exportState, ExportState.interrupted);
      recovered.dispose();
    },
  );

  test(
    'a committed result wins over a cancellation arriving after publication',
    () async {
      fixture.engine.onVideo = (input, directory, settings) async {
        final result = await fixture.engine.publishVideo(
          input,
          directory,
          settings,
        );
        await fixture.session.cancelConversion();
        return result;
      };
      await fixture.session.convertVideo(plan);
      expect(fixture.session.currentJob!.state, JobState.completed);
      expect(fixture.session.result, isNotNull);
      expect(fixture.session.conversionError, isNull);
    },
  );
}
