import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/media_filmstrip.dart';
import 'package:video_converter/shared/review_page_route.dart';

import '../support/compression_sample_fixture.dart';
import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';

class _HeldFilmstrip extends MediaFilmstrip {
  final entered = Completer<void>();
  final release = Completer<List<Uint8List>>();
  @override
  Future<List<Uint8List>> extract({
    required File input,
    required Directory temporaryRoot,
  }) {
    entered.complete();
    return release.future;
  }
}

Future<void> _drain(
  WidgetTester tester,
  bool Function() ready, {
  String Function()? diagnostic,
}) async {
  for (var i = 0; i < 300; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail(
    'Navigation operation did not settle within bounded frames'
    '${diagnostic == null ? '' : '\n${diagnostic()}'}',
  );
}

Future<BuildContext> _open(
  WidgetTester tester,
  WidgetBuilder page, {
  TargetPlatform platform = TargetPlatform.iOS,
}) async {
  late BuildContext pageContext;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              reviewPageRoute<void>(
                context: context,
                builder: (context) {
                  pageContext = context;
                  return page(context);
                },
              ),
            ),
            child: const Text('Open review'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open review'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  return pageContext;
}

void main() {
  testWidgets(
    'iOS sheet respects PopScope for direct pop, back and disabled drag',
    (tester) async {
      final allowed = ValueNotifier(false);
      var rejected = 0;
      var disposed = false;
      final context = await _open(
        tester,
        (_) => ValueListenableBuilder(
          valueListenable: allowed,
          builder: (context, canPop, _) => PopScope<void>(
            canPop: canPop,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) rejected++;
            },
            child: Scaffold(
              appBar: AppBar(title: const Text('Review')),
              body: const Text('Guarded review'),
            ),
          ),
        ),
      );
      final route = ModalRoute.of(context)! as ReviewSheetRoute<void>;
      route.popped.then((_) => disposed = true);
      expect(route.enableDrag, isFalse);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(rejected, 1);
      expect(disposed, isFalse);
      await Navigator.of(context).maybePop();
      await tester.pumpAndSettle();
      expect(rejected, 2);
      await tester.dragFrom(const Offset(200, 90), const Offset(0, 500));
      await tester.pumpAndSettle();
      expect(find.text('Guarded review'), findsOneWidget);
      expect(route.animation!.value, 1);
      allowed.value = true;
      await tester.pump();
      await Navigator.of(context).maybePop();
      await tester.pumpAndSettle();
      expect(find.text('Open review'), findsOneWidget);
      expect(disposed, isTrue);
      allowed.dispose();
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final audio in [false, true]) {
      testWidgets(
        '$platform ${audio ? 'audio' : 'video'} Setup Start replaces review once and result returns to root',
        (tester) async {
          final fixture = (await tester.runAsync(
            () =>
                SessionFixture.create(previewFilmstrip: EmptySampleFilmstrip()),
          ))!;
          try {
            await tester.runAsync(
              () => fixture.session.acquire(InputKind.files),
            );
            var startCallbacks = 0;
            var startReturns = 0;
            Object? startException;
            final context = await _open(
              tester,
              (context) => audio
                  ? AudioConfigurePage(
                      session: fixture.session,
                      onStart: (plan) async {
                        startCallbacks++;
                        try {
                          await ProcessingPage.startAudio(
                            context,
                            fixture.session,
                            plan,
                          );
                        } catch (error) {
                          startException = error;
                          rethrow;
                        } finally {
                          startReturns++;
                        }
                      },
                    )
                  : ConfigurePage(
                      session: fixture.session,
                      onStart: (plan) async {
                        startCallbacks++;
                        try {
                          await ProcessingPage.start(
                            context,
                            fixture.session,
                            plan,
                          );
                        } catch (error) {
                          startException = error;
                          rethrow;
                        } finally {
                          startReturns++;
                        }
                      },
                    ),
              platform: platform,
            );
            await settleMediaSetup(tester, fixture.session);
            expect(
              ModalRoute.of(context),
              platform == TargetPlatform.iOS
                  ? isA<ReviewSheetRoute<void>>()
                  : isA<MaterialPageRoute<void>>(),
            );
            expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
            final bar = find.byType(SetupBar);
            final start = find.descendant(
              of: bar,
              matching: find.byType(FilledButton),
            );
            final setupRouteBeforeTap = ModalRoute.of(context)!;
            final setupPopDispositionBeforeTap =
                setupRouteBeforeTap.popDisposition.name;
            final startEnabledBeforeTap =
                tester.widget<FilledButton>(start).onPressed != null;
            final startBoundsBeforeTap = tester.getRect(start);
            await tester.tap(start);
            await _drain(
              tester,
              () =>
                  !fixture.session.isBusy &&
                  fixture.session.currentJob?.state.name == 'completed',
              diagnostic: () => {
                'platform': platform.name,
                'audio': audio,
                'startEnabledBeforeTap': startEnabledBeforeTap,
                'startBoundsBeforeTap': startBoundsBeforeTap,
                'startCallbacks': startCallbacks,
                'startReturns': startReturns,
                'startException': startException,
                'setupRouteType': setupRouteBeforeTap.runtimeType,
                'setupPopDispositionBeforeTap': setupPopDispositionBeforeTap,
                'setupRouteStillCurrent': setupRouteBeforeTap.isCurrent,
                'setupRouteStillActive': setupRouteBeforeTap.isActive,
                'processingRouteDispositions': find
                    .byType(ProcessingPage)
                    .evaluate()
                    .map(
                      (element) => ModalRoute.of(element)?.popDisposition.name,
                    )
                    .toList(),
                'selectedInputAttempt': fixture.session.source?.input.attempt,
                'acquisition': fixture.session.acquisition.name,
                'sourceMessage': fixture.session.message,
                'isBusy': fixture.session.isBusy,
                'isConverting': fixture.session.isConverting,
                'isGeneratingThumbnail': fixture.session.isGeneratingThumbnail,
                'conversionError': fixture.session.conversionError,
                'conversionMessage': fixture.session.conversionMessage,
                'currentJob': fixture.session.currentJob?.id,
                'currentJobState': fixture.session.currentJob?.state.name,
                'currentJobError': fixture.session.currentJob?.error?.name,
                'currentJobRequest': fixture.session.currentJob?.request
                    .toJson(),
                'jobs': fixture.session.jobs.records
                    .map((job) => '${job.id}:${job.state.name}')
                    .toList(),
                'videoCount': fixture.engine.videoCount,
                'audioCount': fixture.engine.audioCount,
                'probeCount': fixture.engine.probeCount,
                'processingPages': find
                    .byType(ProcessingPage)
                    .evaluate()
                    .length,
                'videoSetupPages': find.byType(ConfigurePage).evaluate().length,
                'audioSetupPages': find
                    .byType(AudioConfigurePage)
                    .evaluate()
                    .length,
              }.toString(),
            );
            await tester.pumpAndSettle();
            expect(find.byType(ProcessingPage), findsOneWidget);
            expect(fixture.engine.videoCount + fixture.engine.audioCount, 1);
            await tester.ensureVisible(find.text('View result'));
            await tester.tap(find.text('View result'));
            await _drain(
              tester,
              () => find
                  .text(audio ? 'Your audio is ready.' : 'Your video is ready.')
                  .evaluate()
                  .isNotEmpty,
            );
            await _drain(
              tester,
              () => !tester
                  .widget<ResultView>(find.byType(ResultView))
                  .controller
                  .busy,
            );
            await tester.pumpAndSettle();
            final resultContext = tester.element(find.byType(ResultPage));
            expect(
              ModalRoute.of(resultContext),
              platform == TargetPlatform.iOS
                  ? isA<ReviewSheetRoute<void>>()
                  : isA<MaterialPageRoute<void>>(),
            );
            if (platform == TargetPlatform.iOS) {
              await tester.tap(find.text('Done'));
            } else {
              await tester.pageBack();
            }
            await tester.pumpAndSettle();
            expect(find.text('Open review'), findsOneWidget);
            expect(find.byType(ConfigurePage), findsNothing);
            expect(find.byType(AudioConfigurePage), findsNothing);
            expect(fixture.engine.videoCount + fixture.engine.audioCount, 1);
          } finally {
            await tester.pumpWidget(const SizedBox());
            await _drain(tester, () => !fixture.session.isBusy);
            await tester.runAsync(fixture.dispose);
          }
        },
      );
    }
  }

  testWidgets(
    'iOS Setup blocks acquisition and sample owner then Cancel releases route without Start',
    (tester) async {
      final fixture = (await tester.runAsync(SampleFixture.create))!;
      try {
        final source = fixture.session.source!;
        final context = await _open(
          tester,
          (_) => ConfigurePage(
            session: fixture.session,
            onStart: (_) => fail('No Start authorized'),
          ),
        );
        await settleMediaSetup(tester, fixture.session);
        final plan = (await tester.runAsync(fixture.plan))!;
        final sampleEntered = Completer<void>(),
            releaseSample = Completer<void>();
        final sample = fixture.session.withCompressionSample(plan, (_) async {
          sampleEntered.complete();
          await releaseSample.future;
        });
        await _drain(tester, () => sampleEntered.isCompleted);
        expect(
          ModalRoute.of(context)!.popDisposition,
          RoutePopDisposition.doNotPop,
        );
        Navigator.of(context).pop();
        await tester.pumpAndSettle();
        expect(find.byType(ConfigurePage), findsOneWidget);
        releaseSample.complete();
        await _drain(tester, () => !fixture.session.isBusy);
        await sample;
        expect(identical(fixture.session.source, source), isTrue);
        final picker = Completer<bool>();
        fixture.input.onAcquire = (_, _, _) => picker.future;
        final acquisition = fixture.session.acquire(InputKind.files);
        await tester.pump();
        expect(fixture.session.isAcquiring, isTrue);
        Navigator.of(context).pop();
        await tester.pumpAndSettle();
        expect(find.byType(ConfigurePage), findsOneWidget);
        picker.complete(false);
        await _drain(tester, () => !fixture.session.isBusy);
        await acquisition;
        await tester.tap(find.text('Cancel').first);
        await tester.pumpAndSettle();
        expect(find.text('Open review'), findsOneWidget);
        expect(fixture.engine.videoCount, 0);
        expect(fixture.engine.sampleCount, 0);
        expect(fixture.jobs.records, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(fixture.dispose);
      }
    },
  );

  testWidgets(
    'iOS Setup protects actual held preview extraction then permits Cancel',
    (tester) async {
      final strip = _HeldFilmstrip();
      final fixture = (await tester.runAsync(
        () => SessionFixture.create(previewFilmstrip: strip),
      ))!;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => fixture.root.absolute.path,
      );
      try {
        await tester.runAsync(() => fixture.session.acquire(InputKind.files));
        final context = await _open(
          tester,
          (_) => ConfigurePage(
            session: fixture.session,
            onStart: (_) => fail('No Start authorized'),
          ),
        );
        await _drain(tester, () => strip.entered.isCompleted);
        expect(
          ModalRoute.of(context)!.popDisposition,
          RoutePopDisposition.doNotPop,
        );
        Navigator.of(context).pop();
        await tester.pumpAndSettle();
        expect(find.byType(ConfigurePage), findsOneWidget);
        strip.release.complete([]);
        await _drain(tester, () => !fixture.session.isBusy);
        await tester.tap(find.text('Cancel').first);
        await tester.pumpAndSettle();
        expect(find.text('Open review'), findsOneWidget);
        expect(fixture.engine.videoCount, 0);
        expect(fixture.session.jobs.records, isEmpty);
      } finally {
        if (!strip.release.isCompleted) strip.release.complete([]);
        await tester.pumpWidget(const SizedBox());
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        await tester.runAsync(fixture.dispose);
      }
    },
  );

  testWidgets(
    'iOS Result holds export ownership until completion then Done preserves result',
    (tester) async {
      final fixture = (await tester.runAsync(SessionFixture.create))!;
      try {
        await tester.runAsync(() async {
          await fixture.session.acquire(InputKind.files);
          await fixture.session.convertVideo(
            ConversionPlan.mp4(
              source: fixture.session.source!,
              capabilities: await fixture.engine.initialize(),
              encoder: VideoEncoder.mediaCodec,
            ),
          );
        });
        final id = fixture.session.currentJob!.id;
        final context = await _open(
          tester,
          (_) => ResultPage(session: fixture.session, jobId: id),
        );
        await _drain(
          tester,
          () => find.text('Your video is ready.').evaluate().isNotEmpty,
        );
        await _drain(
          tester,
          () => !tester
              .widget<ResultView>(find.byType(ResultView))
              .controller
              .busy,
        );
        await tester.pumpAndSettle();
        final controller = tester
            .widget<ResultView>(find.byType(ResultView))
            .controller;
        final entered = Completer<void>(), release = Completer<void>();
        fixture.platform.onChoose = () async {
          entered.complete();
          await release.future;
        };
        final exporting = controller.save('sheet-result.mp4');
        await _drain(tester, () => entered.isCompleted);
        expect(
          ModalRoute.of(context)!.popDisposition,
          RoutePopDisposition.doNotPop,
        );
        Navigator.of(context).pop();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(ResultPage), findsOneWidget);
        await tester.scrollUntilVisible(find.text('Convert another file'), 200);
        expect(
          tester
              .widget<TextButton>(
                find.widgetWithText(TextButton, 'Convert another file'),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Done'))
              .onPressed,
          isNull,
        );
        release.complete();
        await _drain(tester, () => !controller.busy && !fixture.session.isBusy);
        await exporting;
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(find.text('Open review'), findsOneWidget);
        expect(fixture.engine.videoCount, 1);
        expect(
          await tester.runAsync(() => fixture.session.jobs.store.load(id)),
          isNotNull,
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(fixture.dispose);
      }
    },
  );
}
