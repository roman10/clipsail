import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/media/result_thumbnail.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/storage/result_thumbnail_store.dart';

import '../result_thumbnail_test.dart' show ThumbnailRuntime;
import '../support/session_fixture.dart';
import '../support/widget_thumbnail_drain.dart';
import '../support/thumbnail_image.dart';

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 500 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

Future<Map<String, String>> _durable(Directory root) async => {
  await for (final file in root.list(recursive: true, followLinks: false))
    if (file is File && !file.path.contains('/result-thumbnails-v1/'))
      file.path: await fileSha256(file),
};

void main() {
  late SessionFixture f;
  late ResultController c;
  late ThumbnailRuntime runtime;
  Future<void> prepare({bool pro = false}) async {
    runtime = ThumbnailRuntime();
    f = await SessionFixture.create(
      features: FeaturePolicy(internalProEnabled: pro),
      thumbnailGenerator: ResultThumbnailGenerator(runtime: runtime),
      availableBytes: () async => 1 << 40,
    );
    f.input.displayName = 'Original-holiday.mp4';
    await f.session.acquire(InputKind.files);
    await f.session.convertVideo(
      ConversionPlan.mp4(
        source: f.session.source!,
        capabilities: await f.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
      ),
    );
    c = ResultController(f.session, f.session.currentJob!.id);
    await c.load();
  }

  Future<void> cleanup() async {
    c.dispose();
    await f.session.stopLibraryThumbnail();
    await f.dispose();
  }

  Future<void> cleanupWidget(WidgetTester tester) async {
    c.dispose();
    await drainWidgetThumbnails(tester, f.session);
    await tester.runAsync(() => f.dispose());
  }

  testWidgets(
    'free verified result has actual cached hero; rendering starts no export and needs no source lease',
    (tester) async {
      await tester.runAsync(() => prepare());
      try {
        await tester.runAsync(
          () =>
              ResultThumbnailStore(f.root)
                  .write(c.artifact!.resultSha256, thumbnailImage()),
        );
        final before = await tester.runAsync(() => _durable(f.root));
        final imports = f.input.acquireCount, probes = f.engine.probeCount;
        await tester.pumpWidget(MaterialApp(home: ResultView(controller: c)));
        await tester.pump(const Duration(milliseconds: 300));
        await _until(tester, () => find.byType(Image).evaluate().isNotEmpty);
        expect(runtime.arguments, isNull);
        expect(find.text('Open video'), findsOneWidget);
        expect(find.text('Save as preset'), findsNothing);
        expect(f.platform.chooseCount, 0);
        expect(f.platform.writeCount, 0);
        expect(f.platform.shareCount, 0);
        expect(f.input.acquireCount, imports);
        expect(f.engine.probeCount, probes);
        expect(await tester.runAsync(() => _durable(f.root)), before);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _until(tester, () => !f.session.isBusy);
        await cleanupWidget(tester);
      }
    },
  );

  test('explicit open cancels and drains real thumbnail work before opening; access never enters an export', () async {
    await prepare();
    try {
      runtime.release = Completer<void>();
      final preview = f.session.libraryThumbnail(c.job!, () => true);
      await runtime.entered.future;
      final opening = c.open();
      await Future<void>.delayed(Duration.zero);
      expect(runtime.cancels, greaterThan(0));
      expect(f.platform.openCount, 0);
      expect(f.session.isBusy, isTrue);
      runtime.release!.complete();
      await preview;
      await opening;
      expect(f.platform.openCount, 1);
      expect(f.platform.chooseCount, 0);
      expect(f.session.isBusy, isFalse);
      expect(runtime.clears, 1);
    } finally {
      await cleanup();
    }
  });

  for (final action in ['Save to Files', 'Share', 'Rename result']) {
    testWidgets(
      '$action rechecks the current Result after thumbnail cancellation drains',
      (tester) async {
        await tester.runAsync(() => prepare());
        try {
          runtime.release = Completer<void>();
          final nav = GlobalKey<NavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: nav,
              home: ResultView(controller: c),
            ),
          );
          await tester.pump(const Duration(milliseconds: 300));
          await _until(tester, () => runtime.entered.isCompleted);
          await tester.scrollUntilVisible(
            find.widgetWithText(OutlinedButton, action),
            200,
          );
          await tester.pump();
          final callback = tester
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, action),
              )
              .onPressed!;
          callback();
          await _until(tester, () => runtime.cancels > 0);
          expect(f.session.isBusy, isTrue);
          unawaited(
            nav.currentState!.push<void>(
              MaterialPageRoute(
                builder: (_) => const Scaffold(body: Text('Covered')),
              ),
            ),
          );
          await tester.pumpAndSettle();
          runtime.release!.complete();
          await _until(tester, () => !f.session.isBusy && !c.busy);
          await tester.pumpAndSettle();
          expect(find.text('Covered'), findsOneWidget);
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.byKey(const ValueKey('result-name')), findsNothing);
          expect(f.platform.chooseCount, 0);
          expect(f.platform.writeCount, 0);
          expect(f.platform.shareCount, 0);
          expect(c.previewAllowed, isTrue);
          expect(f.engine.videoCount, 1);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        } finally {
          await tester.pumpWidget(const SizedBox());
          if (!runtime.release!.isCompleted) runtime.release!.complete();
          await _until(tester, () => !f.session.isBusy);
          await cleanupWidget(tester);
        }
      },
    );
  }

  testWidgets(
    'covering Result cancels and drains optional preview and does not schedule while hidden',
    (tester) async {
      await tester.runAsync(() => prepare());
      try {
        runtime.release = Completer<void>();
        final nav = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            home: ResultView(controller: c),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await _until(tester, () => runtime.entered.isCompleted);
        unawaited(
          nav.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Covered')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _until(tester, () => runtime.cancels > 0);
        expect(f.session.isBusy, isTrue);
        runtime.release!.complete();
        await _until(tester, () => !f.session.isBusy);
        await tester.pump(const Duration(seconds: 1));
        expect(runtime.calls, 1);
        expect(runtime.clears, 1);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _until(tester, () => !f.session.isBusy);
        await cleanupWidget(tester);
      }
    },
  );

  testWidgets(
    'background cancels and drains optional Result frame without new hidden work',
    (tester) async {
      await tester.runAsync(() => prepare());
      try {
        runtime.release = Completer<void>();
        await tester.pumpWidget(MaterialApp(home: ResultView(controller: c)));
        await tester.pump(const Duration(milliseconds: 300));
        await _until(tester, () => runtime.entered.isCompleted);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        await _until(tester, () => runtime.cancels > 0);
        expect(f.session.isBusy, isTrue);
        runtime.release!.complete();
        await _until(tester, () => !f.session.isBusy);
        await tester.pump(const Duration(seconds: 1));
        expect(runtime.calls, 1);
        expect(find.byType(Image), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _until(tester, () => !f.session.isBusy);
        await cleanupWidget(tester);
      }
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '$platform regular phone keeps Files and Share on the same row',
      (tester) async {
        await tester.runAsync(() => prepare());
        try {
          await tester.runAsync(
            () =>
                ResultThumbnailStore(f.root)
                    .write(c.artifact!.resultSha256, thumbnailImage()),
          );
          tester.view.physicalSize = const Size(393, 1000);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: ResultView(controller: c),
            ),
          );
          await tester.scrollUntilVisible(find.text('Save to Files'), 200);
          await tester.pump();
          final files = tester.getRect(
            find.widgetWithText(OutlinedButton, 'Save to Files'),
          );
          final share = tester.getRect(
            find.widgetWithText(OutlinedButton, 'Share'),
          );
          expect(files.center.dy, share.center.dy);
          expect(files.right, lessThan(share.left));
          expect(files.width, greaterThanOrEqualTo(162));
          expect(f.platform.chooseCount, 0);
          expect(f.platform.writeCount, 0);
          expect(f.platform.shareCount, 0);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await _until(tester, () => !f.session.isBusy);
          await cleanupWidget(tester);
        }
      },
    );

    testWidgets(
      '$platform Files save target is reviewed and canceled without any provider action, dark 200% text',
      (tester) async {
        await tester.runAsync(() => prepare());
        try {
          tester.view.physicalSize = const Size(320, 760);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform, brightness: Brightness.dark),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: ResultView(controller: c),
            ),
          );
          await tester.scrollUntilVisible(find.text('Save to Files'), 200);
          await tester.pump();
          final files = tester.getRect(
            find.widgetWithText(OutlinedButton, 'Save to Files'),
          );
          final share = tester.getRect(
            find.widgetWithText(OutlinedButton, 'Share'),
          );
          expect(share.top, greaterThanOrEqualTo(files.bottom));
          const target = 'Save to Files';
          await tester.scrollUntilVisible(find.text(target), 200);
          await tester.ensureVisible(find.text(target));
          await tester.pumpAndSettle();
          await _until(tester, () => !c.actionsBlocked);
          await tester.pump();
          await tester.tap(find.text(target));
          await _until(
            tester,
            () => find.byType(AlertDialog).evaluate().isNotEmpty,
          );
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text(target),
            ),
            findsOneWidget,
          );
          expect(f.platform.chooseCount, 0);
          expect(f.platform.writeCount, 0);
          expect(
            find.byType(DropdownButtonFormField<SaveTarget>),
            findsNothing,
          );
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(f.platform.chooseCount, 0);
          expect(f.platform.writeCount, 0);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        } finally {
          await tester.pumpWidget(const SizedBox());
          await _until(tester, () => !f.session.isBusy);
          await cleanupWidget(tester);
        }
      },
    );
  }

  testWidgets(
    'Photos direct action uses existing journal only after explicit name confirmation',
    (tester) async {
      await tester.runAsync(() => prepare());
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: ResultView(controller: c),
          ),
        );
        await tester.scrollUntilVisible(find.text('Save to Photos'), 180);
        await tester.ensureVisible(find.text('Save to Photos'));
        await tester.pumpAndSettle();
        await _until(tester, () => !c.actionsBlocked);
        await tester.pump();
        await tester.tap(find.text('Save to Photos'));
        expect(find.byType(AlertDialog), findsNothing);
        await _until(tester, () => f.platform.writeCount == 1 && !c.busy);
        await tester.pumpAndSettle();
        expect(f.platform.chosenTarget, SaveTarget.library);
        expect(f.platform.writeCount, 1);
        expect(c.job!.exportTarget, SaveTarget.library);
        expect(c.job!.exportAttemptId, isNotNull);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _until(tester, () => !f.session.isBusy);
        await cleanupWidget(tester);
      }
    },
  );

  testWidgets(
    'Pro preset saves verified immutable receipt request and never starts work or exports',
    (tester) async {
      await tester.runAsync(() => prepare(pro: true));
      try {
        final request = c.artifact!.request;
        final jobs = f.session.jobs.records.length,
            imports = f.input.acquireCount,
            encodes = f.engine.videoCount;
        await tester.pumpWidget(MaterialApp(home: ResultView(controller: c)));
        await tester.scrollUntilVisible(find.text('Save as preset'), 200);
        await tester.ensureVisible(find.text('Save as preset'));
        await tester.pumpAndSettle();
        await _until(tester, () => !c.actionsBlocked);
        await tester.pump();
        await tester.tap(find.text('Save as preset'));
        await _until(
          tester,
          () => find.byType(AlertDialog).evaluate().isNotEmpty,
        );
        await tester.enterText(
          find.byType(TextFormField),
          'From verified result',
        );
        await tester.tap(find.text('Save').last);
        await _until(
          tester,
          () =>
              find.byType(AlertDialog).evaluate().isEmpty &&
              f.session.presetStore.catalogFile.existsSync(),
        );
        final catalog = await tester.runAsync(
          () => f.session.presetStore.load(),
        );
        expect(catalog!.presets.single.name, 'From verified result');
        expect(
          catalog.presets.single.request.edits.toJson(),
          JobRequest.fromJson(request).edits.toJson(),
        );
        expect(
          catalog.presets.single.request.videoSettings!.frameRate,
          JobRequest.fromJson(request).videoSettings!.frameRate,
        );
        expect(
          catalog.presets.single.request.videoSettings!.videoBitrate,
          JobRequest.fromJson(request).videoSettings!.videoBitrate,
        );
        expect(catalog.presets.single.request.videoSettings!.encoder, isNull);
        expect(f.session.jobs.records.length, jobs);
        expect(f.input.acquireCount, imports);
        expect(f.engine.videoCount, encodes);
        expect(f.platform.chooseCount, 0);
        expect(f.platform.shareCount, 0);
        await tester.pageBack();
        await _until(tester, () => !c.busy);
        await tester.pumpWidget(const SizedBox());
      } finally {
        await tester.pumpWidget(const SizedBox());
        await _until(tester, () => !f.session.isBusy);
        await cleanupWidget(tester);
      }
    },
  );

  test('free policy rejects a retained preset callback without blocking verified result opening', () async {
    await prepare();
    try {
      var shown = false;
      await c.reviewSettings((_, _) async => shown = true);
      expect(shown, isFalse);
      expect(await f.session.presetStore.catalogFile.exists(), isFalse);
      await c.open();
      expect(f.platform.openCount, 1);
      expect(c.artifact, isNotNull);
    } finally {
      await cleanup();
    }
  });
}
