// Uses the same platform-interface fake as the preview playback tests.
// ignore_for_file: depend_on_referenced_packages
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/shared/review_page_route.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';
import 'media_preview_fallback_test.dart' show TestFilmstrip;
import 'media_preview_playback_test.dart' show ReadyPreviewPlayer;

void main() {
  for (final (platform, audio, compression) in [
    (TargetPlatform.android, false, true),
    (TargetPlatform.iOS, true, false),
    (TargetPlatform.iOS, false, true),
    (TargetPlatform.iOS, false, false),
  ]) {
    final duo = platform == TargetPlatform.iOS && !audio;
    final mode = audio ? 'audio' : (compression ? 'compression' : 'MP4');
    testWidgets(
      '$platform $mode Setup keeps the preview and edits on window resize',
      (tester) async {
        final wideSize = duo ? const Size(951, 669) : const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = wideSize;
        if (duo) {
          tester.view.padding = const FakeViewPadding(right: 84, bottom: 20);
        }
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final original = VideoPlayerPlatform.instance;
        final player = ReadyPreviewPlayer();
        VideoPlayerPlatform.instance = player;
        addTearDown(() => VideoPlayerPlatform.instance = original);
        final filmstrip = TestFilmstrip();
        final fixture = (await tester.runAsync(() async {
          final fixture = await SessionFixture.create(
            previewFilmstrip: filmstrip,
          );
          await fixture.session.acquire(InputKind.files);
          return fixture;
        }))!;
        const channel = MethodChannel('plugins.flutter.io/path_provider');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => fixture.root.path,
        );
        try {
          final setup = audio
              ? AudioConfigurePage(
                  session: fixture.session,
                  onStart: (_) async => fail('No Start gesture'),
                )
              : ConfigurePage(
                  session: fixture.session,
                  compression: compression,
                  onStart: (_) async => fail('No Start gesture'),
                );
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: duo
                  ? Builder(
                      builder: (context) => Scaffold(
                        body: TextButton(
                          onPressed: () => Navigator.of(context).push(
                            reviewPageRoute<void>(
                              context: context,
                              builder: (_) => setup,
                            ),
                          ),
                          child: const Text('Open setup'),
                        ),
                      ),
                    )
                  : setup,
            ),
          );
          if (duo) await tester.tap(find.text('Open setup'));
          final preview = find.byType(MediaPreview);
          final playerView = find.byType(VideoPlayer);
          // Extract audio keeps a compact player without the video frame.
          final playable = audio
              ? find.byWidgetPredicate(
                  (widget) =>
                      widget is IconButton &&
                      widget.tooltip == 'Play selected range' &&
                      widget.onPressed != null,
                )
              : playerView;
          for (var i = 0; i < 100 && playable.evaluate().isEmpty; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await settleMediaSetup(tester, fixture.session);
          }
          expect(playable, findsOneWidget);
          expect(playerView, audio ? findsNothing : findsOneWidget);
          await settleMediaSetup(tester, fixture.session);
          final creates = player.creates;
          final controller = audio
              ? null
              : tester.widget<VideoPlayer>(playerView).controller;
          void expectSamePlayer() {
            expect(player.creates, creates);
            if (!audio) {
              expect(
                tester.widget<VideoPlayer>(playerView).controller,
                same(controller),
              );
            }
          }

          final settings = find
              .text(audio ? 'Format' : (compression ? 'Quality' : 'Output'))
              .first;
          final edits = find.byType(MediaEditControls);
          final start = find.descendant(
            of: find.byType(SetupBar),
            matching: find.byType(FilledButton),
          );
          final wideHeight = audio
              ? tester.getSize(preview).height
              : tester.getSize(playerView).height;
          expect(
            tester.getTopLeft(settings).dx,
            greaterThan(tester.getTopRight(preview).dx),
          );
          expect(
            tester.getTopLeft(settings).dy,
            lessThan(tester.getTopLeft(edits).dy),
          );
          if (!audio) {
            // Video Setup puts the decision first, then the Edit tools, in
            // the details pane beside the preview.
            expect(
              tester.getTopLeft(edits).dx,
              greaterThan(tester.getTopRight(preview).dx),
            );
          }
          if (audio) {
            expect(wideHeight, lessThan(180));
          } else {
            expect(wideHeight, greaterThan(180));
          }
          if (duo) {
            expect(tester.getTopRight(start).dx, lessThan(wideSize.width - 84));
            final previewPosition = tester.getTopLeft(preview);
            final settingsPane = find
                .ancestor(
                  of: edits,
                  matching: find.byType(SingleChildScrollView),
                )
                .first;
            final trimTop = tester.getTopLeft(edits).dy;
            await tester.dragFrom(
              tester.getRect(settingsPane).centerRight - const Offset(12, 0),
              const Offset(0, -180),
            );
            await settleMediaSetup(tester, fixture.session);
            expect(tester.getTopLeft(edits).dy, lessThan(trimTop));
            final output = find.text('Output').first;
            await tester.ensureVisible(output);
            await settleMediaSetup(tester, fixture.session);
            expect(output.hitTestable(), findsOneWidget);
            expect(tester.getTopLeft(preview), previewPosition);
            expect(start.hitTestable(), findsOneWidget);
          }

          // Short landscape windows still have room for the pinned action.
          tester.view.physicalSize = const Size(1280, 430);
          await settleMediaSetup(tester, fixture.session);
          if (!audio) {
            expect(tester.getSize(playerView).height, lessThan(wideHeight));
          }
          expect(find.byType(SetupBar).hitTestable(), findsOneWidget);

          tester.view.physicalSize = const Size(800, 1180);
          tester.view.resetPadding();
          await settleMediaSetup(tester, fixture.session);
          expect(
            tester.getTopLeft(settings).dx,
            greaterThan(tester.getTopRight(preview).dx),
          );
          final trim = find.byKey(const ValueKey('trim-start'));
          await tester.ensureVisible(trim);
          await tester.tap(trim);
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), '1.25');
          final field = tester.widget<EditableText>(find.byType(EditableText));
          expect(field.focusNode.hasFocus, isTrue);

          // Resize while the trim dialog is open, with the Duo's safe region
          // now on the other side.
          tester.view.physicalSize = duo
              ? const Size(466, 678)
              : const Size(420, 800);
          if (duo) tester.view.padding = const FakeViewPadding(left: 84);
          await tester.pumpAndSettle();
          expect(field.focusNode.hasFocus, isTrue);
          expect(field.controller.text, '1.25');
          await tester.tap(find.text('Apply'));
          await settleMediaSetup(tester, fixture.session);
          expect(
            tester.widget<MediaEditControls>(edits).value.trimStart,
            const Duration(milliseconds: 1250),
          );
          expect(
            tester.getTopLeft(settings).dy,
            audio
                ? greaterThan(tester.getBottomLeft(edits).dy)
                : lessThan(tester.getTopLeft(edits).dy),
          );
          expect(tester.getTopLeft(edits).dx, tester.getTopLeft(preview).dx);
          expectSamePlayer();
          expect(find.byType(SetupBar).hitTestable(), findsOneWidget);

          tester.view.physicalSize = wideSize;
          await settleMediaSetup(tester, fixture.session);
          expectSamePlayer();
          expect(filmstrip.calls, audio ? 0 : 1);
          expect(
            tester.widget<MediaEditControls>(edits).value.trimStart,
            const Duration(milliseconds: 1250),
          );
          if (duo) {
            expect(
              tester.getTopLeft(edits).dx,
              greaterThan(tester.getTopRight(preview).dx),
            );
            tester.view.physicalSize = const Size(800, 669);
            await settleMediaSetup(tester, fixture.session);
            expect(tester.getTopLeft(edits).dx, tester.getTopLeft(preview).dx);
            expect(tester.getTopLeft(start).dx, greaterThan(84));
            tester.view.physicalSize = wideSize;
            await settleMediaSetup(tester, fixture.session);
          }
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          await settleMediaSetup(tester, fixture.session);
          expect(
            tester.getTopLeft(settings).dy,
            audio
                ? greaterThan(tester.getBottomLeft(edits).dy)
                : lessThan(tester.getTopLeft(edits).dy),
          );
          expectSamePlayer();
          expect(find.byType(SetupBar).hitTestable(), findsOneWidget);
          expect(fixture.session.jobs.records, isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          try {
            await disposeWidgetSession(tester, fixture);
            for (var i = 0; i < 100 && player.failed.isNotEmpty; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 5)),
              );
              await tester.pump();
            }
            expect(player.failed, isEmpty);
          } finally {
            messenger.setMockMethodCallHandler(channel, null);
          }
        }
      },
    );
  }
}
