import 'dart:async';
import 'dart:ui' show Tristate;

// The player fake is supplied by the pinned platform interface dependency.
// ignore_for_file: depend_on_referenced_packages
import 'package:flutter/foundation.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_configuration.dart';
import 'package:video_converter/features/batch/batch_review_page.dart';
import 'package:video_converter/features/configure/compression_sample_controller.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/compression_sample_page.dart';
import 'package:video_converter/features/import/source_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import 'app/batch_session_test.dart' show TestBatchPlatform;
import 'app/compression_sample_test.dart' show ComparisonPlayers;
import 'support/compression_sample_fixture.dart';
import 'support/media_setup_fixture.dart';
import 'support/session_fixture.dart';
import 'support/widget_session_disposal.dart';

void largeViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(440, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> settleFileIO(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

SemanticsNode node(WidgetTester tester, String identifier) =>
    tester.getSemantics(find.bySemanticsIdentifier(identifier));

void main() {
  test(
    'input receipt owner IDs distinguish sentinel, delimiter and encoded input',
    () {
      expect(
        NativeUiIds.input(null, 'sample-play'),
        isNot(NativeUiIds.input('pending', 'sample-play')),
      );
      expect(
        NativeUiIds.input('a.b', 'sample-play'),
        isNot(NativeUiIds.input('a', 'b.sample-play')),
      );
      expect(
        NativeUiIds.input('a/b', 'continue'),
        isNot(NativeUiIds.input('a%2Fb', 'continue')),
      );
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform actual shell Queue tab preserves its supported ordinary semantics',
      (tester) async {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = platform;
        try {
          final fixture = (await tester.runAsync(
            () => SessionFixture.create(),
          ))!;
          addTearDown(() => disposeWidgetSession(tester, fixture));
          await tester.pumpWidget(
            ConverterApp(loadSession: () async => fixture.session),
          );
          await settleFileIO(tester);
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsIdentifier(NativeUiIds.libraryRoute),
            findsOneWidget,
          );
          SemanticsNode queueTab() => platform == TargetPlatform.android
              ? node(tester, NativeUiIds.queueTab)
              : tester.getSemantics(
                  find.descendant(
                    of: find.byType(CupertinoTabBar),
                    matching: find.text('Queue'),
                  ),
                );
          if (platform == TargetPlatform.iOS) {
            // The SDK has no tab action identifier API. Preserve its tab semantics
            // rather than publishing an identified, nonactionable icon node.
            expect(
              find.bySemanticsIdentifier(NativeUiIds.queueTab),
              findsNothing,
            );
          }
          var tab = queueTab();
          expect(tab.getSemanticsData().label, contains('Queue'));
          expect(tab.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
          expect(
            tab.getSemanticsData().flagsCollection.isSelected,
            isNot(Tristate.isTrue),
          );
          tab.owner!.performAction(tab.id, SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(
            find.bySemanticsIdentifier(NativeUiIds.queueRoute),
            findsOneWidget,
          );
          tab = queueTab();
          expect(
            tab.getSemanticsData().flagsCollection.isSelected,
            Tristate.isTrue,
          );
          expect(tab.getSemanticsData().label, contains('Queue'));
          if (platform == TargetPlatform.iOS) {
            expect(
              find.bySemanticsIdentifier(NativeUiIds.queueTab),
              findsNothing,
            );
          }
        } finally {
          await tester.pumpWidget(const SizedBox());
          // testWidgets checks the platform override before addTearDown executes.
          debugDefaultTargetPlatformOverride = previousPlatform;
        }
      },
    );
  }

  testWidgets(
    'actual Source keeps owned Continue separate from batch selection action',
    (tester) async {
      largeViewport(tester);
      final fixture = (await tester.runAsync(
        () => SessionFixture.create(
          features: const FeaturePolicy(internalProEnabled: true),
        ),
      ))!;
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await tester.runAsync(() => fixture.session.acquire(InputKind.files));
      final attempt = fixture.session.source!.input.attempt;
      await tester.pumpWidget(
        MaterialApp(
          home: SourcePage(
            loadSession: () async => fixture.session,
            task: ConversionTask.video,
          ),
        ),
      );
      await settleFileIO(tester);
      final next = NativeUiIds.input(attempt, NativeUiIds.sourceContinue);
      expect(
        find.bySemanticsIdentifier(NativeUiIds.sourceRoute),
        findsOneWidget,
      );
      expect(node(tester, next).getSemanticsData().label, 'Continue');
      expect(
        node(tester, next).getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );
      expect(
        node(tester, NativeUiIds.sourceSelectFiles).getSemanticsData().label,
        'Select several files · Pro',
      );
      expect(
        node(
          tester,
          NativeUiIds.sourceSelectFiles,
        ).getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.session.queue.record, isNull);
    },
  );

  testWidgets('Community batch picker is enabled and has no Pro label', (
    tester,
  ) async {
    largeViewport(tester);
    final fixture = (await tester.runAsync(
      () => SessionFixture.create(
        features: const FeaturePolicy(
          configuration: CommerceConfiguration(
            platform: TargetPlatform.android,
            releaseMode: true,
            communityBuild: true,
          ),
        ),
      ),
    ))!;
    addTearDown(() => disposeWidgetSession(tester, fixture));
    await tester.pumpWidget(
      MaterialApp(home: SourcePage(loadSession: () async => fixture.session)),
    );
    await tester.pumpAndSettle();

    final picker = node(
      tester,
      NativeUiIds.sourceSelectFiles,
    ).getSemanticsData();
    expect(picker.label, 'Select several files');
    expect(picker.hasAction(SemanticsAction.tap), isTrue);
  });

  testWidgets(
    'actual Batch Review Add identifier preserves enabled and disabled admission',
    (tester) async {
      largeViewport(tester);
      final batch = TestBatchPlatform()..count = 2;
      final fixture = (await tester.runAsync(
        () => SessionFixture.create(
          features: const FeaturePolicy(internalProEnabled: true),
          batchInputs: batch,
          availableBytes: () async => 1 << 40,
        ),
      ))!;
      batch.input = fixture.input;
      addTearDown(() => disposeWidgetSession(tester, fixture));
      await tester.runAsync(() => fixture.session.acquireMany(InputKind.files));
      await tester.pumpWidget(
        MaterialApp(
          home: BatchReviewPage(
            session: fixture.session,
            task: ConversionTask.video,
          ),
        ),
      );
      await settleFileIO(tester);
      await tester.ensureVisible(
        find.bySemanticsIdentifier(NativeUiIds.batchAddToQueue),
      );
      await tester.pump();
      expect(
        find.bySemanticsIdentifier(NativeUiIds.batchReviewRoute),
        findsOneWidget,
      );
      var add = node(tester, NativeUiIds.batchAddToQueue).getSemanticsData();
      expect(add.label, 'Add 2 to queue');
      expect(add.hasAction(SemanticsAction.tap), isTrue);
      // Deselect through the real control; no admission or private job injection.
      for (var i = 0; i < 2; i++) {
        final choice = find.byType(CheckboxListTile).at(i);
        await tester.ensureVisible(choice);
        await tester.tap(choice);
        await tester.pump();
      }
      await tester.ensureVisible(
        find.bySemanticsIdentifier(NativeUiIds.batchAddToQueue),
      );
      await tester.pump();
      add = node(tester, NativeUiIds.batchAddToQueue).getSemanticsData();
      expect(add.label, 'Add 0 to queue');
      expect(add.hasAction(SemanticsAction.tap), isFalse);
      expect(fixture.session.jobs.records, isEmpty);
      expect(fixture.session.queue.record, isNull);
    },
  );

  testWidgets(
    'actual ready Setup Start ID owns one guarded callback and excludes summary',
    (tester) async {
      largeViewport(tester);
      final previous = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = ComparisonPlayers();
      final fixture = (await tester.runAsync(() => SampleFixture.create()))!;
      final release = Completer<void>();
      var starts = 0;
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => fixture.dispose());
        VideoPlayerPlatform.instance = previous;
      });
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            onStart: (plan) async {
              starts++;
              await release.future;
            },
          ),
        ),
      );
      final id = NativeUiIds.input(
        fixture.session.source!.input.attempt,
        'start',
      );
      expect(
        find.bySemanticsIdentifier(NativeUiIds.configureRoute),
        findsOneWidget,
      );
      final start = node(tester, id);
      expect(start.getSemanticsData().label, 'Convert to MP4');
      expect(start.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      start.owner!.performAction(start.id, SemanticsAction.tap);
      start.owner!.performAction(start.id, SemanticsAction.tap);
      await tester.pump();
      expect(starts, 1);
      expect(
        node(tester, id).getSemanticsData().hasAction(SemanticsAction.tap),
        isFalse,
      );
      expect(fixture.jobs.records, isEmpty);
      release.complete();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'actual sample controls expose receipt-owned state action and seek separately',
    (tester) async {
      largeViewport(tester);
      final previous = VideoPlayerPlatform.instance;
      final players = ComparisonPlayers();
      VideoPlayerPlatform.instance = players;
      final fixture = (await tester.runAsync(() => SampleFixture.create()))!;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(fixture.dispose);
        VideoPlayerPlatform.instance = previous;
      });
      final reviewed = (await tester.runAsync(fixture.plan))!;
      final attempt = reviewed.source.input.attempt;
      await tester.runAsync(
        () => fixture.session.withCompressionSample(reviewed, (lease) async {
          final controller = CompressionSampleController(lease);
          try {
            await tester.pumpWidget(
              MaterialApp(home: CompressionSamplePage(controller: controller)),
            );
            await controller.open();
            await tester.pump();
            String id(String action) =>
                NativeUiIds.input(attempt, 'sample-$action');
            expect(
              find.bySemanticsIdentifier(NativeUiIds.sampleRoute),
              findsOneWidget,
            );
            expect(
              node(tester, id('generate')).getSemanticsData().label,
              'Generate sample',
            );
            expect(
              node(
                tester,
                id('generate'),
              ).getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
            expect(
              node(tester, id('return')).getSemanticsData().label,
              'Return to Setup',
            );
            expect(fixture.engine.sampleCount, 0);
            final generate = node(tester, id('generate'));
            generate.owner!.performAction(generate.id, SemanticsAction.tap);
            for (var i = 0; i < 100 && !controller.sampleReady; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            await tester.pump();
            expect(controller.sampleReady, isTrue);
            expect(fixture.engine.sampleCount, 1);
            expect(
              node(
                tester,
                id('side-original'),
              ).getSemanticsData().flagsCollection.isSelected,
              Tristate.isTrue,
            );
            expect(
              node(tester, id('side-sample')).getSemanticsData().label,
              'Sample',
            );
            expect(
              node(
                tester,
                id('side-sample'),
              ).getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
            expect(
              node(tester, id('play')).getSemanticsData().label,
              'Play range',
            );
            final seek = node(tester, id('seek')).getSemanticsData();
            expect(seek.value, contains('seconds in range'));
            expect(seek.hasAction(SemanticsAction.increase), isTrue);
            expect(seek.hasAction(SemanticsAction.tap), isFalse);
            expect(fixture.jobs.records, isEmpty);
          } finally {
            await tester.pumpWidget(const SizedBox());
            await controller.close();
          }
        }),
      );
    },
  );
}
