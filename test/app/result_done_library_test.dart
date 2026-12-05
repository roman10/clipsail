import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/review_page_route.dart';

import '../support/session_fixture.dart';
import '../support/widget_thumbnail_drain.dart';

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var frame = 0; frame < 300; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail('Result navigation did not settle');
}

Future<void> _result(
  WidgetTester tester,
  SessionFixture fixture,
  BuildContext context,
) async {
  Navigator.of(context).push<void>(
    reviewPageRoute<void>(
      context: context,
      builder: (_) => ResultPage(
        session: fixture.session,
        jobId: fixture.session.currentJob!.id,
      ),
    ),
  );
  await _wait(
    tester,
    () =>
        find.byType(ResultView).evaluate().isNotEmpty &&
        !tester.widget<ResultView>(find.byType(ResultView)).controller.busy &&
        tester.widget<ResultView>(find.byType(ResultView)).controller.hasLoaded,
  );
  await tester.pump(const Duration(milliseconds: 300));
  await _wait(tester, () => !fixture.session.isBusy);
  await tester.pumpAndSettle();
}

class _InternallyHandledRoute extends MaterialPageRoute<void> {
  _InternallyHandledRoute()
    : super(builder: (_) => const Scaffold(body: Text('Held route')));
  var attempts = 0;

  void hold() =>
      addLocalHistoryEntry(LocalHistoryEntry(onRemove: () => attempts++));
}

void main() {
  for (final sourceStack in [true, false]) {
    testWidgets(
      'iOS Done closes ${sourceStack ? 'retained file chooser' : 'Queue result'} to selected Library without new work',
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
          final source = fixture.session.source;
          final id = fixture.session.currentJob!.id;
          await tester.pumpWidget(
            ConverterApp(loadSession: () async => fixture.session),
          );
          await tester.pumpAndSettle();
          if (!sourceStack) {
            await tester.tap(
              find.descendant(
                of: find.byType(CupertinoTabBar),
                matching: find.text('Queue'),
              ),
            );
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<CupertinoTabBar>(find.byType(CupertinoTabBar))
                  .currentIndex,
              1,
            );
          }
          var context = tester.element(find.byType(ConverterShell));
          if (sourceStack) {
            Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    SourcePage(loadSession: () async => fixture.session),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byType(SourcePage), findsOneWidget);
            context = tester.element(find.byType(SourcePage));
          }
          await _result(tester, fixture, context);
          await tester.tap(find.widgetWithText(TextButton, 'Done'));
          await tester.pumpAndSettle();
          expect(find.byType(SourcePage), findsNothing);
          expect(find.byType(ResultPage), findsNothing);
          expect(find.byType(LibraryPage), findsOneWidget);
          expect(
            tester
                .widget<CupertinoTabBar>(find.byType(CupertinoTabBar))
                .currentIndex,
            0,
          );
          expect(
            Navigator.of(tester.element(find.byType(ConverterShell))).canPop(),
            isFalse,
          );
          expect(fixture.session.source, same(source));
          expect(fixture.engine.videoCount, 1);
          expect(fixture.input.acquireCount, 1);
          expect(fixture.platform.chooseCount, 0);
          expect(
            await tester.runAsync(() => fixture.session.jobs.store.load(id)),
            isNotNull,
          );
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await drainWidgetThumbnails(tester, fixture.session);
          await tester.runAsync(() => fixture.dispose(disposeSession: false));
        }
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );
  }

  testWidgets(
    'iOS stale enabled Done callback rechecks a newly acquired owner before any pop',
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
        await tester.pumpWidget(
          ConverterApp(loadSession: () async => fixture.session),
        );
        await tester.pumpAndSettle();
        await _result(
          tester,
          fixture,
          tester.element(find.byType(ConverterShell)),
        );
        final done = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Done'))
            .onPressed!;
        final release = Completer<void>();
        final owner = fixture.session.withAppTools(() => release.future);
        expect(fixture.session.isBusy, isTrue);
        done(); // Deliberately no rebuild between acquisition and captured callback.
        await tester.pump();
        expect(find.byType(ResultPage), findsOneWidget);
        release.complete();
        await owner;
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, 'Done'));
        await tester.pumpAndSettle();
        expect(find.byType(ResultPage), findsNothing);
        expect(fixture.engine.videoCount, 1);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drainWidgetThumbnails(tester, fixture.session);
        await tester.runAsync(() => fixture.dispose(disposeSession: false));
      }
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets('iOS Done stops after one internally handled intermediate pop', (
    tester,
  ) async {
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
      await tester.pumpWidget(
        ConverterApp(loadSession: () async => fixture.session),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ConverterShell));
      final held = _InternallyHandledRoute();
      Navigator.of(context).push<void>(held);
      await tester.pumpAndSettle();
      held.hold();
      await tester.pump();
      await _result(tester, fixture, tester.element(find.text('Held route')));
      await tester.tap(find.widgetWithText(TextButton, 'Done'));
      await tester.pumpAndSettle();
      expect(held.attempts, 1);
      expect(find.text('Held route'), findsOneWidget);
      expect(fixture.engine.videoCount, 1);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await drainWidgetThumbnails(tester, fixture.session);
      await tester.runAsync(() => fixture.dispose(disposeSession: false));
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}
