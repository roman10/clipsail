import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

void main() {
  late SessionFixture fixture;
  setUp(() async {
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
  });
  tearDown(() => fixture.dispose());

  Future<void> reveal(WidgetTester tester, Finder target) async {
    await tester.scrollUntilVisible(
      target,
      140,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(target);
    // Progress can remain indeterminate during a real operation.
    await tester.pump(const Duration(milliseconds: 400));
    if (find.byType(ConfigurePage).evaluate().isNotEmpty) {
      await settleMediaSetup(tester, fixture.session);
    }
    expect(target.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  void activate(WidgetTester tester, Finder target) {
    final node = tester.getSemantics(target);
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    node.owner!.performAction(node.id, SemanticsAction.tap);
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final landscape in [false, true]) {
      final label = '$platform ${landscape ? 'landscape' : 'portrait'} at 200%';
      void surface(WidgetTester tester) {
        tester.view.physicalSize = landscape
            ? const Size(640, 360)
            : const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }

      Widget app(Widget page) => MaterialApp(
        theme: AppTheme.forBrightness(Brightness.dark)
            .copyWith(platform: platform),
        home: page,
      );

      testWidgets(
        '$label quality choices retain accessible selection and Start',
        (tester) async {
          surface(tester);
          final handle = tester.ensureSemantics();
          try {
            ConversionPlan? started;
            await pumpMediaSetup(
              tester,
              fixture.session,
              app(
                ConfigurePage(
                  session: fixture.session,
                  compression: true,
                  onStart: (plan) async => started = plan,
                ),
              ),
            );
            await tester.pumpAndSettle();
            await reveal(tester, find.text('Balanced'));
            expect(
              tester
                  .getSemantics(find.text('Balanced'))
                  .getSemanticsData()
                  .flagsCollection
                  .isSelected,
              Tristate.isTrue,
            );
            await reveal(tester, find.text('Smaller'));
            activate(tester, find.text('Smaller'));
            await tester.pumpAndSettle();
            expect(
              tester
                  .getSemantics(find.text('Smaller'))
                  .getSemanticsData()
                  .flagsCollection
                  .isSelected,
              Tristate.isTrue,
            );
            expect(find.text('Target size'), findsNothing);
            expect(find.byKey(const Key('target-size-mb')), findsNothing);
            final start = find.widgetWithText(FilledButton, 'Make smaller');
            await reveal(tester, start);
            activate(tester, start);
            await tester.pumpAndSettle();
            expect(started!.video.settings.targetBytes, isNull);
            expect(started!.video.settings.retainOversized, isFalse);
            expect(fixture.engine.videoCount, 0);
          } finally {
            await tester.pumpWidget(const SizedBox());
            handle.dispose();
          }
        },
      );

      testWidgets(
        '$label progress and cancellation confirmation stay accessible',
        (tester) async {
          surface(tester);
          final handle = tester.ensureSemantics();
          late Completer<void> entered, release;
          Future<void>? running;
          try {
            fixture.engine.onVideo = (input, output, settings) async {
              entered.complete();
              await release.future;
              return fixture.engine.publishVideo(input, output, settings);
            };
            await tester.runAsync(() async {
              entered = Completer<void>();
              release = Completer<void>();
              final plan = ConversionPlan.mp4(
                source: fixture.session.source!,
                capabilities: await fixture.engine.initialize(),
                encoder: VideoEncoder.mediaCodec,
              );
              running = fixture.session.convertVideo(plan);
              await entered.future;
            });
            await tester.pumpWidget(
              app(ProcessingPage(session: fixture.session)),
            );
            await tester.pump();
            final heading = tester
                .getSemantics(find.text('Processing media'))
                .getSemanticsData();
            expect(heading.flagsCollection.isHeader, isTrue);
            expect(heading.flagsCollection.isLiveRegion, isTrue);
            final progress = find.byType(LinearProgressIndicator);
            await reveal(tester, progress);
            expect(
              tester.getSemantics(progress).getSemanticsData().value,
              '50',
            );
            await reveal(tester, find.byTooltip('Cancel conversion'));
            activate(tester, find.byTooltip('Cancel conversion'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            expect(tester.takeException(), isNull);
            expect(
              find.text(
                'Your original and earlier results will be kept. Processing may take a moment to stop safely.',
              ),
              findsOneWidget,
            );
            final explanation = tester.renderObject<RenderParagraph>(
              find.text(
                'Your original and earlier results will be kept. Processing may take a moment to stop safely.',
              ),
            );
            expect(
              explanation.size.height,
              greaterThanOrEqualTo(
                explanation.getMaxIntrinsicHeight(explanation.size.width),
              ),
              reason: 'The complete cancellation explanation must be readable',
            );
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(
                platform == TargetPlatform.android
                    ? androidTapTargetGuideline
                    : iOSTapTargetGuideline,
              ),
            );
            final keep = find.text('Keep processing');
            await tester.ensureVisible(keep);
            await tester.pump();
            expect(keep.hitTestable(), findsOneWidget);
            activate(tester, keep);
            await tester.pump(const Duration(milliseconds: 400));
            expect(fixture.engine.cancelCount, 0);
            expect(fixture.session.isConverting, isTrue);
          } finally {
            if (running != null) {
              release.complete();
              await tester.runAsync(() => running!);
            }
            await tester.pumpWidget(const SizedBox());
            handle.dispose();
          }
        },
      );
    }
  }
}
