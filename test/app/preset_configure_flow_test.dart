import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/profiles/presets_page.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_resolver.dart';
import 'package:video_converter/profiles/preset_review_page.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

Future<void> settlePresetIo(
  WidgetTester tester, {
  bool savingDialog = false,
}) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        (!tester.binding.hasScheduledFrame ||
            savingDialog &&
                find
                    .byType(TextFormField)
                    .hitTestable()
                    .evaluate()
                    .isNotEmpty)) {
      return;
    }
  }
  fail('Preset flow did not settle');
}

void main() {
  late SessionFixture fixture;
  setUp(() async {
    fixture = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
    );
    await fixture.session.acquire(InputKind.files);
  });
  tearDown(() => fixture.dispose());

  testWidgets(
    'Use preset reviews current file and snapshots exact request at admission',
    (tester) async {
      const edits = MediaEdits(
        trimStart: Duration(seconds: 1),
        trimEnd: Duration(seconds: 4),
        quarterTurns: 1,
        mute: true,
      );
      final preset = (await tester.runAsync(
        () => fixture.session.presetStore.create(
          'Portrait crop',
          const JobRequest.video(
            VideoSettings(edits: edits, videoBitrate: 2800000),
          ),
        ),
      ))!;
      ConversionPlan? reviewed;
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            onStart: (plan) async {
              reviewed = plan;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Presets'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Presets'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Presets'));
      await settlePresetIo(tester);
      await tester.scrollUntilVisible(
        find.text('Portrait crop'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Portrait crop'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Portrait crop'));
      await settlePresetIo(tester);
      expect(find.byType(PresetReviewPage), findsOneWidget);
      expect(fixture.engine.videoCount, 0);
      await tester.scrollUntilVisible(
        find.text('Use these settings'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Use these settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use these settings'));
      await settlePresetIo(tester);
      await tester.scrollUntilVisible(
        find.text('Preset: Portrait crop'),
        -180,
        scrollable: mediaSetupScrollable(),
      );
      expect(find.text('Preset: Portrait crop'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.widgetWithText(FilledButton, 'Convert to MP4'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Convert to MP4'),
      );
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      expect(fixture.session.isBusy, isFalse);
      await tester.tap(find.widgetWithText(FilledButton, 'Convert to MP4'));
      await tester.pumpAndSettle();
      expect(reviewed!.request.edits, edits);
      expect(reviewed!.request.videoSettings!.videoBitrate, 2800000);
      expect(reviewed!.presetSnapshot!.id, preset.id);
      await tester.runAsync(() => fixture.session.convertVideo(reviewed!));
      final job = fixture.session.currentJob!;
      expect(job.snapshots!.preset!.name, 'Portrait crop');
      expect(
        job.snapshots!.preset!.request.toJson(),
        reviewed!.request.toJson(),
      );
      await tester.runAsync(() => fixture.session.presetStore.delete(preset));
      await tester.runAsync(fixture.session.jobs.initialize);
      expect(
        fixture.session.currentJob!.snapshots!.preset!.request.edits,
        edits,
      );
      await tester.scrollUntilVisible(
        find.text('No sound'),
        -180,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.widgetWithText(FilterChip, 'No sound')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'No sound'))
            .onSelected,
        isNotNull,
      );
      await tester.tap(find.text('No sound'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.widgetWithText(FilledButton, 'Convert to MP4'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Convert to MP4'),
      );
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      expect(fixture.session.isBusy, isFalse);
      await tester.tap(find.widgetWithText(FilledButton, 'Convert to MP4'));
      await tester.pumpAndSettle();
      expect(reviewed!.presetSnapshot, isNull);
      expect(reviewed!.request.videoSettings!.videoBitrate, 2800000);
      expect(reviewed!.request.edits.mute, isFalse);
      expect(job.snapshots!.preset!.request.edits.mute, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Save as preset captures current reviewed edits without starting conversion',
    (tester) async {
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(session: fixture.session, onStart: (_) async {}),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Rotate'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Rotate'));
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      await tester.tap(find.text('Rotate'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Presets'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Presets'));
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      // One Presets row opens the manager, which offers Save as preset.
      await tester.tap(find.text('Presets'));
      await settlePresetIo(tester);
      expect(find.byType(PresetsPage), findsOneWidget);
      await tester.tap(find.text('Save as preset'));
      // A ready autofocus field can keep scheduling caret animation frames.
      await settlePresetIo(tester, savingDialog: true);
      await tester.enterText(find.byType(TextFormField), 'Turned video');
      await tester.tap(find.text('Save'));
      await settlePresetIo(tester);
      final saved = (await tester.runAsync(fixture.session.presetStore.load))!
          .presets
          .single;
      expect(saved.request.edits.quarterTurns, 1);
      expect(saved.request.videoSettings!.encoder, isNull);
      expect(fixture.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'audio preset snapshot survives admission and catalog updates',
    () async {
      final preset = await fixture.session.presetStore.create(
        'My M4A',
        const JobRequest.audio(AudioTarget.m4a),
      );
      final resolution = PresetResolver(fixture.session.features).resolve(
        preset: preset,
        source: fixture.session.source!,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      );
      final plan = AudioConversionPlan.create(
        source: resolution.source,
        capabilities: await fixture.engine.initialize(),
        target: AudioTarget.m4a,
        presetSnapshot: resolution.snapshot,
      );
      await fixture.session.convertAudio(plan);
      expect(fixture.session.conversionError, isNull);
      final saved = fixture.session.currentJob!;
      await fixture.session.presetStore.rename(preset, 'Changed');
      await fixture.session.jobs.initialize();
      expect(fixture.session.currentJob!.id, saved.id);
      expect(fixture.session.currentJob!.snapshots!.preset!.name, 'My M4A');
      expect(
        fixture.session.currentJob!.snapshots!.preset!.request.audioTarget,
        AudioTarget.m4a,
      );
    },
  );

  testWidgets('custom affordances remain absent when the Pro gate is closed', (
    tester,
  ) async {
    final closed = (await tester.runAsync(SessionFixture.create))!;
    await tester.runAsync(() => closed.session.acquire(InputKind.files));
    await pumpMediaSetup(
      tester,
      closed.session,
      MaterialApp(
        home: ConfigurePage(session: closed.session, onStart: (_) async {}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.widgetWithText(FilledButton, 'Convert to MP4'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Presets'), findsNothing);
    expect(find.text('Use preset'), findsNothing);
    expect(find.text('Save as preset'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(closed.dispose);
  });
  test(
    'a mismatched preset admission snapshot is rejected before creating a job',
    () async {
      final source = fixture.session.source!;
      final capabilities = await fixture.engine.initialize();
      final request = JobRequest.video(
        VideoSettings(encoder: VideoEncoder.mediaCodec),
      );
      final plan = ConversionPlan.fromRequest(
        source: source,
        capabilities: capabilities,
        encoder: VideoEncoder.mediaCodec,
        request: request,
        presetSnapshot: const PresetSnapshot(
          id: 'preset-wrong',
          version: 1,
          name: 'Wrong',
          request: JobRequest.audio(AudioTarget.mp3),
        ),
      );
      await fixture.session.convertVideo(plan);
      expect(fixture.session.conversionError, MediaError.unsupportedProfile);
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.engine.videoCount, 0);
    },
  );
  testWidgets('stale same-frame Save cannot capture the previous settings', (
    tester,
  ) async {
    await pumpMediaSetup(
      tester,
      fixture.session,
      MaterialApp(
        home: ConfigurePage(session: fixture.session, onStart: (_) async {}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Presets'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    final oldSave = tester
        .widget<SetupActionRow>(find.widgetWithText(SetupActionRow, 'Presets'))
        .onPressed!;
    await tester.scrollUntilVisible(
      find.text('Rotate'),
      -180,
      scrollable: find.byType(Scrollable).first,
    );
    tester.widget<MediaEditControls>(find.byType(MediaEditControls)).onChanged!(
      const MediaEdits(mute: true),
    );
    oldSave();
    await tester.pumpAndSettle();
    expect(find.byType(PresetsPage), findsNothing);
    expect(
      (await tester.runAsync(fixture.session.presetStore.load))!.presets,
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
  });
}
