import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/compression_choices.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_review_page.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';
import 'preset_configure_flow_test.dart' show settlePresetIo;

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform custom preset has no selected quality until explicit replacement',
      (tester) async {
        final fixture = (await tester.runAsync(() async {
          final fixture = await SessionFixture.create(
            features: const FeaturePolicy(internalProEnabled: true),
          );
          await fixture.session.acquire(InputKind.files);
          return fixture;
        }))!;
        try {
          const edits = MediaEdits(
            trimStart: Duration(seconds: 1),
            trimEnd: Duration(seconds: 4),
            quarterTurns: 1,
            mute: true,
          );
          final preset = (await tester.runAsync(
            () => fixture.session.presetStore.create(
              'Custom portrait',
              const JobRequest.video(
                VideoSettings(videoBitrate: 2800000, edits: edits),
              ),
            ),
          ))!;
          final capabilities = (await tester.runAsync(
            fixture.engine.initialize,
          ))!;
          final encoder = Platform.isAndroid
              ? VideoEncoder.mediaCodec
              : VideoEncoder.videoToolbox;
          final starts = <ConversionPlan>[];
          await pumpMediaSetup(
            tester,
            fixture.session,
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: ConfigurePage(
                session: fixture.session,
                compression: true,
                onStart: (plan) async => starts.add(plan),
              ),
            ),
          );
          // Apply through the actual Make smaller -> Use preset -> Review flow.
          final usePreset = find.text('Use preset');
          await revealMediaSetup(tester, usePreset);
          await settleMediaSetup(tester, fixture.session);
          await tester.tap(usePreset);
          await settlePresetIo(tester);
          await tester.scrollUntilVisible(find.text(preset.name), 180);
          await tester.ensureVisible(find.text(preset.name));
          await tester.pumpAndSettle();
          await tester.tap(find.text(preset.name));
          await settlePresetIo(tester);
          final resolution = tester
              .widget<PresetReviewPage>(find.byType(PresetReviewPage))
              .resolution;
          expect(resolution.canApply, isTrue);
          await tester.scrollUntilVisible(find.text('Use these settings'), 180);
          await tester.ensureVisible(find.text('Use these settings'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Use these settings'));
          await settlePresetIo(tester);
          await settleMediaSetup(tester, fixture.session);
          final notice = find.text(
            'Custom settings are active. Choose a quality to replace them.',
          );
          await revealMediaSetup(tester, notice, delta: -180);
          expect(notice, findsOneWidget);
          final choices = find.byType(CompressionChoices);
          await revealMediaSetup(tester, choices);
          expect(tester.widget<CompressionChoices>(choices).value, isNull);
          expect(starts, isEmpty);
          expect(fixture.session.jobs.records, isEmpty);
          final start = find.widgetWithText(FilledButton, 'Make smaller');
          await settleMediaSetup(tester, fixture.session);
          await tester.tap(start);
          await tester.pumpAndSettle();
          expect(starts, hasLength(1));
          expect(starts.single.request.toJson(), resolution.request!.toJson());
          expect(starts.single.presetSnapshot!.id, preset.id);

          // Balanced was the old default. An explicit quality choice must replace
          // the custom request even after a previous default selection.
          final balanced = find.descendant(
            of: choices,
            matching: find.text('Balanced'),
          );
          await revealMediaSetup(tester, balanced);
          await settleMediaSetup(tester, fixture.session);
          await tester.tap(balanced);
          await tester.pumpAndSettle();
          expect(starts, hasLength(1));
          expect(notice, findsNothing);
          expect(
            tester.widget<CompressionChoices>(choices).value,
            CompressionPreset.balanced,
          );
          await settleMediaSetup(tester, fixture.session);
          await tester.tap(start);
          await tester.pumpAndSettle();
          expect(starts, hasLength(2));
          final expected = ConversionPlan.compress(
            source: fixture.session.source!,
            capabilities: capabilities,
            encoder: encoder,
            edits: edits,
            preset: CompressionPreset.balanced,
          );
          expect(starts.last.request.toJson(), expected.request.toJson());
          expect(starts.last.compressionPreset, CompressionPreset.balanced);
          expect(starts.last.presetSnapshot, isNull);
          expect(starts.last.request.edits, edits);
          expect(fixture.session.jobs.records, isEmpty);
          expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await settleMediaSetup(tester, fixture.session);
          await tester.runAsync(fixture.dispose);
        }
      },
    );
  }
}
