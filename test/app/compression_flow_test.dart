import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/features/configure/configure_page.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/configure/media_edit_controls.dart';
import 'package:video_converter/features/configure/setup_bar.dart';
import 'package:video_converter/features/configure/setup_section.dart';
import 'package:video_converter/features/processing/job_labels.dart';
import 'package:video_converter/features/queue/now_card.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/shared/media_labels.dart';

import '../support/session_fixture.dart';
import '../support/media_setup_fixture.dart';

void main() {
  late SessionFixture fixture;
  var ownedByApp = false;
  setUp(() async {
    ownedByApp = false;
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
  });
  tearDown(() => fixture.dispose(disposeSession: !ownedByApp));

  test('preset metadata survives recovery without altering the engine request receipt', () async {
    final plan = ConversionPlan.compress(
      source: fixture.session.source!,
      capabilities: await fixture.engine.initialize(),
      encoder: VideoEncoder.mediaCodec,
      preset: CompressionPreset.higherQuality,
    );
    await fixture.session.convertVideo(plan);
    await fixture.session.jobs.initialize();
    final job = fixture.session.jobs.records.single;
    expect(job.state, JobState.completed);
    expect(job.compressionPreset, CompressionPreset.higherQuality);
    expect(jobLabel(job), 'Video compression · Higher quality');
    expect(jobTaskLabel(job), 'Make smaller · Higher quality');
    expect(
      fixture.session.preferredCompressionPreset,
      CompressionPreset.higherQuality,
    );
    expect(job.request.toJson(), plan.request.toJson());
    final artifact = await fixture.session.jobs.readResult(job.id);
    expect(artifact.request, plan.request.toJson());
    final legacy = job.toJson()..remove('compressionPreset');
    expect(JobRecord.fromJson(legacy).compressionPreset, isNull);
  });

  test(
    'last used compression choice survives an unrelated MP4 conversion',
    () async {
      final source = fixture.session.source!;
      final capabilities = await fixture.engine.initialize();
      await fixture.session.convertVideo(
        ConversionPlan.compress(
          source: source,
          capabilities: capabilities,
          encoder: VideoEncoder.mediaCodec,
          preset: CompressionPreset.smaller,
        ),
      );
      await fixture.session.convertVideo(
        ConversionPlan.mp4(
          source: source,
          capabilities: capabilities,
          encoder: VideoEncoder.mediaCodec,
        ),
      );
      await fixture.session.jobs.initialize();
      expect(
        fixture.session.preferredCompressionPreset,
        CompressionPreset.smaller,
      );
      expect(fixture.session.jobs.records.first.compressionPreset, isNull);
    },
  );

  testWidgets(
    'preset selection reviews the latest immutable plan and serializes Start',
    (tester) async {
      ConversionPlan? reviewed;
      final done = Completer<void>();
      var starts = 0;
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (plan) {
              reviewed = plan;
              starts++;
              return done.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await revealMediaSetup(tester, find.text('Balanced'));
      expect(find.text('Balanced'), findsOneWidget);
      await revealMediaSetup(tester, find.textContaining('already compact'));
      await tester.pumpAndSettle();
      expect(find.textContaining('already compact'), findsOneWidget);
      // The warning is a notice right after the choices, before the edits,
      // and the bar no longer claims the file gets smaller.
      expect(
        find.descendant(
          of: find.byType(SetupNotice),
          matching: find.textContaining('already compact'),
        ),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.byType(SetupNotice)).dy,
        greaterThan(tester.getTopLeft(find.text('Higher quality')).dy),
      );
      expect(
        tester.getTopLeft(find.byType(SetupNotice)).dy,
        lessThan(tester.getTopLeft(find.byType(MediaEditControls)).dy),
      );
      expect(
        find.descendant(
          of: find.byType(SetupBar),
          matching: find.text('May not get smaller · estimate'),
        ),
        findsOneWidget,
      );
      await revealMediaSetup(tester, find.text('Smaller'), delta: -200);
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      expect(fixture.session.isBusy, isFalse);
      await Scrollable.ensureVisible(
        tester.element(find.text('Smaller')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      expect(find.text('Smaller').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Smaller'));
      await tester.pumpAndSettle();
      final start = find.widgetWithText(FilledButton, 'Make smaller');
      expect(start.hitTestable(), findsOneWidget);
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
      await tester.tap(start);
      await tester.tap(start);
      await tester.pump();
      expect(starts, 1);
      expect(reviewed!.compressionPreset, CompressionPreset.smaller);
      expect(reviewed!.request.videoSettings!.maxShortEdge, 480);
      done.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a stale rendered Start cannot submit the previous preset in the same frame',
    (tester) async {
      tester.view.physicalSize = const Size(600, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var starts = 0;
      final done = Completer<void>();
      addTearDown(() {
        if (!done.isCompleted) done.complete();
      });
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (_) {
              starts++;
              return done.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final start = find.widgetWithText(FilledButton, 'Make smaller');
      expect(start.hitTestable(), findsOneWidget);
      await settleMediaSetup(tester, fixture.session);
      expect(fixture.session.isBusy, isFalse);
      await Scrollable.ensureVisible(
        tester.element(find.text('Smaller')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      expect(find.text('Smaller').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Smaller'));
      // Deliberately no frame: the old button closure still holds Balanced.
      await tester.tap(start);
      expect(starts, 0);
      await tester.pumpAndSettle();
      await tester.tap(start);
      expect(starts, 1);
      done.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Library Make smaller reaches its configuration through verified source review',
    (tester) async {
      ownedByApp = true;
      await tester.pumpWidget(
        ConverterApp(loadSession: () async => fixture.session),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Make smaller'), 200);
      await tester.ensureVisible(find.text('Make smaller'));
      await tester.tap(find.text('Make smaller'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Continue'), 200);
      await tester.ensureVisible(find.text('Continue'));
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.byType(ConfigurePage), findsOneWidget);
      await revealMediaSetup(tester, find.text('Higher quality'));
      // The decision comes first: no tagline heading above Quality.
      expect(setupHeadings(tester).first, 'Quality');
      expect(find.text('Higher quality'), findsOneWidget);
      expect(fixture.engine.videoCount, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'each quality level shows the estimate of its own plan and the bar follows the choice',
    (tester) async {
      final capabilities = await fixture.engine.initialize();
      final source = fixture.session.source!;
      int estimate(CompressionPreset preset) => ConversionPlan.compress(
        source: source,
        capabilities: capabilities,
        encoder: Platform.isAndroid
            ? VideoEncoder.mediaCodec
            : VideoEncoder.videoToolbox,
        preset: preset,
      ).estimatedBytes;
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          home: ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await revealMediaSetup(tester, find.text('Quality'));
      expect(find.text('Quality'), findsOneWidget);
      expect(find.textContaining('preset'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Make smaller'),
        ),
        findsOneWidget,
      );
      final estimates = [
        for (final preset in CompressionPreset.values) estimate(preset),
      ];
      // Smaller, Balanced and Higher quality are ordered by size.
      expect(estimates, orderedEquals([...estimates]..sort()));
      for (final preset in CompressionPreset.values) {
        await tester.ensureVisible(find.byKey(ValueKey(preset)));
        expect(
          find.descendant(
            of: find.byKey(ValueKey(preset)),
            matching: find.text('From ${mediaSize(estimate(preset))}'),
          ),
          findsOneWidget,
        );
      }
      // The test source is four bytes, so no saving is claimed.
      String range(CompressionPreset preset) =>
          '≈ ${mediaSizeRange(estimate(preset), (estimate(preset) * videoEstimateUpperFactor).ceil())}';
      Finder bar(String text) =>
          find.descendant(of: find.byType(SetupBar), matching: find.text(text));
      expect(bar(range(CompressionPreset.balanced)), findsOneWidget);
      expect(bar('${mediaSize(source.input.bytes)} →'), findsOneWidget);
      expect(bar('May not get smaller · estimate'), findsOneWidget);
      expect(
        estimate(CompressionPreset.smaller),
        isNot(estimate(CompressionPreset.balanced)),
      );
      await tester.ensureVisible(find.text('Smaller'));
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      expect(fixture.session.isBusy, isFalse);
      await Scrollable.ensureVisible(
        tester.element(find.text('Smaller')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      expect(find.text('Smaller').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Smaller'));
      await tester.pumpAndSettle();
      expect(bar(range(CompressionPreset.smaller)), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'compression choices and Start remain usable on a narrow screen with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpMediaSetup(
        tester,
        fixture.session,
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ConfigurePage(
            session: fixture.session,
            compression: true,
            onStart: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Higher quality'), 250);
      await tester.ensureVisible(find.text('Higher quality'));
      await tester.pumpAndSettle();
      expect(find.text('Higher quality').hitTestable(), findsOneWidget);
      await settleMediaSetup(tester, fixture.session);
      await tester.tap(find.text('Higher quality'));
      await tester.pumpAndSettle();
      final start = find.widgetWithText(FilledButton, 'Make smaller');
      await tester.scrollUntilVisible(start, 250);
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      await settleMediaSetup(tester, fixture.session);
      expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
