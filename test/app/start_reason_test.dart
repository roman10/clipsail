// Uses the platform-interface fake from the pinned player dependency.
// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';
import 'media_preview_fallback_test.dart' show TestFilmstrip, UnsupportedPlayer;

enum _Page { smaller, mp4, audio }

void main() {
  late SessionFixture f;
  late TestFilmstrip frames;
  late VideoPlayerPlatform previous;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() async {
    previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = UnsupportedPlayer();
    frames = TestFilmstrip();
    f = await SessionFixture.create(previewFilmstrip: frames);
    await f.session.acquire(InputKind.files);
    messenger.setMockMethodCallHandler(paths, (_) async => f.root.path);
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    VideoPlayerPlatform.instance = previous;
    await f.dispose();
  });

  final line = find.byKey(
    const ValueKey('setup-start-reason'),
    skipOffstage: false,
  );
  bool startEnabled(WidgetTester tester) =>
      tester.widget<SetupBar>(find.byType(SetupBar)).onPressed != null;

  Widget app(_Page page, {Future<void> Function()? onStart}) {
    Future<void> start(Object _) async => onStart?.call();
    return MaterialApp(
      home: page == _Page.audio
          ? AudioConfigurePage(session: f.session, onStart: start)
          : ConfigurePage(
              session: f.session,
              compression: page == _Page.smaller,
              onStart: start,
            ),
    );
  }

  /// Drives real file work until [done], then renders the resulting state.
  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      // No fake time: the reason's own delay is measured separately.
      await tester.pump();
    }
    expect(done(), isTrue);
    await tester.pump();
  }

  Future<void> expectReason(WidgetTester tester, String reason) async {
    expect(startEnabled(tester), isFalse);
    expect(line, findsNothing);
    await tester.pump(SetupBar.disabledReasonDelay);
    expect(line, findsOneWidget);
    final id = NativeUiIds.input(
      f.session.source!.input.attempt,
      'start-reason',
    );
    expect(
      tester
          .getSemantics(find.bySemanticsIdentifier(id))
          .getSemanticsData()
          .label,
      reason,
    );
  }

  for (final page in _Page.values) {
    testWidgets('${page.name}: a running conversion is named', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpMediaSetup(tester, f.session, app(page));
      expect(startEnabled(tester), isTrue);
      expect(line, findsNothing);
      final entered = Completer<void>(), gate = Completer<void>();
      f.engine.onVideo = (input, output, settings) async {
        entered.complete();
        await gate.future;
        return f.engine.publishVideo(input, output, settings);
      };
      await tester.runAsync(() async {
        final plan = ConversionPlan.mp4(
          source: f.session.source!,
          capabilities: await f.engine.initialize(),
          encoder: Platform.isAndroid
              ? VideoEncoder.mediaCodec
              : VideoEncoder.videoToolbox,
        );
        unawaited(f.session.convertVideo(plan));
      });
      await until(tester, () => entered.isCompleted);
      await expectReason(
        tester,
        'You can start when the current conversion finishes.',
      );
      gate.complete();
      await until(tester, () => !f.session.isBusy);
      expect(line, findsNothing);
      expect(startEnabled(tester), isTrue);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    });

    testWidgets('${page.name}: a file import is named', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpMediaSetup(tester, f.session, app(page));
      final gate = Completer<bool>();
      f.input.onAcquire = (_, _, _) => gate.future;
      await tester.runAsync(() async {
        unawaited(f.session.acquire(InputKind.files));
      });
      await until(tester, () => f.session.isAcquiring);
      await expectReason(
        tester,
        'You can start when the file import finishes.',
      );
      gate.complete(false);
      await until(tester, () => !f.session.isBusy);
      expect(line, findsNothing);
      expect(startEnabled(tester), isTrue);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    });

    testWidgets('${page.name}: any other owner is a task', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpMediaSetup(tester, f.session, app(page));
      final gate = Completer<void>();
      unawaited(f.session.withAppTools(() => gate.future));
      await tester.pump();
      await expectReason(
        tester,
        'You can start when the current task finishes.',
      );
      gate.complete();
      await until(tester, () => !f.session.isBusy);
      expect(line, findsNothing);
      expect(startEnabled(tester), isTrue);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    });

    testWidgets('${page.name}: Starting… needs no second line', (tester) async {
      final gate = Completer<void>();
      await pumpMediaSetup(
        tester,
        f.session,
        app(page, onStart: () => f.session.withAppTools(() => gate.future)),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(SetupBar),
          matching: find.byType(FilledButton),
        ),
      );
      await tester.pump();
      expect(f.session.isBusy, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Starting…'), findsOneWidget);
      expect(line, findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('${page.name}: a page opened from Setup is not a reason', (
      tester,
    ) async {
      await pumpMediaSetup(tester, f.session, app(page));
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        f.session.withAppTools(
          () => navigator.push<void>(
            DialogRoute(
              context: navigator.context,
              builder: (_) => const Dialog(child: Text('Covering')),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Covering'), findsOneWidget);
      expect(f.session.isBusy, isTrue);
      expect(line, findsNothing);
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(line, findsNothing);
      expect(startEnabled(tester), isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final page in [_Page.smaller, _Page.mp4]) {
    testWidgets('${page.name}: slow preview thumbnails are named', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      frames.gate = Completer<void>();
      await tester.pumpWidget(app(page));
      await until(tester, () => frames.active == 1);
      expect(f.session.isPreparingPreview, isTrue);
      await expectReason(
        tester,
        'You can start when the preview thumbnails are ready.',
      );
      frames.gate!.complete();
      await until(tester, () => !f.session.isBusy);
      expect(f.session.isPreparingPreview, isFalse);
      expect(line, findsNothing);
      expect(startEnabled(tester), isTrue);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    });
  }
}
