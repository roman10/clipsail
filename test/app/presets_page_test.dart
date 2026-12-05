import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_resolver.dart';
import 'package:video_converter/profiles/preset_review_page.dart';
import 'package:video_converter/profiles/preset_store.dart';
import 'package:video_converter/profiles/presets_page.dart';
import 'package:video_converter/profiles/saved_preset.dart';

import '../support/session_fixture.dart';

Future<void> settleIo(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        !tester.binding.hasScheduledFrame) {
      return;
    }
  }
  fail('Preset page did not become idle');
}

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory('.build/test-presets').create(recursive: true);
    root = await root.createTemp('page-');
  });
  tearDown(() => root.delete(recursive: true));

  testWidgets(
    'saving reviewed settings persists without converting and protects built-ins',
    (tester) async {
      final store = PresetStore(
        root,
        policy: const FeaturePolicy(internalProEnabled: true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: PresetsPage(
            store: store,
            reviewedRequest: const JobRequest.audio(AudioTarget.mp3),
          ),
        ),
      );
      await settleIo(tester);
      await tester.tap(find.text('Save as preset'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'My audio');
      await tester.tap(find.text('Save'));
      await settleIo(tester);
      final saved = (await tester.runAsync(store.load))!.presets.single;
      expect(saved.name, 'My audio');
      expect(saved.request.operation, JobOperation.audio);
      await tester.scrollUntilVisible(find.text('Convert to MP4'), 120);
      await tester.tap(find.byTooltip('Manage Convert to MP4'));
      await tester.pumpAndSettle();
      expect(find.text('Duplicate'), findsOneWidget);
      expect(find.text('Rename'), findsNothing);
      expect(find.text('Delete'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'closed build keeps built-ins visible and hides custom save affordance',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PresetsPage(
            store: PresetStore(root, policy: const FeaturePolicy()),
            reviewedRequest: const JobRequest.audio(AudioTarget.mp3),
          ),
        ),
      );
      await settleIo(tester);
      expect(find.text('Save as preset'), findsNothing);
      expect(find.text('Convert to MP4'), findsOneWidget);
      expect(
        find.textContaining('Custom presets are not available'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('management and rename dialog remain usable at 200% text', (
    tester,
  ) async {
    final store = PresetStore(
      root,
      policy: const FeaturePolicy(internalProEnabled: true),
    );
    final preset = (await tester.runAsync(
      () => store.create(
        'A long saved preset name for messages and shared family videos',
        const JobRequest.audio(AudioTarget.mp3),
      ),
    ))!;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: PresetsPage(store: store, onUse: (_) async {}),
        ),
      );
      await settleIo(tester);
      final menu = find.byTooltip('Manage ${preset.name}');
      await tester.scrollUntilVisible(menu, 160);
      await tester.ensureVisible(menu);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Family audio');
      await tester.ensureVisible(find.text('Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await settleIo(tester);
      for (var i = 0; i < 100; i++) {
        final catalog = await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return store.load();
        });
        await tester.pump(const Duration(milliseconds: 20));
        if (catalog!.presets.single.name == 'Family audio') break;
      }
      expect(
        (await tester.runAsync(store.load))!.presets.single.name,
        'Family audio',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    } finally {
      semantics.dispose();
    }
  });

  group('preset review', () {
    late SessionFixture fixture;
    setUp(() async {
      fixture = await SessionFixture.create();
      await fixture.session.acquire(InputKind.files);
    });
    tearDown(() => fixture.dispose());
    Future<PresetResolution> resolve(VideoSettings settings) async =>
        const PresetResolver(FeaturePolicy(internalProEnabled: true)).resolve(
          preset: SavedPreset.fromReviewed(
            id: 'preset-review',
            name: 'My edit',
            request: JobRequest.video(settings),
          ),
          source: fixture.session.source!,
          capabilities: await fixture.engine.initialize(),
          encoder: VideoEncoder.mediaCodec,
        );

    testWidgets(
      'unsupported values are visible with no Apply action at 200% text',
      (tester) async {
        final result = (await tester.runAsync(
          () => resolve(const VideoSettings(frameRate: 60)),
        ))!;
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: PresetReviewPage(
              resolution: result,
              onApply: (_) async => fail('Unsupported preset applied'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.textContaining('60 fps exceeds'),
          160,
        );
        expect(find.text('Use these settings'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'Apply is serialized and returns exact immutable resolution without encoding',
      (tester) async {
        final result = (await tester.runAsync(
          () => resolve(const VideoSettings(edits: MediaEdits(mute: true))),
        ))!;
        var applied = 0;
        final release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: PresetReviewPage(
              resolution: result,
              onApply: (actual) async {
                expect(actual, same(result));
                applied++;
                await release.future;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Use these settings'), 160);
        await tester.ensureVisible(find.text('Use these settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Use these settings'));
        await tester.tap(find.text('Use these settings'));
        await tester.pumpAndSettle();
        expect(applied, 1);
        expect(fixture.engine.videoCount, 0);
        release.complete();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
