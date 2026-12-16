import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/inputs/input_types.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';

void main() {
  late SessionFixture f;
  setUp(() async {
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
    );
    f.input.displayName = 'Holiday.mov';
    await f.session.acquire(InputKind.files);
  });
  tearDown(() => f.dispose());

  Widget host(Widget Function() setup) => MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () =>
                Navigator.of(context)
                    .push<void>(MaterialPageRoute(builder: (_) => setup())),
            child: const Text('Open setup'),
          ),
        ),
      ),
    ),
  );

  Future<void> open(WidgetTester tester, Widget Function() setup) async {
    tester.view.physicalSize = const Size(420, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpMediaSetup(tester, f.session, host(setup));
    await tester.tap(find.text('Open setup'));
    await tester.pumpAndSettle();
    await settleMediaSetup(tester, f.session);
  }

  Future<void> systemBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Widget video() => ConfigurePage(
    session: f.session,
    compression: true,
    onStart: (_) async => fail('Back must not start conversion'),
  );

  final dialogTitle = find.text('Discard changes?');

  group('Make smaller setup', () {
    testWidgets('system Back with an edit asks before leaving', (tester) async {
      await open(tester, video);
      await tester.tap(find.text('Rotate'));
      await tester.pumpAndSettle();
      await systemBack(tester);
      expect(dialogTitle, findsOneWidget);
      expect(find.textContaining('imported file stays available'), findsOne);
      expect(find.text('Keep editing'), findsOneWidget);
      expect(find.text('Discard'), findsOneWidget);
      expect(find.byType(ConfigurePage), findsOneWidget);
    });

    testWidgets('app-bar Back with an edit asks, and Keep editing stays', (
      tester,
    ) async {
      await open(tester, video);
      await tester.tap(find.text('Flip horizontal'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(dialogTitle, findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(dialogTitle, findsNothing);
      expect(find.byType(ConfigurePage), findsOneWidget);
      // The edit survived: Back asks again.
      await systemBack(tester);
      expect(dialogTitle, findsOneWidget);
    });

    testWidgets('Discard leaves Setup', (tester) async {
      await open(tester, video);
      await tester.tap(find.text('Rotate'));
      await tester.pumpAndSettle();
      await systemBack(tester);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(ConfigurePage), findsNothing);
      expect(find.text('Open setup'), findsOneWidget);
      expect(f.session.source, isNotNull, reason: 'the imported file stays');
    });

    testWidgets('a different quality counts as an edit', (tester) async {
      await open(tester, video);
      await tester.tap(find.text('Higher quality'));
      await tester.pumpAndSettle();
      await systemBack(tester);
      expect(dialogTitle, findsOneWidget);
    });

    testWidgets('Back without edits leaves with no dialog', (tester) async {
      await open(tester, video);
      await systemBack(tester);
      expect(dialogTitle, findsNothing);
      expect(find.byType(ConfigurePage), findsNothing);
    });

    testWidgets('undoing an edit by hand needs no dialog', (tester) async {
      await open(tester, video);
      await tester.tap(find.text('Flip horizontal'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Flip horizontal'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(dialogTitle, findsNothing);
      expect(find.byType(ConfigurePage), findsNothing);
    });
  });

  group('Extract audio setup', () {
    Widget audio() => AudioConfigurePage(
      session: f.session,
      onStart: (_) async => fail('Back must not start conversion'),
    );

    testWidgets('a format change asks; Keep editing stays, Discard leaves', (
      tester,
    ) async {
      await open(tester, audio);
      await tester.tap(find.text('M4A'));
      await tester.pumpAndSettle();
      await systemBack(tester);
      expect(dialogTitle, findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.byType(AudioConfigurePage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(AudioConfigurePage), findsNothing);
    });

    testWidgets('Back without edits leaves with no dialog', (tester) async {
      await open(tester, audio);
      await systemBack(tester);
      expect(dialogTitle, findsNothing);
      expect(find.byType(AudioConfigurePage), findsNothing);
    });
  });
}
