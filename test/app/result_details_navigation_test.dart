import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/media_inspector_page.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_thumbnail.dart';

import '../result_thumbnail_test.dart' show ThumbnailRuntime;
import '../support/session_fixture.dart';
import '../support/widget_thumbnail_drain.dart';

void main() {
  for (final leaveResult in [true, false]) {
    testWidgets(
      leaveResult
          ? 'Back during thumbnail drain does not reopen Result Details'
          : 'Details opens after thumbnail drain while Result remains current',
      (tester) async {
        final runtime = ThumbnailRuntime()..release = Completer<void>();
        final fixture = (await tester.runAsync(
          () => SessionFixture.create(
            thumbnailGenerator: ResultThumbnailGenerator(runtime: runtime),
          ),
        ))!;
        late ResultController controller;
        final navigator = GlobalKey<NavigatorState>();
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
            controller = ResultController(
              fixture.session,
              fixture.session.currentJob!.id,
            );
            await controller.load();
          });
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navigator,
              home: const Scaffold(body: Text('Library destination')),
            ),
          );
          navigator.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => ResultView(controller: controller),
            ),
          );
          for (
            var frame = 0;
            frame < 200 && !runtime.entered.isCompleted;
            frame++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(runtime.entered.isCompleted, isTrue);
          final details = find.widgetWithText(ListTile, 'Media details');
          await tester.scrollUntilVisible(details, 200);
          await tester.pump();
          expect(details.hitTestable(), findsOneWidget);
          await tester.tap(details);
          await tester.pump();
          expect(runtime.cancels, 1);
          // Material Back is allowed while native thumbnail cancellation drains.
          if (leaveResult) {
            navigator.currentState!.pop();
            await tester.pump();
          }
          runtime.release!.complete();
          for (var frame = 0; frame < 200; frame++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 5));
            if (!fixture.session.isBusy) break;
          }
          await drainWidgetThumbnails(tester, fixture.session);
          await tester.pumpAndSettle();
          if (leaveResult) {
            expect(find.byType(MediaInspectorPage), findsNothing);
            expect(find.text('Library destination'), findsOneWidget);
            expect(navigator.currentState!.canPop(), isFalse);
          } else {
            expect(find.byType(MediaInspectorPage), findsOneWidget);
            expect(find.text('Output'), findsOneWidget);
            expect(find.text('Original'), findsOneWidget);
          }
          expect(fixture.engine.videoCount, 1);
          expect(fixture.platform.openCount, 0);
          expect(tester.takeException(), isNull);
        } finally {
          if (!runtime.release!.isCompleted) runtime.release!.complete();
          await tester.pumpWidget(const SizedBox());
          for (var frame = 0; frame < 200; frame++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 5));
            if (!fixture.session.isBusy) break;
          }
          await drainWidgetThumbnails(tester, fixture.session);
          controller.dispose();
          await tester.runAsync(fixture.dispose);
        }
      },
    );
  }
}
