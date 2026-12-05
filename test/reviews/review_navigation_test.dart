import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/reviews/review_requests.dart';
import 'package:video_converter/shared/review_page_route.dart';

import '../support/session_fixture.dart';
import '../support/widget_thumbnail_drain.dart';

class ObservedThumbnail extends TestThumbnailGenerator {
  bool attempted = false;
  @override
  Future<Uint8List> generate(
    ResultArtifact artifact,
    File output,
    bool Function() current,
  ) {
    attempted = true;
    return super.generate(artifact, output, current);
  }
}

class SlowResultRoute extends ReviewSheetRoute<void> {
  SlowResultRoute(SessionFixture fixture)
    : super(
        builder: (_) => ResultPage(
          session: fixture.session,
          jobId: fixture.session.currentJob!.id,
        ),
      );
  @override
  Duration get reverseTransitionDuration => const Duration(seconds: 2);
}

Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 300; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail('Review navigation did not reach bounded readiness');
}

Future<void> closeFixture(WidgetTester tester, SessionFixture fixture) async {
  await tester.pumpWidget(const SizedBox());
  await drainWidgetThumbnails(tester, fixture.session);
  await tester.runAsync(() => fixture.dispose(disposeSession: false));
}

Future<SlowResultRoute> setup(
  WidgetTester tester,
  SessionFixture fixture,
  ObservedThumbnail thumbnail,
) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.runAsync(() async {
    await fixture.session.acquire(InputKind.files);
    await fixture.session.convertVideo(
      ConversionPlan.mp4(
        source: fixture.session.source!,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      ),
    );
    final first = DateTime.now().toUtc().subtract(const Duration(days: 8));
    final policy = ReviewPolicy()
        .completed('old-a', first)
        .completed('old-b', first)
        .completed('old-c', first);
    await File('${fixture.root.path}/review-policy-v1.json')
        .writeAsString(jsonEncode(policy.toJson()));
  });
  await tester.pumpWidget(
    ConverterApp(loadSession: () async => fixture.session),
  );
  await tester.pumpAndSettle();
  final route = SlowResultRoute(fixture);
  Navigator.of(tester.element(find.byType(ConverterShell))).push<void>(route);
  await waitFor(
    tester,
    () =>
        find.byType(ResultView).evaluate().isNotEmpty &&
        tester
            .widget<ResultView>(find.byType(ResultView))
            .controller
            .hasLoaded &&
        !fixture.session.isBusy,
  );
  await waitFor(tester, () => thumbnail.attempted && !fixture.session.isBusy);
  await tester.pumpAndSettle();
  return route;
}

void main() {
  const channel = MethodChannel('video_converter/reviews');
  for (final destination in ['Settings', 'Queue']) {
    testWidgets(
      'switch to $destination during native prepare suppresses review',
      (tester) async {
        final thumbnail = ObservedThumbnail();
        final fixture = (await tester.runAsync(
          () => SessionFixture.create(thumbnailGenerator: thumbnail),
        ))!;
        final held = Completer<bool>();
        final calls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              return call.method == 'prepare' ? held.future : null;
            });
        try {
          await setup(tester, fixture, thumbnail);
          await tester.tap(find.widgetWithText(TextButton, 'Done'));
          await tester.pumpAndSettle();
          await waitFor(tester, () => calls.contains('prepare'));
          await tester.tap(
            find.descendant(
              of: find.byType(CupertinoTabBar),
              matching: find.text(destination),
            ),
          );
          await tester.pumpAndSettle();
          held.complete(true);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pumpAndSettle();
          expect(calls, ['prepare']);
        } finally {
          if (!held.isCompleted) held.complete(false);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
          await closeFixture(tester, fixture);
        }
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );
  }
  testWidgets(
    'store prepare waits for actual Result reverse transition and overlay removal',
    (tester) async {
      final thumbnail = ObservedThumbnail();
      final fixture = (await tester.runAsync(
        () => SessionFixture.create(thumbnailGenerator: thumbnail),
      ))!;
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return call.method == 'prepare' ? true : null;
          });
      try {
        final route = await setup(tester, fixture, thumbnail);
        await tester.tap(find.widgetWithText(TextButton, 'Done'));
        await waitFor(
          tester,
          () => route.animation!.status == AnimationStatus.reverse,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(route.animation!.status, AnimationStatus.reverse);
        expect(calls, isEmpty);
        await tester.pumpAndSettle();
        await waitFor(tester, () => calls.contains('request'));
        expect(calls, ['prepare', 'request']);
        expect(
          tester
              .widget<CupertinoTabBar>(find.byType(CupertinoTabBar))
              .currentIndex,
          0,
        );
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        await closeFixture(tester, fixture);
      }
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );
}
