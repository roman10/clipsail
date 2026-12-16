import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/app_theme.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

import '../support/session_fixture.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (la > lb ? la + 0.05 : lb + 0.05) / (la > lb ? lb + 0.05 : la + 0.05);
}

void main() {
  testWidgets('opens directly to tasks and navigates between tabs', (
    tester,
  ) async {
    await tester.pumpWidget(
      ConverterApp(
        loadSession: () async =>
            throw StateError('Test file access unavailable'),
      ),
    );
    await tester.pumpAndSettle();
    // A failed load is an error, never first-run onboarding.
    expect(find.text('Couldn’t open your Library'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Make smaller'), findsNothing);
    expect(find.text('Add your first video'), findsNothing);
    expect(find.text('Recent'), findsNothing);
    expect(find.text('Home'), findsNothing);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Help topics'), findsOneWidget);
    await tester.tap(find.text('Queue'));
    await tester.pumpAndSettle();
    expect(
      find.text('Saved jobs could not be loaded. Your files were retained.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Convert something new'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files'));
    await tester.pumpAndSettle();
    expect(find.byType(SourcePage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t open your Library'), findsOneWidget);
  });

  testWidgets('dark appearance retains labeled, accessible task targets', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      ConverterApp(loadSession: () async => throw StateError('unused')),
    );
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(Scaffold).first)).brightness,
      Brightness.dark,
    );
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    semantics.dispose();
  });

  testWidgets('small phone with large text keeps task and navigation usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      ConverterApp(
        loadSession: () async =>
            throw StateError('Test file access unavailable'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Add your first video'), findsNothing);
    await tester.scrollUntilVisible(find.text('Convert something new'), 180);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Convert something new'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photos & videos'));
    await tester.pumpAndSettle();
    expect(find.byType(SourcePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'iOS uses a Cupertino tab bar that meets iOS target and contrast rules',
    (tester) async {
      final semantics = tester.ensureSemantics();
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      try {
        for (final brightness in Brightness.values) {
          tester.platformDispatcher.platformBrightnessTestValue = brightness;
          await tester.pumpWidget(
            ConverterApp(loadSession: () async => throw StateError('unused')),
          );
          await tester.pumpAndSettle();
          expect(find.byType(CupertinoTabBar), findsOneWidget);
          expect(find.byType(NavigationBar), findsNothing);
          for (final label in ['Library', 'Queue', 'Settings']) {
            expect(
              find.descendant(
                of: find.byType(CupertinoTabBar),
                matching: find.text(label),
              ),
              findsOneWidget,
            );
          }
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await tester.tap(
            find.descendant(
              of: find.byType(CupertinoTabBar),
              matching: find.text('Settings'),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Help topics'), findsOneWidget);
          // A fresh shell per appearance, so each audit starts on Library.
          await tester.pumpWidget(const SizedBox());
        }
      } finally {
        semantics.dispose();
      }
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  test('Pro accent stays readable and outside the Material scheme', () {
    for (final brightness in Brightness.values) {
      final theme = AppTheme.forBrightness(brightness);
      final pro = theme.extension<ClipSailColors>()!;
      expect(
        _contrast(pro.proContainer, pro.onProContainer),
        greaterThanOrEqualTo(4.5),
      );
      expect(pro.proContainer, isNot(theme.colorScheme.primary));
      expect(pro.proContainer, isNot(theme.colorScheme.error));
    }
    final lerped = ClipSailColors.light.lerp(ClipSailColors.dark, 1);
    expect(lerped.proContainer, ClipSailColors.dark.proContainer);
    expect(lerped.onProContainer, ClipSailColors.dark.onProContainer);
  });

  group('shell entry points', () {
    late SessionFixture fixture;
    var ownedByApp = false;
    setUp(() async {
      ownedByApp = false;
      fixture = await SessionFixture.create();
    });
    tearDown(() => fixture.dispose(disposeSession: !ownedByApp));

    Future<void> drain(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
    }

    testWidgets(
      'first-run Photos & videos and Browse files open their picker',
      (tester) async {
        final kinds = <InputKind>[];
        fixture.input.onAcquire = (attempt, kind, progress) async {
          kinds.add(kind);
          return false;
        };
        ownedByApp = true;
        await tester.pumpWidget(
          ConverterApp(loadSession: () async => fixture.session),
        );
        await tester.pumpAndSettle();
        expect(find.byType(NavigationBar), findsOneWidget);
        expect(find.byType(CupertinoTabBar), findsNothing);
        for (final (button, kind) in [
          ('Photos & videos', InputKind.photos),
          ('Browse files', InputKind.files),
        ]) {
          await tester.ensureVisible(find.text(button));
          await tester.tap(find.text(button));
          await drain(tester);
          expect(find.byType(SourcePage), findsOneWidget);
          expect(kinds.last, kind);
          // Canceling the picker leaves both choices on the import page.
          expect(find.text('Photos & videos'), findsOneWidget);
          await tester.pageBack();
          await tester.pumpAndSettle();
        }
        expect(kinds, [InputKind.photos, InputKind.files]);
        expect(fixture.input.acquireCount, 2);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'a running conversion takes over Add media and badges the Queue tab',
      (tester) async {
        await tester.runAsync(() => fixture.session.acquire(InputKind.files));
        final plan = ConversionPlan.mp4(
          source: fixture.session.source!,
          capabilities: await fixture.engine.initialize(),
          encoder: VideoEncoder.mediaCodec,
        );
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
        final badge = tester.widget<Badge>(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.byType(Badge),
          ),
        );
        expect(badge.isLabelVisible, isTrue);
        expect((badge.label! as Text).data, '1');
        await tester.tap(
          find.widgetWithText(FloatingActionButton, 'Add media'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Photos & videos'));
        await tester.pumpAndSettle();
        expect(find.byType(ProcessingPage), findsOneWidget);
        expect(find.byType(SourcePage), findsNothing);
        expect(fixture.input.acquireCount, 1);
        expect(fixture.engine.videoCount, 1);
        release.complete();
        await tester.runAsync(() => running);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Badge>(
                find.descendant(
                  of: find.byType(NavigationBar),
                  matching: find.byType(Badge),
                ),
              )
              .isLabelVisible,
          isFalse,
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
