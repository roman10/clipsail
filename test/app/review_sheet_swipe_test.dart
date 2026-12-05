import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/review_page_route.dart';

import '../support/compression_sample_fixture.dart';
import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';
import '../support/widget_thumbnail_drain.dart';

Future<void> _drain(WidgetTester tester, bool Function() ready) async {
  for (var frame = 0; frame < 300; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) {
      return;
    }
  }
  fail('Swipe owner did not drain within 300 bounded frames');
}

Future<BuildContext> _open(
  WidgetTester tester,
  WidgetBuilder page, {
  ReviewSheetRoute<void> Function(WidgetBuilder)? routeBuilder,
  TargetPlatform platform = TargetPlatform.iOS,
}) async {
  late BuildContext sheetContext;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () {
              Widget builder(BuildContext context) {
                sheetContext = context;
                return page(context);
              }

              Navigator.of(context).push<void>(
                routeBuilder?.call(builder) ??
                    reviewPageRoute<void>(context: context, builder: builder),
              );
            },
            child: const Text('Root'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Root'));
  await _drain(
    tester,
    () =>
        ModalRoute.of(sheetContext)!.animation!.status ==
        AnimationStatus.completed,
  );
  return sheetContext;
}

Widget _review(bool Function() allowed) => ReviewPopScope<void>(
  canPop: allowed,
  child: Scaffold(
    appBar: AppBar(title: const Text('Swipe review')),
    body: const Text('Current review'),
  ),
);

Future<void> _swipe(WidgetTester tester, Finder header) =>
    tester.timedDrag(header, const Offset(0, 500), const Duration(seconds: 1));

class _HeldWillPopSheet extends ReviewSheetRoute<void> {
  _HeldWillPopSheet({required super.builder});
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<RoutePopDisposition> willPop() async {
    entered.complete();
    await release.future;
    return RoutePopDisposition.pop;
  }
}

void main() {
  testWidgets('idle iOS sheet swipes out and balances the navigator gesture', (
    tester,
  ) async {
    final context = await _open(tester, (_) => _review(() => true));
    final route = ModalRoute.of(context)! as ReviewSheetRoute<void>;
    final navigator = Navigator.of(context);
    expect(route.enableDrag, isFalse); // Unsafe SDK controller stays disabled.
    await _swipe(tester, find.text('Swipe review'));
    await tester.pumpAndSettle();
    expect(find.text('Current review'), findsNothing);
    expect(find.text('Root'), findsOneWidget);
    expect(navigator.userGestureInProgress, isFalse);
  });

  testWidgets('short and canceled gestures restore the same idle sheet', (
    tester,
  ) async {
    final context = await _open(tester, (_) => _review(() => true));
    final route = ModalRoute.of(context)!;
    await tester.timedDrag(
      find.text('Swipe review'),
      const Offset(0, 70),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(route.isCurrent, isTrue);
    expect(route.animation!.value, 1);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Swipe review')),
    );
    await gesture.moveBy(const Offset(0, 24));
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump();
    expect(route.animation!.value, lessThan(1));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(route.animation!.value, 1);
    expect(Navigator.of(context).userGestureInProgress, isFalse);
  });

  testWidgets(
    'live owner before rebuild blocks the beginning of a swipe and direct pop',
    (tester) async {
      var allowed = true;
      final context = await _open(tester, (_) => _review(() => allowed));
      final route = ModalRoute.of(context)!;
      allowed =
          false; // No pump: cached PopScope still has its last idle value.
      expect(route.popDisposition, RoutePopDisposition.doNotPop);
      await _swipe(tester, find.text('Swipe review'));
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(route.isCurrent, isTrue);
      expect(route.animation!.value, 1);
      expect(Navigator.of(context).userGestureInProgress, isFalse);
      allowed = true;
      await _swipe(tester, find.text('Swipe review'));
      await tester.pumpAndSettle();
      expect(find.text('Root'), findsOneWidget);
    },
  );

  testWidgets(
    'owner acquired during drag snaps back and requires a new gesture',
    (tester) async {
      var allowed = true;
      final context = await _open(tester, (_) => _review(() => allowed));
      final route = ModalRoute.of(context)!;
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Swipe review')),
      );
      await gesture.moveBy(const Offset(0, 24));
      await gesture.moveBy(const Offset(0, 120));
      await tester.pump();
      expect(route.animation!.value, lessThan(1));
      allowed = false;
      await gesture.moveBy(const Offset(0, 300));
      allowed =
          true; // Releasing the owner cannot revive this canceled gesture.
      await gesture.up();
      await tester.pumpAndSettle();
      expect(route.isCurrent, isTrue);
      expect(route.animation!.value, 1);
      expect(Navigator.of(context).userGestureInProgress, isFalse);
      await _swipe(tester, find.text('Swipe review'));
      await tester.pumpAndSettle();
      expect(find.text('Root'), findsOneWidget);
    },
  );

  testWidgets(
    'maybePop rejection after its async boundary restores instead of stranding sheet',
    (tester) async {
      var allowed = true;
      late _HeldWillPopSheet route;
      final context = await _open(
        tester,
        (_) => _review(() => allowed),
        routeBuilder: (builder) => route = _HeldWillPopSheet(builder: builder),
      );
      await _swipe(tester, find.text('Swipe review'));
      await tester.pump();
      expect(route.entered.isCompleted, isTrue);
      allowed = false;
      route.release.complete();
      await tester.pumpAndSettle();
      expect(route.isCurrent, isTrue);
      expect(route.animation!.value, 1);
      expect(Navigator.of(context).userGestureInProgress, isFalse);
    },
  );

  testWidgets(
    'replacement during a drag stays replaced and returns once to root',
    (tester) async {
      final context = await _open(tester, (_) => _review(() => true));
      final navigator = Navigator.of(context);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Swipe review')),
      );
      await gesture.moveBy(const Offset(0, 24));
      await gesture.moveBy(const Offset(0, 100));
      await tester.pump();
      unawaited(
        navigator.pushReplacement<void, void>(
          MaterialPageRoute(
            builder: (_) =>
                const Scaffold(body: Text('Processing replacement')),
          ),
        ),
      );
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('Processing replacement'), findsOneWidget);
      expect(find.text('Current review'), findsNothing);
      expect(navigator.userGestureInProgress, isFalse);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(find.text('Root'), findsOneWidget);
    },
  );

  testWidgets('reactivated sheet guard still reads an owner before rebuild', (
    tester,
  ) async {
    final key = GlobalKey();
    var left = true, allowed = true;
    late StateSetter rebuild;
    final context = await _open(
      tester,
      (_) => StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          final review = ReviewPopScope<void>(
            key: key,
            canPop: () => allowed,
            child: Scaffold(
              appBar: AppBar(title: const Text('Swipe review')),
              body: const Text('Current review'),
            ),
          );
          return Stack(
            children: [
              Positioned.fill(
                key: const ValueKey('left'),
                child: left ? review : const SizedBox(),
              ),
              Positioned.fill(
                key: const ValueKey('right'),
                child: left ? const SizedBox() : review,
              ),
            ],
          );
        },
      ),
    );
    final route = ModalRoute.of(context)!;
    rebuild(() => left = false);
    await tester.pump();
    allowed =
        false; // Synchronous owner acquisition before another widget build.
    expect(route.popDisposition, RoutePopDisposition.doNotPop);
    await _swipe(tester, find.text('Swipe review'));
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(route.isCurrent, isTrue);
    expect(route.animation!.value, 1);
    expect(Navigator.of(context).userGestureInProgress, isFalse);
    rebuild(() => allowed = true);
    await tester.pump();
    await _swipe(tester, find.text('Swipe review'));
    await tester.pumpAndSettle();
    expect(find.text('Root'), findsOneWidget);
  });

  testWidgets(
    'Android review keeps its Material route and vertical drag does not dismiss',
    (tester) async {
      final context = await _open(
        tester,
        (_) => _review(() => true),
        platform: TargetPlatform.android,
      );
      expect(ModalRoute.of(context), isA<MaterialPageRoute<void>>());
      await _swipe(tester, find.text('Swipe review'));
      await tester.pumpAndSettle();
      expect(find.text('Current review'), findsOneWidget);
      await Navigator.of(context).maybePop();
      await tester.pumpAndSettle();
      expect(find.text('Root'), findsOneWidget);
    },
  );

  for (final audio in [false, true]) {
    testWidgets(
      'actual ${audio ? 'audio' : 'video'} Setup rejects input and tools owners then swipes without Start',
      (tester) async {
        final fixture = (await tester.runAsync(
          () => SessionFixture.create(previewFilmstrip: EmptySampleFilmstrip()),
        ))!;
        final releaseInput = Completer<bool>();
        final toolsEntered = Completer<void>(),
            releaseTools = Completer<void>();
        try {
          await tester.runAsync(() => fixture.session.acquire(InputKind.files));
          final source = fixture.session.source;
          final context = await _open(
            tester,
            (_) => audio
                ? AudioConfigurePage(
                    session: fixture.session,
                    onStart: (_) => fail('No Start authorized'),
                  )
                : ConfigurePage(
                    session: fixture.session,
                    onStart: (_) => fail('No Start authorized'),
                  ),
          );
          await settleMediaSetup(tester, fixture.session);
          final header = find
              .text(audio ? 'Extract audio' : 'Convert to MP4')
              .first;
          fixture.input.onAcquire = (_, _, _) => releaseInput.future;
          final acquiring = fixture.session.acquire(InputKind.files);
          await _drain(tester, () => fixture.session.isAcquiring);
          await _swipe(tester, header);
          await tester.pumpAndSettle();
          expect(ModalRoute.of(context)!.isCurrent, isTrue);
          releaseInput.complete(false);
          await _drain(tester, () => !fixture.session.isBusy);
          await acquiring;
          final drag = await tester.startGesture(tester.getCenter(header));
          await drag.moveBy(const Offset(0, 24));
          await drag.moveBy(const Offset(0, 100));
          await tester.pump();
          expect(ModalRoute.of(context)!.animation!.value, lessThan(1));
          final tools = fixture.session.withAppTools(() async {
            toolsEntered.complete();
            await releaseTools.future;
          });
          expect(toolsEntered.isCompleted, isTrue);
          expect(fixture.session.isBusy, isTrue);
          // No rebuild after real owner acquisition: the live predicate must win.
          await drag.moveBy(const Offset(0, 350));
          await drag.up();
          await tester.pumpAndSettle();
          expect(ModalRoute.of(context)!.isCurrent, isTrue);
          expect(ModalRoute.of(context)!.animation!.value, 1);
          releaseTools.complete();
          await _drain(tester, () => !fixture.session.isBusy);
          await tools;
          expect(identical(fixture.session.source, source), isTrue);
          await _swipe(tester, header);
          await tester.pumpAndSettle();
          expect(find.text('Root'), findsOneWidget);
          expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
          expect(fixture.session.jobs.records, isEmpty);
        } finally {
          if (!releaseInput.isCompleted) {
            releaseInput.complete(false);
          }
          if (!releaseTools.isCompleted) {
            releaseTools.complete();
          }
          await tester.pumpWidget(const SizedBox());
          await _drain(tester, () => !fixture.session.isBusy);
          await drainWidgetThumbnails(tester, fixture.session);
          await tester.runAsync(fixture.dispose);
        }
      },
    );
  }

  testWidgets(
    'actual compression sample owner rejects swipe then idle Cancel gesture admits no job',
    (tester) async {
      final fixture = (await tester.runAsync(SampleFixture.create))!;
      final entered = Completer<void>(), release = Completer<void>();
      try {
        final source = fixture.session.source;
        final context = await _open(
          tester,
          (_) => ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (_) => fail('No Start authorized'),
          ),
        );
        await settleMediaSetup(tester, fixture.session);
        final plan = (await tester.runAsync(fixture.plan))!;
        final sample = fixture.session.withCompressionSample(plan, (_) async {
          entered.complete();
          await release.future;
        });
        await _drain(tester, () => entered.isCompleted);
        await _swipe(tester, find.text('Make smaller').first);
        await tester.pumpAndSettle();
        expect(ModalRoute.of(context)!.isCurrent, isTrue);
        release.complete();
        await _drain(tester, () => !fixture.session.isBusy);
        await sample;
        await _swipe(tester, find.text('Make smaller').first);
        await tester.pumpAndSettle();
        expect(find.text('Root'), findsOneWidget);
        expect(identical(fixture.session.source, source), isTrue);
        expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        expect(fixture.engine.sampleCount, 0);
        expect(fixture.jobs.records, isEmpty);
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        await tester.pumpWidget(const SizedBox());
        await _drain(tester, () => !fixture.session.isBusy);
        await drainWidgetThumbnails(tester, fixture.session);
        await tester.runAsync(fixture.dispose);
      }
    },
  );

  testWidgets(
    'actual active job owner prevents Setup swipe until its one conversion completes',
    (tester) async {
      final fixture = (await tester.runAsync(
        () => SessionFixture.create(previewFilmstrip: EmptySampleFilmstrip()),
      ))!;
      final entered = Completer<void>(), release = Completer<void>();
      try {
        await tester.runAsync(() => fixture.session.acquire(InputKind.files));
        final context = await _open(
          tester,
          (_) => ConfigurePage(
            session: fixture.session,
            onStart: (_) => fail('No additional Start authorized'),
          ),
        );
        await settleMediaSetup(tester, fixture.session);
        final plan = (await tester.runAsync(
          () async => ConversionPlan.mp4(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            encoder: VideoEncoder.mediaCodec,
          ),
        ))!;
        fixture.engine.onVideo = (input, output, settings) async {
          entered.complete();
          await release.future;
          return fixture.engine.publishVideo(input, output, settings);
        };
        final converting = fixture.session.convertVideo(plan);
        await _drain(tester, () => entered.isCompleted);
        await _swipe(tester, find.text('Convert to MP4').first);
        await tester.pumpAndSettle();
        expect(ModalRoute.of(context)!.isCurrent, isTrue);
        release.complete();
        await _drain(tester, () => !fixture.session.isBusy);
        await converting;
        await _swipe(tester, find.text('Convert to MP4').first);
        await tester.pumpAndSettle();
        expect(find.text('Root'), findsOneWidget);
        expect(fixture.engine.videoCount, 1);
        expect(fixture.session.jobs.records.single.state.name, 'completed');
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        await tester.pumpWidget(const SizedBox());
        await _drain(tester, () => !fixture.session.isBusy);
        await drainWidgetThumbnails(tester, fixture.session);
        await tester.runAsync(fixture.dispose);
      }
    },
  );

  testWidgets(
    'actual Result export owner blocks swipe; idle swipe preserves result and never exports twice',
    (tester) async {
      final fixture = (await tester.runAsync(SessionFixture.create))!;
      final entered = Completer<void>(), release = Completer<void>();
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
          () =>
              find.byType(ResultView).evaluate().isNotEmpty &&
              !tester
                  .widget<ResultView>(find.byType(ResultView))
                  .controller
                  .busy &&
              tester
                      .widget<ResultView>(find.byType(ResultView))
                      .controller
                      .artifact !=
                  null,
        );
        final controller = tester
            .widget<ResultView>(find.byType(ResultView))
            .controller;
        fixture.platform.onChoose = () async {
          entered.complete();
          await release.future;
        };
        final exporting = controller.save('sheet-swipe-result.mp4');
        await _drain(tester, () => entered.isCompleted);
        await _swipe(tester, find.text('Your result'));
        // The held export deliberately keeps its progress indicator ticking.
        await tester.pump(const Duration(milliseconds: 500));
        expect(ModalRoute.of(context)!.isCurrent, isTrue);
        expect(ModalRoute.of(context)!.animation!.value, 1);
        release.complete();
        await _drain(tester, () => !controller.busy && !fixture.session.isBusy);
        await exporting;
        await _swipe(tester, find.text('Your result'));
        await tester.pumpAndSettle();
        expect(find.text('Root'), findsOneWidget);
        expect(fixture.engine.videoCount, 1);
        expect(
          await tester.runAsync(() => fixture.session.jobs.store.load(id)),
          isNotNull,
        );
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        await tester.pumpWidget(const SizedBox());
        await _drain(tester, () => !fixture.session.isBusy);
        await drainWidgetThumbnails(tester, fixture.session);
        await tester.runAsync(fixture.dispose);
      }
    },
  );
}
