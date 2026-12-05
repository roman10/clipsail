import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/audio_configure_page.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/configure/choice_list.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_review_page.dart';
import 'package:video_converter/profiles/presets_page.dart';
import 'package:video_converter/profiles/preset_resolver.dart';

import '../support/media_setup_fixture.dart';
import '../support/session_fixture.dart';
import 'preset_configure_flow_test.dart' show settlePresetIo;

void main() {
  late SessionFixture fixture;
  setUp(() async {
    fixture = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
    );
    await fixture.session.acquire(InputKind.files);
  });
  tearDown(() => fixture.dispose());

  Widget chooser() =>
      MaterialApp(home: SourcePage(loadSession: () async => fixture.session));
  Future<void> openPreset(WidgetTester tester, String name) async {
    await tester.pumpWidget(chooser());
    await tester.pumpAndSettle();
    final entry = find.byKey(const ValueKey('review-saved-preset'));
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    expect(entry.hitTestable(), findsOneWidget);
    await tester.tap(entry);
    await settlePresetIo(tester);
    expect(find.byType(PresetsPage), findsOneWidget);
    expect(
      tester.widget<PresetsPage>(find.byType(PresetsPage)).operation,
      isNull,
    );
    await tester.scrollUntilVisible(find.text(name), 180);
    await tester.ensureVisible(find.text(name));
    await tester.tap(find.text(name));
    await settlePresetIo(tester);
    expect(find.byType(PresetReviewPage), findsOneWidget);
    expect(fixture.session.jobs.records, isEmpty);
    expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
  }

  Future<void> apply(WidgetTester tester) async {
    await tester.scrollUntilVisible(find.text('Use these settings'), 180);
    await tester.ensureVisible(find.text('Use these settings'));
    await tester.tap(find.text('Use these settings'));
    await settlePresetIo(tester);
    await settleMediaSetup(tester, fixture.session);
  }

  for (final audio in [false, true]) {
    testWidgets(
      'saved ${audio ? 'audio' : 'video'} entry reviews before explicit Setup Start',
      (tester) async {
        const edits = MediaEdits(
          trimStart: Duration(seconds: 1),
          trimEnd: Duration(seconds: 4),
        );
        final request = audio
            ? const JobRequest.audio(AudioTarget.m4a, edits: edits)
            : const JobRequest.video(
                VideoSettings(edits: edits, videoBitrate: 2800000),
              );
        final preset = (await tester.runAsync(
          () => fixture.session.presetStore.create(
            audio ? 'Saved audio' : 'Saved video',
            request,
          ),
        ))!;
        final source = fixture.session.source;
        await openPreset(tester, preset.name);
        final reviewed = tester
            .widget<PresetReviewPage>(find.byType(PresetReviewPage))
            .resolution;
        expect(reviewed.canApply, isTrue);
        expect(reviewed.source, same(source));
        await apply(tester);
        expect(fixture.session.source, same(source));
        expect(fixture.session.jobs.records, isEmpty);
        expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        if (audio) {
          expect(
            tester
                .widget<AudioConfigurePage>(find.byType(AudioConfigurePage))
                .reviewedPreset,
            same(reviewed),
          );
        } else {
          expect(
            tester
                .widget<ConfigurePage>(find.byType(ConfigurePage))
                .reviewedPreset,
            same(reviewed),
          );
        }
        // Seed the same public Setup state with a captured admission callback;
        // catalog edits must not replace the reviewed preset/version/request.
        await tester.runAsync(
          () => fixture.session.presetStore.rename(
            preset,
            'Later catalog version',
          ),
        );
        ConversionPlan? videoStart;
        AudioConversionPlan? audioStart;
        await pumpMediaSetup(
          tester,
          fixture.session,
          MaterialApp(
            key: UniqueKey(),
            home: audio
                ? AudioConfigurePage(
                    session: fixture.session,
                    reviewedPreset: reviewed,
                    onStart: (plan) async {
                      audioStart = plan;
                    },
                  )
                : ConfigurePage(
                    session: fixture.session,
                    reviewedPreset: reviewed,
                    onStart: (plan) async {
                      videoStart = plan;
                    },
                  ),
          ),
        );
        expect(videoStart, isNull);
        expect(audioStart, isNull);
        final start = find.widgetWithText(
          FilledButton,
          audio ? 'Extract audio' : 'Convert to MP4',
        );
        await tester.ensureVisible(start);
        await settleMediaSetup(tester, fixture.session);
        expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
        await tester.tap(start);
        await tester.pumpAndSettle();
        final snapshot = audio
            ? audioStart!.presetSnapshot
            : videoStart!.presetSnapshot;
        expect(snapshot!.id, preset.id);
        expect(snapshot.version, preset.version);
        expect(snapshot.request.toJson(), reviewed.request!.toJson());
        expect(audio ? audioStart!.source : videoStart!.source, same(source));
        expect(fixture.session.jobs.records, isEmpty);
        expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      },
    );
  }

  for (final audio in [false, true]) {
    testWidgets(
      'seeded ${audio ? 'audio' : 'video'} Setup rejects source replacement before Start',
      (tester) async {
        final preset = (await tester.runAsync(
          () => fixture.session.presetStore.create(
            'Pinned seed',
            audio
                ? const JobRequest.audio(AudioTarget.m4a)
                : const JobRequest.video(VideoSettings()),
          ),
        ))!;
        final resolution = PresetResolver(fixture.session.features).resolve(
          preset: preset,
          source: fixture.session.source!,
          capabilities: await fixture.engine.initialize(),
          encoder: Platform.isAndroid
              ? VideoEncoder.mediaCodec
              : VideoEncoder.videoToolbox,
        );
        var starts = 0;
        await pumpMediaSetup(
          tester,
          fixture.session,
          MaterialApp(
            home: audio
                ? AudioConfigurePage(
                    session: fixture.session,
                    reviewedPreset: resolution,
                    onStart: (_) async {
                      starts++;
                    },
                  )
                : ConfigurePage(
                    session: fixture.session,
                    reviewedPreset: resolution,
                    onStart: (_) async {
                      starts++;
                    },
                  ),
          ),
        );
        final start = find.widgetWithText(
          FilledButton,
          audio ? 'Extract audio' : 'Convert to MP4',
        );
        await tester.ensureVisible(start);
        await settleMediaSetup(tester, fixture.session);
        final oldStart = tester.widget<FilledButton>(start).onPressed!;
        await tester.runAsync(() => fixture.session.acquire(InputKind.files));
        oldStart();
        await tester.pumpAndSettle();
        await settleMediaSetup(tester, fixture.session);
        expect(starts, 0);
        expect(start, findsNothing);
        expect(fixture.session.jobs.records, isEmpty);
        expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
        await tester.runAsync(() => tester.pumpWidget(const SizedBox()));
      },
    );
  }

  testWidgets('saved preset entry remains closed for free policy', (
    tester,
  ) async {
    final free = (await tester.runAsync(() => SessionFixture.create()))!;
    try {
      await tester.runAsync(() => free.session.acquire(InputKind.files));
      await tester.pumpWidget(
        MaterialApp(home: SourcePage(loadSession: () async => free.session)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Use a saved preset'), findsNothing);
      expect(find.byType(PresetsPage), findsNothing);
      expect(free.session.jobs.records, isEmpty);
      expect(free.engine.videoCount + free.engine.audioCount, 0);
      await tester.pumpWidget(const SizedBox());
    } finally {
      await tester.runAsync(free.dispose);
    }
  });

  testWidgets(
    'stale preset entry callbacks cannot open over an owner or new source',
    (tester) async {
      await tester.pumpWidget(chooser());
      await tester.pumpAndSettle();
      final entry = find.byKey(const ValueKey('review-saved-preset'));
      final list = find.ancestor(
        of: entry,
        matching: find.byType(ChoiceList<String>),
      );
      final callback = tester.widget<ChoiceList<String>>(list).onChanged!;
      final release = Completer<void>();
      final owner = fixture.session.withAppTools(() => release.future);
      callback('review-saved-preset');
      await tester.pump();
      expect(find.byType(PresetsPage), findsNothing);
      release.complete();
      await owner;
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      callback('review-saved-preset');
      await tester.pump();
      expect(find.byType(PresetsPage), findsNothing);
      expect(fixture.session.jobs.records, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('preset Apply rejects a busy owner and changed review source', (
    tester,
  ) async {
    await tester.runAsync(
      () => fixture.session.presetStore.create(
        'Pinned source',
        const JobRequest.video(VideoSettings()),
      ),
    );
    await openPreset(tester, 'Pinned source');
    final review = tester.widget<PresetReviewPage>(
      find.byType(PresetReviewPage),
    );
    final release = Completer<void>();
    final owner = fixture.session.withAppTools(() => release.future);
    await expectLater(
      review.onApply(review.resolution),
      throwsA(isA<MediaFailure>()),
    );
    release.complete();
    await owner;
    await tester.runAsync(() => fixture.session.acquire(InputKind.files));
    await expectLater(
      review.onApply(review.resolution),
      throwsA(isA<MediaFailure>()),
    );
    expect(find.byType(PresetReviewPage), findsOneWidget);
    expect(find.byType(ConfigurePage), findsNothing);
    expect(find.byType(AudioConfigurePage), findsNothing);
    expect(fixture.session.jobs.records, isEmpty);
    expect(fixture.engine.videoCount + fixture.engine.audioCount, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
