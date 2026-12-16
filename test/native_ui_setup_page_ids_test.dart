// Uses the platform-interface fake from the pinned player dependency.
// ignore_for_file: depend_on_referenced_packages
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/commerce/entitlement_verifier.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/trim_timeline.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_store.dart';
import 'package:video_converter/profiles/presets_page.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import 'app/media_preview_fallback_test.dart' show TestFilmstrip;
import 'app/media_preview_playback_test.dart' show ReadyPreviewPlayer;
import 'app/presets_page_test.dart' show settleIo;
import 'commerce_controller_test.dart' show FakeStore, FakeVerifier;
import 'support/media_setup_fixture.dart';
import 'support/session_fixture.dart';

/// Every published node, as assistive technology and native observers see it:
/// merged descendants count once, through their merging ancestor.
List<SemanticsData> published(WidgetTester tester) {
  final nodes = <SemanticsData>[];
  bool visit(SemanticsNode node) {
    nodes.add(node.getSemanticsData());
    if (!node.mergeAllDescendantsIntoThisNode) node.visitChildren(visit);
    return true;
  }

  visit(
    tester.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return nodes;
}

SemanticsData only(WidgetTester tester, String id) {
  final matches = published(tester)
      .where((node) => node.identifier == id)
      .toList();
  expect(matches, hasLength(1), reason: id);
  return matches.single;
}

void expectButton(SemanticsData node, String label) {
  expect(node.label, contains(label));
  expect(node.flagsCollection.isButton, isTrue, reason: label);
  expect(node.hasAction(SemanticsAction.tap), isTrue, reason: label);
}

void expectSlider(SemanticsData node, String label) {
  expect(node.label, label);
  expect(node.flagsCollection.isSlider, isTrue, reason: label);
  expect(
    node.hasAction(SemanticsAction.increase) ||
        node.hasAction(SemanticsAction.decrease),
    isTrue,
    reason: label,
  );
}

void tall(WidgetTester tester) {
  tester.view.physicalSize = const Size(420, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  for (final locked in [false, true]) {
    group(locked ? 'locked Pro' : 'unlocked', () {
      late SessionFixture f;
      late VideoPlayerPlatform previous;
      FakeStore? store;
      setUp(() async {
        previous = VideoPlayerPlatform.instance;
        VideoPlayerPlatform.instance = ReadyPreviewPlayer();
        CommerceController? commerce;
        if (locked) {
          store = FakeStore();
          commerce = CommerceController(
            store: store!,
            verifier: FakeVerifier()..current = EntitlementStatus.none,
          );
        }
        f = await SessionFixture.create(
          commerce: commerce,
          features: locked
              ? null
              : const FeaturePolicy(internalProEnabled: true),
          previewFilmstrip: TestFilmstrip(),
        );
        messenger.setMockMethodCallHandler(paths, (_) async => f.root.path);
        await f.session.acquire(InputKind.files);
      });
      tearDown(() async {
        messenger.setMockMethodCallHandler(paths, null);
        VideoPlayerPlatform.instance = previous;
        await f.dispose();
        await store?.events.close();
        store = null;
      });

      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        for (final page in [
          'Make smaller',
          'Convert to MP4',
          'Extract audio',
        ]) {
          testWidgets('${platform.name} $page publishes each id once', (
            tester,
          ) async {
            final semantics = tester.ensureSemantics();
            tall(tester);
            final audio = page == 'Extract audio';
            await pumpMediaSetup(
              tester,
              f.session,
              MaterialApp(
                theme: ThemeData(platform: platform),
                home: audio
                    ? AudioConfigurePage(
                        session: f.session,
                        onStart: (_) async {},
                      )
                    : ConfigurePage(
                        session: f.session,
                        compression: page == 'Make smaller',
                        onStart: (_) async {},
                      ),
              ),
            );
            final attempt = f.session.source!.input.attempt;
            String input(String action) => NativeUiIds.input(attempt, action);
            String edit(String name) => NativeUiIds.inputEdit(attempt, name);

            final route = only(
              tester,
              audio
                  ? NativeUiIds.audioConfigureRoute
                  : NativeUiIds.configureRoute,
            );
            expect(route.label, page);
            final start = only(tester, input('start'));
            expectButton(start, page);
            expect(start.label, page);
            final presets = only(tester, input('presets'));
            expectButton(presets, 'Presets');
            expect(presets.label.contains('Pro'), locked);

            if (audio) {
              for (final target in AudioTarget.values) {
                final row = only(
                  tester,
                  NativeUiIds.inputFormat(attempt, target.name),
                );
                expectButton(row, target.name.toUpperCase());
                expect(
                  row.flagsCollection.isSelected,
                  target == AudioTarget.mp3
                      ? Tristate.isTrue
                      : Tristate.isFalse,
                );
              }
            }

            // The strip only groups: its sliders keep their own nodes.
            final strip = only(tester, edit('trim-strip'));
            expect(strip.label, isEmpty);
            expect(strip.actions, 0);
            expectSlider(only(tester, edit('trim-start-handle')), 'Trim start');
            expectSlider(only(tester, edit('trim-end-handle')), 'Trim end');
            expectSlider(only(tester, edit('playhead')), 'Playback position');
            for (final time in ['trim-start', 'trim-end']) {
              expect(
                only(tester, edit(time)).hasAction(SemanticsAction.tap),
                isTrue,
              );
            }
            expect(
              find.bySemanticsIdentifier(input('start-reason')),
              findsNothing,
            );
            await tester.pumpWidget(const SizedBox());
            semantics.dispose();
          });
        }
      }
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name} preset manager publishes each id once', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final root = (await tester.runAsync(() async {
        final parent = await Directory('.build/test-presets')
            .create(recursive: true);
        return parent.createTemp('ids-');
      }))!;
      addTearDown(() => root.delete(recursive: true));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: PresetsPage(
            store: PresetStore(
              root,
              policy: const FeaturePolicy(internalProEnabled: true),
            ),
            reviewedRequest: const JobRequest.audio(AudioTarget.mp3),
          ),
        ),
      );
      await settleIo(tester);
      expect(only(tester, NativeUiIds.presetsRoute).label, 'Presets');
      final save = only(tester, NativeUiIds.presetsSaveCurrent);
      expectButton(save, 'Save as preset');
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    });
  }

  testWidgets('a timeline without an attempt publishes no ids', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TrimTimeline(
            duration: const Duration(seconds: 20),
            value: const MediaEdits(),
            onChanged: (_) {},
            position: const Duration(seconds: 5),
            onSeek: (_) {},
          ),
        ),
      ),
    );
    expect(published(tester).where((n) => n.identifier.isNotEmpty), isEmpty);
    semantics.dispose();
  });
}
