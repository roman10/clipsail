import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/compression_choices.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/media_labels.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

void main() {
  testWidgets(
    'iOS quality rows use each real plan estimate and disable while owned',
    (tester) async {
      final fixture = (await tester.runAsync(SessionFixture.create))!;
      addTearDown(fixture.dispose);
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      final source = fixture.session.source!;
      final capabilities = await fixture.engine.initialize();
      final estimates = {
        for (final preset in CompressionPreset.values)
          preset: ConversionPlan.compress(
            source: source,
            capabilities: capabilities,
            encoder: VideoEncoder.videoToolbox,
            preset: preset,
          ).estimatedBytes,
      };
      CompressionPreset? selected;
      Widget app({bool enabled = true, double scale = 1}) => MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            // Setup pages scroll; at 200% the rows (with the Recommended
            // badge wrapping under its title) exceed one 600px screen.
            child: SingleChildScrollView(
              child: SizedBox(
                width: 382,
                child: CompressionChoices(
                  value: CompressionPreset.balanced,
                  estimates: estimates,
                  onChanged: enabled ? (value) => selected = value : null,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(app());
      final control = find.byType(CupertinoListTile);
      expect(control, findsNWidgets(3));
      for (final preset in CompressionPreset.values) {
        final segment = find.byKey(ValueKey(preset));
        expect(
          find.descendant(
            of: segment,
            matching: find.text('From ${mediaSize(estimates[preset]!)}'),
          ),
          findsOneWidget,
        );
        expect(tester.getSize(segment).height, greaterThanOrEqualTo(48));
      }
      await tester.tap(find.text('Smaller'));
      await tester.pumpAndSettle();
      expect(selected, CompressionPreset.smaller);
      await tester.pumpWidget(app(enabled: false));
      await tester.tap(
        find.byKey(const ValueKey(CompressionPreset.higherQuality)),
      );
      await tester.pumpAndSettle();
      expect(selected, CompressionPreset.smaller);
      for (final tile in tester.widgetList<CupertinoListTile>(control)) {
        expect(tile.onTap, isNull);
      }
      // The same real choices remain reachable without tiny segments at 200%.
      await tester.pumpWidget(app(scale: 2));
      expect(control, findsNWidgets(3));
      expect(find.byType(CupertinoListTile), findsNWidgets(3));
      expect(fixture.engine.videoCount, 0);
      expect(fixture.session.jobs.records, isEmpty);
    },
  );

  testWidgets(
    'iOS Sound toggles immutable edits and retained callback rejects owner and stale source',
    (tester) async {
      tester.view.physicalSize = const Size(800, 8000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = (await tester.runAsync(SessionFixture.create))!;
      addTearDown(fixture.dispose);
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      ConversionPlan? started;
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: ConfigurePage(
            session: fixture.session,
            onStart: (plan) async {
              started = plan;
            },
          ),
        ),
      );
      final sound = find.byType(CupertinoSwitch);
      expect(find.widgetWithText(FilterChip, 'No sound'), findsNothing);
      expect(tester.widget<CupertinoSwitch>(sound).value, isTrue);
      final edits = tester.widget<MediaEditControls>(
        find.byType(MediaEditControls),
      );
      edits.onChanged!(
        const MediaEdits(
          trimStart: Duration(seconds: 1),
          trimEnd: Duration(seconds: 5),
          quarterTurns: 1,
          flipHorizontal: true,
        ),
      );
      await settleMediaSetup(tester, fixture.session);
      final change = tester.widget<CupertinoSwitch>(sound).onChanged!;
      await tester.tap(sound);
      await settleMediaSetup(tester, fixture.session);
      final muted = tester
          .widget<MediaEditControls>(find.byType(MediaEditControls))
          .value;
      expect(
        muted,
        const MediaEdits(
          trimStart: Duration(seconds: 1),
          trimEnd: Duration(seconds: 5),
          quarterTurns: 1,
          flipHorizontal: true,
          mute: true,
        ),
      );
      final release = Completer<void>();
      final owner = fixture.session.withAppTools(() => release.future);
      change(true); // Live owner acquired without a rebuild.
      await tester.pump();
      expect(tester.widget<CupertinoSwitch>(sound).onChanged, isNull);
      expect(
        tester.widget<MediaEditControls>(find.byType(MediaEditControls)).value,
        muted,
      );
      release.complete();
      await owner;
      await settleMediaSetup(tester, fixture.session);
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      change(
        false,
      ); // Retained previous-source callback cannot change the new file.
      await settleMediaSetup(tester, fixture.session);
      expect(tester.widget<CupertinoSwitch>(sound).value, isTrue);
      expect(
        tester
            .widget<MediaEditControls>(find.byType(MediaEditControls))
            .value
            .isIdentity,
        isTrue,
      );
      expect(started, isNull);
      expect(fixture.engine.videoCount, 0);
      expect(fixture.session.jobs.records, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('no-audio iOS output shows a disabled off Sound switch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = (await tester.runAsync(SessionFixture.create))!;
    addTearDown(fixture.dispose);
    fixture.engine.onProbe = (_) async => MediaInfo(
      format: sampleVideo.format,
      duration: sampleVideo.duration,
      streams: [sampleVideo.video!],
    );
    await tester.runAsync(() => fixture.session.acquire(InputKind.files));
    await pumpMediaSetup(
      tester,
      fixture.session,
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: ConfigurePage(
          session: fixture.session,
          onStart: (_) async => fail('No Start gesture'),
        ),
      ),
    );
    final sound = tester.widget<CupertinoSwitch>(find.byType(CupertinoSwitch));
    expect(sound.value, isFalse);
    expect(sound.onChanged, isNull);
    expect(
      find.descendant(
        of: find.byType(SetupSoundRow),
        matching: find.text('No audio track'),
      ),
      findsOneWidget,
    );
    expect(fixture.session.jobs.records, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
