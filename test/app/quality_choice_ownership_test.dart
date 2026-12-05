import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/compression_choices.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/media_preview.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_resolver.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';

Future<SessionFixture> fixtureWithSource() async {
  final fixture = await SessionFixture.create(
    features: const FeaturePolicy(internalProEnabled: true),
  );
  await fixture.session.acquire(InputKind.files);
  return fixture;
}

void main() {
  for (final quality in [null, CompressionPreset.balanced]) {
    testWidgets(
      '${quality == null ? 'custom' : 'adaptive'} preset survives retained quality callbacks while owned',
      (tester) async {
        final fixture = (await tester.runAsync(fixtureWithSource))!;
        Completer<void>? startHold;
        Completer<void>? toolsHold;
        try {
          const savedEdits = MediaEdits(
            trimStart: Duration(seconds: 1),
            trimEnd: Duration(seconds: 4),
          );
          final settings = quality == null
              ? const VideoSettings(
                  advancedControls: true,
                  targetWidth: 640,
                  targetHeight: 360,
                  frameRate: 24,
                  videoBitrate: 2800000,
                  edits: savedEdits,
                )
              : const VideoSettings(edits: savedEdits);
          final preset = (await tester.runAsync(
            () => fixture.session.presetStore.create(
              'Pinned quality',
              JobRequest.video(settings),
              quality: quality,
            ),
          ))!;
          final capabilities = (await tester.runAsync(
            fixture.engine.initialize,
          ))!;
          final encoder = Platform.isAndroid
              ? VideoEncoder.mediaCodec
              : VideoEncoder.videoToolbox;
          final resolution = PresetResolver(fixture.session.features).resolve(
            preset: preset,
            source: fixture.session.source!,
            capabilities: capabilities,
            encoder: encoder,
          );
          expect(resolution.canApply, isTrue);
          final starts = <ConversionPlan>[];
          await pumpMediaSetup(
            tester,
            fixture.session,
            MaterialApp(
              home: ConfigurePage(
                session: fixture.session,
                compression: true,
                reviewedPreset: resolution,
                onStart: (plan) async {
                  starts.add(plan);
                  await startHold?.future;
                },
              ),
            ),
          );
          final choices = find.byType(CompressionChoices);
          await revealMediaSetup(tester, choices);
          await settleMediaSetup(tester, fixture.session);
          final change = tester.widget<CompressionChoices>(choices).onChanged!;
          final start = find.widgetWithText(FilledButton, 'Make smaller');

          // This callback was rendered before Start synchronously took ownership.
          startHold = Completer<void>();
          await tester.tap(start);
          expect(starts, hasLength(1));
          change(CompressionPreset.smaller);
          startHold.complete();
          startHold = null;
          await settleMediaSetup(tester, fixture.session);
          await tester.tap(start);
          await tester.pumpAndSettle();
          expect(starts, hasLength(2));
          expect(starts.last.request.toJson(), resolution.request!.toJson());
          expect(starts.last.presetSnapshot!.id, preset.id);
          expect(starts.last.presetSnapshot!.version, preset.version);

          toolsHold = Completer<void>();
          final tools = fixture.session.withAppTools(() => toolsHold!.future);
          expect(fixture.session.isBusy, isTrue);
          change(CompressionPreset.higherQuality);
          toolsHold.complete();
          await tools;
          toolsHold = null;
          await settleMediaSetup(tester, fixture.session);
          await tester.tap(start);
          await tester.pumpAndSettle();
          expect(starts, hasLength(3));
          expect(starts.last.request.toJson(), resolution.request!.toJson());
          expect(starts.last.presetSnapshot!.id, preset.id);
          expect(starts.last.compressionPreset, quality);

          // Manual edits intentionally clear the preset snapshot, but keep its
          // resolved quality/custom settings and match the actual preview.
          const manual = MediaEdits(
            trimStart: Duration(seconds: 2),
            trimEnd: Duration(seconds: 5),
            quarterTurns: 1,
            mute: true,
          );
          await revealMediaSetup(
            tester,
            find.byType(MediaEditControls),
            delta: -180,
          );
          await settleMediaSetup(tester, fixture.session);
          tester
              .widget<MediaEditControls>(find.byType(MediaEditControls))
              .onChanged!(manual);
          await settleMediaSetup(tester, fixture.session);
          await revealMediaSetup(
            tester,
            find.byType(MediaPreview),
            delta: -180,
          );
          await settleMediaSetup(tester, fixture.session);
          expect(
            tester.widget<MediaPreview>(find.byType(MediaPreview)).edits,
            manual,
          );
          await revealMediaSetup(tester, choices);
          await settleMediaSetup(tester, fixture.session);
          final editedChange = tester
              .widget<CompressionChoices>(choices)
              .onChanged!;
          toolsHold = Completer<void>();
          final editTools = fixture.session.withAppTools(
            () => toolsHold!.future,
          );
          editedChange(CompressionPreset.smaller);
          toolsHold.complete();
          await editTools;
          toolsHold = null;
          await settleMediaSetup(tester, fixture.session);
          await tester.tap(start);
          await tester.pumpAndSettle();
          expect(starts, hasLength(4));
          final plan = starts.last;
          expect(plan.request.edits, manual);
          expect(plan.presetSnapshot, isNull);
          expect(plan.compressionPreset, quality);
          expect(
            plan.request.videoSettings!.toJson()..remove('edits'),
            resolution.request!.videoSettings!.toJson()..remove('edits'),
          );
          if (quality != null) {
            final fresh = ConversionPlan.compress(
              source: fixture.session.source!,
              capabilities: capabilities,
              encoder: encoder,
              preset: quality,
              edits: manual,
            );
            expect(plan.request.toJson(), fresh.request.toJson());
            expect(plan.video.width, fresh.video.width);
            expect(plan.video.height, fresh.video.height);
            expect(plan.video.duration, fresh.video.duration);
          }
          expect(fixture.session.jobs.records, isEmpty);
          expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        } finally {
          if (startHold != null && !startHold.isCompleted) startHold.complete();
          if (toolsHold != null && !toolsHold.isCompleted) toolsHold.complete();
          await tester.pumpWidget(const SizedBox());
          await settleMediaSetup(tester, fixture.session);
          await tester.runAsync(fixture.dispose);
        }
      },
    );
  }

  testWidgets('quality callbacks reject a replaced source and disposal', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(fixtureWithSource))!;
    try {
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (_) async => fail('No conversion was requested'),
          ),
        ),
      );
      final choices = find.byType(CompressionChoices);
      await revealMediaSetup(tester, choices);
      await settleMediaSetup(tester, fixture.session);
      final change = tester.widget<CompressionChoices>(choices).onChanged!;
      final old = fixture.session.source;
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      expect(fixture.session.source, isNot(same(old)));
      change(CompressionPreset.smaller);
      await settleMediaSetup(tester, fixture.session);
      await revealMediaSetup(tester, choices);
      expect(
        tester.widget<CompressionChoices>(choices).value,
        CompressionPreset.balanced,
      );
      final current = tester.widget<CompressionChoices>(choices).onChanged!;
      await tester.pumpWidget(const SizedBox());
      await settleMediaSetup(tester, fixture.session);
      expect(() => current(CompressionPreset.higherQuality), returnsNormally);
      expect(tester.takeException(), isNull);
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await settleMediaSetup(tester, fixture.session);
      await tester.runAsync(fixture.dispose);
    }
  });
}
