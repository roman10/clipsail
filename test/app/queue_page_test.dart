import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoAlertDialog;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/features/queue/shell_queue_page.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/features/results/result_preview.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';

import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';

class _Lease implements ProcessingLifecycle {
  _Lease(this.policy);
  final ProcessingPolicy policy;
  @override
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) stop,
  ) async => policy;
  @override
  void progress(String token, double fraction, MediaStage stage) {}
  @override
  Future<ProcessingStop?> stopReason(String token) async => null;
  @override
  Future<void> finish(String token, {required bool success}) async {}
}

void main() {
  late SessionFixture fixture;
  late ConversionPlan plan;
  late Completer<void> entered;
  late Completer<ConversionResult> finish;
  Future<void>? running;

  Future<void> setUpFixture({ProcessingLifecycle? lifecycle}) async {
    fixture = await SessionFixture.create(lifecycle: lifecycle);
    fixture.input.displayName = 'Beach_day.mov';
    await fixture.session.acquire(InputKind.files);
    plan = ConversionPlan.mp4(
      source: fixture.session.source!,
      capabilities: await fixture.engine.initialize(),
      encoder: VideoEncoder.mediaCodec,
    );
  }

  /// Holds a real conversion inside the engine, so the session is converting.
  Future<void> startRunning(WidgetTester tester) => tester.runAsync(() async {
    entered = Completer<void>();
    finish = Completer<ConversionResult>();
    fixture.engine.onVideo = (input, directory, settings) {
      entered.complete();
      return finish.future;
    };
    running = fixture.session.convertVideo(plan);
    await entered.future;
  });

  Future<void> stopRunning(WidgetTester tester) async {
    if (running == null) return;
    await tester.runAsync(() async {
      if (!finish.isCompleted) {
        finish.completeError(const MediaFailure(MediaError.canceled));
      }
      await running;
    });
    running = null;
  }

  Future<void> mountQueue(
    WidgetTester tester, {
    ConverterSession? session,
    bool failed = false,
    VoidCallback? onReload,
    ValueChanged<String?>? onOpen,
    VoidCallback? onShowLibrary,
  }) => tester.pumpWidget(
    MaterialApp(
      home: QueuePage(
        session: session,
        failed: failed,
        onReload: onReload ?? () {},
        onOpen: onOpen ?? (_) {},
        onShowLibrary: onShowLibrary,
      ),
    ),
  );

  setUp(() => running = null);

  group('states without a running job', () {
    setUp(setUpFixture);

    testWidgets('loading shows a labelled progress indicator', (tester) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await mountQueue(tester);
      expect(find.text('Queue'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .semanticsLabel,
        'Loading saved jobs',
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('failed load keeps files and offers a reload', (tester) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      var reloads = 0;
      await mountQueue(tester, failed: true, onReload: () => reloads++);
      expect(
        find.text('Saved jobs could not be loaded. Your files were retained.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Reload saved jobs'));
      expect(reloads, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an empty queue says so and offers no actions', (tester) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await mountQueue(tester, session: fixture.session);
      expect(find.text('Nothing converting'), findsOneWidget);
      expect(
        find.text(
          'Choose one file or a batch of up to 20. They line up here and run one at a time.',
        ),
        findsOneWidget,
      );
      // Without a Library callback there is nothing to link to.
      expect(find.text('Choose files'), findsNothing);
      expect(find.text('Now'), findsNothing);
      expect(find.text('Needs attention'), findsNothing);
      expect(find.text('Recent'), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      var shown = 0;
      await mountQueue(
        tester,
        session: fixture.session,
        onShowLibrary: () => shown++,
      );
      await tester.tap(find.text('Choose files'));
      expect(shown, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an interrupted job needs attention and opens by its id', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      late ConverterSession recovered;
      final original = await tester.runAsync(() async {
        final store = JobStore(fixture.root);
        final original = await store.create(
          fixture.session.source!.input.file,
          plan.request,
        );
        await store.save(
          original.update(state: JobState.processing, runCount: 1),
        );
        final engine = TestMediaEngine();
        recovered = ConverterSession(
          inputs: InputController(
            InputStore(fixture.root),
            TestInputPlatform(fixture.root),
          ),
          jobs: JobController(store, engine),
          engine: engine,
        );
        await recovered.initialize();
        return original;
      });
      final opened = <String?>[];
      await mountQueue(tester, session: recovered, onOpen: opened.add);
      expect(recovered.jobs.records.single.state, JobState.interrupted);
      expect(find.text('Needs attention'), findsOneWidget);
      expect(find.text('Conversion interrupted'), findsOneWidget);
      expect(find.text('Nothing converting'), findsNothing);
      await tester.tap(find.text('Conversion interrupted'));
      expect(opened, [original!.id]);
      // Opening only navigates: nothing restarts by itself.
      expect((recovered.engine as TestMediaEngine).videoCount, 0);
      await tester.pumpWidget(const SizedBox());
      recovered.dispose();
    });

    testWidgets('canceled and completed jobs sit in their own sections', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      fixture.engine.onAudio = (_, _, _) async =>
          throw const MediaFailure(MediaError.canceled);
      await tester.runAsync(
        () async => fixture.session.convertAudio(
          AudioConversionPlan.create(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            target: AudioTarget.mp3,
          ),
        ),
      );
      final canceled = fixture.session.currentJob!;
      expect(canceled.state, JobState.canceled);
      fixture.engine.onVideo = null;
      await tester.runAsync(() => fixture.session.convertVideo(plan));
      final done = fixture.session.currentJob!;
      expect(done.state, JobState.completed);
      final opened = <String?>[];
      await mountQueue(tester, session: fixture.session, onOpen: opened.add);
      // The Library link is hidden until a callback is provided.
      expect(find.text('See all in Library'), findsNothing);
      var shown = 0;
      await mountQueue(
        tester,
        session: fixture.session,
        onOpen: opened.add,
        onShowLibrary: () => shown++,
      );
      expect(find.text('Needs attention'), findsOneWidget);
      expect(find.text('Conversion canceled'), findsOneWidget);
      expect(find.text('Recent'), findsOneWidget);
      expect(find.text('4 bytes · Converted to MP4'), findsOneWidget);
      expect(find.text('See all in Library'), findsOneWidget);
      expect(find.text('Nothing is converting right now.'), findsNothing);
      await tester.tap(find.text('See all in Library'));
      expect(shown, 1);
      await tester.tap(find.text('4 bytes · Converted to MP4'));
      await tester.tap(find.text('Conversion canceled'));
      expect(opened, [done.id, canceled.id]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'a compression that did not shrink the file never says smaller',
      (tester) async {
        addTearDown(() => disposeWidgetSession(tester, fixture));
        fixture.engine.onVideo = null;
        await tester.runAsync(() async {
          final compress = ConversionPlan.compress(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            encoder: VideoEncoder.mediaCodec,
            preset: CompressionPreset.higherQuality,
          );
          await fixture.session.convertVideo(compress);
        });
        final done = fixture.session.currentJob!;
        expect(done.state, JobState.completed);
        // The fixture writes a four-byte output for a four-byte source.
        expect(done.resultBytes, done.sourceBytes);
        await mountQueue(tester, session: fixture.session);
        expect(find.text('4 bytes · Converted to MP4'), findsOneWidget);
        expect(find.textContaining('Made smaller'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('finished work alone says nothing is converting', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      fixture.engine.onVideo = null;
      await tester.runAsync(() => fixture.session.convertVideo(plan));
      await mountQueue(tester, session: fixture.session);
      expect(find.text('Nothing is converting right now.'), findsOneWidget);
      expect(find.text('Recent'), findsOneWidget);
      expect(find.text('Needs attention'), findsNothing);
      expect(find.text('Nothing converting'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('running job', () {
    setUp(setUpFixture);

    testWidgets('the Now card names the file, step and progress', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await startRunning(tester);
      await mountQueue(tester, session: fixture.session);
      expect(find.text('Now'), findsOneWidget);
      expect(find.text('Beach_day.mov'), findsOneWidget);
      expect(find.text('Converting to MP4 · Step 2 of 3'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('File checked'), findsOneWidget);
      expect(find.text('Converting'), findsOneWidget);
      expect(find.text('Checking the result plays'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .5,
      );
      expect(find.text('Nothing converting'), findsNothing);
      fixture.engine.reportProgress!(1);
      await tester.pump();
      expect(find.text('99%'), findsOneWidget);
      await tester.runAsync(
        () async => fixture.engine.reportStage!(MediaStage.validating),
      );
      await tester.pump();
      expect(find.text('Converting to MP4 · Step 3 of 3'), findsOneWidget);
      expect(find.text('Converted'), findsOneWidget);
      expect(find.textContaining('%'), findsNothing);
      await stopRunning(tester);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('tapping the card opens the running job', (tester) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await startRunning(tester);
      final opened = <String?>[];
      await mountQueue(tester, session: fixture.session, onOpen: opened.add);
      await tester.tap(find.text('Beach_day.mov'));
      expect(opened, [null]);
      await stopRunning(tester);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Stop asks first, then stops through the shared cancel path', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await startRunning(tester);
      final opened = <String?>[];
      await mountQueue(tester, session: fixture.session, onOpen: opened.add);
      await tester.tap(find.byTooltip('Stop'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Cancel this conversion?'), findsOneWidget);
      expect(
        find.text(
          'Your original and earlier results will be kept. Processing may take a moment to stop safely.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep processing'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(fixture.engine.cancelCount, 0);
      expect(fixture.session.isCancelingConversion, isFalse);
      await tester.tap(find.byTooltip('Stop'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Stop conversion'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(fixture.session.isCancelingConversion, isTrue);
      expect(
        find.text(
          'Waiting for processing to stop safely. Your original is unchanged.',
        ),
        findsOneWidget,
      );
      expect(find.text('Converting to MP4 · Stopping'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.stop))
            .onPressed,
        isNull,
      );
      expect(opened, isEmpty);
      await stopRunning(tester);
      await tester.pump();
      expect(fixture.engine.cancelCount, 1);
      expect(fixture.session.currentJob!.state, JobState.canceled);
      expect(find.text('Now'), findsNothing);
      expect(find.text('Needs attention'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the processing route shows the same card and cancel copy', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await startRunning(tester);
      await tester.pumpWidget(
        MaterialApp(home: ProcessingPage(session: fixture.session)),
      );
      await tester.pump();
      expect(find.text('Beach_day.mov'), findsOneWidget);
      expect(find.text('Converting to MP4 · Step 2 of 3'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Cancel conversion'));
      await tester.tap(find.byTooltip('Cancel conversion'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Cancel this conversion?'), findsOneWidget);
      expect(find.text('Keep processing'), findsOneWidget);
      expect(find.text('Stop conversion'), findsOneWidget);
      await tester.tap(find.text('Keep processing'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(fixture.engine.cancelCount, 0);
      await stopRunning(tester);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('background note follows the processing policy', () {
    const expected = {
      ProcessingPolicy.foregroundOnly: 'Leaving it stops processing safely',
      ProcessingPolicy.foregroundService: 'subject to system limits',
      ProcessingPolicy.continuedProcessing: 'system has allowed this',
    };
    for (final entry in expected.entries) {
      group('${entry.key}', () {
        setUp(() => setUpFixture(lifecycle: _Lease(entry.key)));

        testWidgets('Now card repeats the processing page wording', (
          tester,
        ) async {
          addTearDown(() => disposeWidgetSession(tester, fixture));
          await startRunning(tester);
          await mountQueue(tester, session: fixture.session);
          expect(find.textContaining(entry.value), findsOneWidget);
          final queueNote = tester
              .widget<Text>(find.textContaining(entry.value))
              .data;
          await tester.pumpWidget(
            MaterialApp(home: ProcessingPage(session: fixture.session)),
          );
          await tester.pump();
          await tester.scrollUntilVisible(
            find.textContaining(entry.value),
            120,
          );
          expect(
            tester.widget<Text>(find.textContaining(entry.value)).data,
            queueNote,
          );
          expect(
            queueNote,
            processingPolicyMessage(fixture.session.jobs.processingPolicy),
          );
          await stopRunning(tester);
          await tester.pumpWidget(const SizedBox());
        });
      });
    }
  });

  group('accessibility', () {
    setUp(setUpFixture);

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      for (final brightness in Brightness.values) {
        for (final small in [true, false]) {
          testWidgets('Queue, processing and result: $platform $brightness '
              '${small ? '320x640 at 200%' : '430x932'}', (tester) async {
            addTearDown(() => disposeWidgetSession(tester, fixture));
            tester.view.physicalSize = small
                ? const Size(320, 640)
                : const Size(430, 932);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = small ? 2 : 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final handle = tester.ensureSemantics();
            try {
              final theme = AppTheme.forBrightness(brightness)
                  .copyWith(platform: platform);

              Future<void> settle() async {
                for (var i = 0; i < 200; i++) {
                  await tester.runAsync(
                    () => Future<void>.delayed(const Duration(milliseconds: 5)),
                  );
                  await tester.pump(const Duration(milliseconds: 20));
                  if (!tester.binding.hasScheduledFrame) return;
                }
                fail('The page did not become idle');
              }

              Future<void> mount(Widget page) async {
                await tester.pumpWidget(
                  MaterialApp(key: UniqueKey(), theme: theme, home: page),
                );
                await settle();
              }

              Future<void> audit(String page, {bool scroll = true}) async {
                for (var viewport = 0; viewport < 60; viewport++) {
                  expect(tester.takeException(), isNull, reason: page);
                  await expectLater(
                    tester,
                    meetsGuideline(labeledTapTargetGuideline),
                    reason: page,
                  );
                  await expectLater(
                    tester,
                    meetsGuideline(
                      platform == TargetPlatform.android
                          ? androidTapTargetGuideline
                          : iOSTapTargetGuideline,
                    ),
                    reason: page,
                  );
                  await expectLater(
                    tester,
                    meetsGuideline(textContrastGuideline),
                    reason: page,
                  );
                  final scrollable = find.byType(Scrollable);
                  if (!scroll || scrollable.evaluate().isEmpty) return;
                  final position = tester
                      .state<ScrollableState>(scrollable.first)
                      .position;
                  if (position.extentAfter < 1) return;
                  await tester.drag(
                    scrollable.first,
                    Offset(0, -position.viewportDimension * .7),
                  );
                  await settle();
                }
                fail('Could not traverse all of $page');
              }

              await mount(
                QueuePage(
                  session: fixture.session,
                  onReload: () {},
                  onOpen: (_) {},
                ),
              );
              await audit('Queue empty');

              await startRunning(tester);
              await mount(
                QueuePage(
                  session: fixture.session,
                  onReload: () {},
                  onOpen: (_) {},
                ),
              );
              await audit('Queue with a running job');
              await tester.ensureVisible(find.byTooltip('Stop'));
              await tester.pump();
              await tester.tap(find.byTooltip('Stop'));
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 400));
              expect(find.text('Cancel this conversion?'), findsOneWidget);
              expect(
                find.byType(CupertinoAlertDialog),
                platform == TargetPlatform.iOS ? findsOneWidget : findsNothing,
              );
              await audit('Queue cancel confirmation', scroll: false);
              await tester.tap(find.text('Keep processing'));
              await settle();

              await mount(ProcessingPage(session: fixture.session));
              expect(
                tester
                    .getSemantics(find.text('Processing media'))
                    .getSemanticsData()
                    .flagsCollection
                    .isHeader,
                isTrue,
              );
              await audit('Processing');
              final cancel = find.byTooltip('Cancel conversion');
              await tester.ensureVisible(cancel);
              await tester.pump();
              await tester.tap(cancel);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 400));
              expect(find.text('Cancel this conversion?'), findsOneWidget);
              await audit('Processing cancel confirmation', scroll: false);
              await tester.tap(find.text('Keep processing'));
              await settle();
              await stopRunning(tester);
              await tester.pump();

              final canceled = fixture.session.currentJob!;
              expect(canceled.state, JobState.canceled);
              await mount(
                ProcessingPage(session: fixture.session, jobId: canceled.id),
              );
              await audit('Processing, canceled job');
              await mount(
                QueuePage(
                  session: fixture.session,
                  onReload: () {},
                  onOpen: (_) {},
                ),
              );
              await audit('Queue needing attention');

              fixture.engine.onVideo = null;
              await tester.runAsync(() => fixture.session.convertVideo(plan));
              final result = ResultController(
                fixture.session,
                fixture.session.currentJob!.id,
              );
              await tester.runAsync(result.load);
              await mount(ResultView(controller: result));
              await audit('Result');
              await mount(
                QueuePage(
                  session: fixture.session,
                  onReload: () {},
                  onOpen: (_) {},
                ),
              );
              await audit('Queue with a finished job');
              result.dispose();
              await tester.pumpWidget(const SizedBox());
            } finally {
              await tester.pumpWidget(const SizedBox());
              handle.dispose();
            }
          });
        }
      }
    }
  });

  group('result summary', () {
    setUp(setUpFixture);

    testWidgets('names the saved file and keeps the audio wording', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      fixture.engine.onAudio = null;
      await tester.runAsync(
        () async => fixture.session.convertAudio(
          AudioConversionPlan.create(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            target: AudioTarget.m4a,
          ),
        ),
      );
      final controller = ResultController(
        fixture.session,
        fixture.session.currentJob!.id,
      );
      await tester.runAsync(controller.load);
      await tester.pumpWidget(
        MaterialApp(home: ResultView(controller: controller)),
      );
      expect(find.byKey(const Key('result-open')), findsOneWidget);
      expect(find.text('Verified'), findsOneWidget);
      expect(find.text('Beach_day.m4a'), findsOneWidget);
      // Duration is shown once, on the preview, not repeated beside the name.
      expect(
        find.descendant(
          of: find.byType(ResultPreview),
          matching: find.text('1:42'),
        ),
        findsOneWidget,
      );
      expect(find.text('1:42'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Media details'), findsOneWidget);
      expect(find.byKey(const Key('result-open')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });

    testWidgets('a larger result is never described as a reduction', (
      tester,
    ) async {
      addTearDown(() => disposeWidgetSession(tester, fixture));
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() => fixture.session.convertVideo(plan));
      final controller = ResultController(
        fixture.session,
        fixture.session.currentJob!.id,
      );
      await tester.runAsync(controller.load);
      // The fixture's source and output are both four bytes; a smaller source
      // makes the output the larger file.
      final verified = controller.artifact!;
      controller.artifact = ResultArtifact(
        result: verified.result,
        request: verified.request,
        sourceBytes: 2,
        sourceSha256: verified.sourceSha256,
        resultSha256: verified.resultSha256,
      );
      await tester.pumpWidget(
        MaterialApp(home: ResultView(controller: controller)),
      );
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('larger'), findsOneWidget);
      expect(find.text('smaller'), findsNothing);
      expect(find.textContaining('Saved '), findsNothing);
      expect(find.text('Try Make smaller for a smaller file.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    });
  });
}
