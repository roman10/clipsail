import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/library/library_page.dart';
import 'package:video_converter/features/library/library_row.dart';
import 'package:video_converter/features/results/batch_results_page.dart';
import 'package:video_converter/features/library/library_thumbnail_controller.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/media/result_thumbnail.dart';
import 'package:video_converter/storage/result_thumbnail_store.dart';

import '../result_thumbnail_test.dart' show ThumbnailRuntime;
import '../support/session_fixture.dart';
import '../support/thumbnail_image.dart';
import '../support/widget_thumbnail_drain.dart';

Future<void> _convert(SessionFixture f) async {
  await f.session.acquire(InputKind.files);
  await f.session.convertVideo(
    ConversionPlan.mp4(
      source: f.session.source!,
      capabilities: await f.engine.initialize(),
      encoder: VideoEncoder.mediaCodec,
    ),
  );
}

Future<Map<String, String>> _persistent(Directory root) async => {
  await for (final node in root.list(recursive: true, followLinks: false))
    if (node is File && !node.path.contains('/result-thumbnails-v1/'))
      node.path.substring(root.path.length): await fileSha256(node),
};

void main() {
  late SessionFixture f;
  late ThumbnailRuntime runtime;
  setUp(() async {
    runtime = ThumbnailRuntime();
    f = await SessionFixture.create(
      thumbnailGenerator: ResultThumbnailGenerator(runtime: runtime),
      availableBytes: () async => 1 << 40,
    );
    await _convert(f);
  });
  tearDown(() => f.dispose());

  test('receipt-bound cache hit performs no second native work and preserves durable bytes', () async {
    final before = await _persistent(f.root);
    final job = f.session.jobs.records.single;
    expect(await f.session.libraryThumbnail(job, () => true), thumbnailImage());
    runtime.arguments = null;
    expect(await f.session.libraryThumbnail(job, () => true), thumbnailImage());
    expect(runtime.arguments, isNull);
    expect(await _persistent(f.root), before);
    expect(f.session.isBusy, isFalse);
    expect(await ResultThumbnailStore(f.root).directory.list().length, 1);
  });

  test(
    'missing result invalidates cache without job recovery or original access',
    () async {
      final job = f.session.jobs.records.single;
      await f.session.libraryThumbnail(job, () => true);
      final recordFile = File('${f.root.path}/jobs/${job.id}.json');
      final before = await recordFile.readAsBytes();
      await f.session.jobs.store.file(job.resultPath!).delete();
      runtime.arguments = null;
      final probes = f.engine.probeCount;
      expect(await f.session.libraryThumbnail(job, () => true), isNull);
      expect(runtime.arguments, isNull);
      expect(await recordFile.readAsBytes(), before);
      expect(f.engine.probeCount, probes);
    },
  );

  test('changed receipt metadata cannot authorize a thumbnail', () async {
    final job = f.session.jobs.records.single;
    final result = f.session.jobs.store.file(job.resultPath!);
    final receipt = File('${result.parent.path}/artifact.json');
    final json =
        jsonDecode(await receipt.readAsString()) as Map<String, dynamic>;
    final actual = sampleVideo.toJson();
    (actual['format'] as Map<String, dynamic>)['duration'] = '8.0';
    json['actual'] = actual;
    await receipt.writeAsString(jsonEncode(json));
    expect(await f.session.libraryThumbnail(job, () => true), isNull);
    expect(runtime.arguments, isNull);
    expect(f.session.jobs.records.single.state, JobState.completed);
  });

  test(
    'changed result during native extraction cannot publish a cache entry',
    () async {
      final job = f.session.jobs.records.single;
      runtime.release = Completer<void>();
      final work = f.session.libraryThumbnail(job, () => true);
      await runtime.entered.future;
      await f.session.jobs.store.file(job.resultPath!).writeAsBytes([
        1,
        1,
        1,
        1,
      ]);
      runtime.release!.complete();
      expect(await work, isNull);
      expect(
        await ResultThumbnailStore(f.root).directory.list().isEmpty,
        isTrue,
      );
      expect(f.session.jobs.records.single.state, JobState.completed);
      expect(runtime.clears, 1);
    },
  );

  test(
    'another owner prevents work; stop holds owner through native completion',
    () async {
      final job = f.session.jobs.records.single;
      final other = Completer<void>();
      final held = f.session.withAppTools(() => other.future);
      expect(await f.session.libraryThumbnail(job, () => true), isNull);
      expect(runtime.arguments, isNull);
      other.complete();
      await held;
      runtime.release = Completer<void>();
      final work = f.session.libraryThumbnail(job, () => true);
      await runtime.entered.future;
      expect(f.session.isBusy, isTrue);
      expect(await f.session.libraryThumbnail(job, () => true), isNull);
      final acquisitions = f.input.acquireCount;
      await f.session.acquire(InputKind.files);
      expect(f.input.acquireCount, acquisitions);
      var stopped = false;
      final stop = f.session.stopLibraryThumbnail().then((_) => stopped = true);
      await Future<void>.delayed(Duration.zero);
      expect(stopped, isFalse);
      expect(f.session.isBusy, isTrue);
      runtime.release!.complete();
      expect(await work, isNull);
      await stop;
      expect(f.session.isBusy, isFalse);
      expect(runtime.clears, 1);
      expect(
        await ResultThumbnailStore(f.root).directory.list().isEmpty,
        isTrue,
      );
    },
  );

  test('hidden controller and background cancellation drain, then deleted rows show no image', () async {
    final job = f.session.jobs.records.single;
    final controller = LibraryThumbnailController(f.session);
    runtime.release = Completer<void>();
    controller.update([job], enabled: true);
    await runtime.entered.future;
    final stop = controller.stop();
    expect(f.session.isBusy, isTrue);
    runtime.release!.complete();
    await stop;
    expect(controller.image(job), isNull);
    expect(controller.image(job.update(state: JobState.deleted)), isNull);
    controller.dispose();
    expect(f.session.isBusy, isFalse);
  });

  test(
    'external stop prevents remaining queued frames from starting',
    () async {
      await _convert(f);
      final controller = LibraryThumbnailController(f.session);
      runtime.release = Completer<void>();
      controller.update(f.session.jobs.records, enabled: true);
      await runtime.entered.future;
      final stop = f.session.stopLibraryThumbnail();
      runtime.release!.complete();
      await stop;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(runtime.calls, 1);
      controller.dispose();
    },
  );

  test('known background state refuses new native thumbnail work', () async {
    final job = f.session.jobs.records.single;
    f.session.sampleLifecycleChanged(AppLifecycleState.paused);
    expect(await f.session.libraryThumbnail(job, () => true), isNull);
    expect(runtime.arguments, isNull);
    f.session.sampleLifecycleChanged(AppLifecycleState.resumed);
    expect(await f.session.libraryThumbnail(job, () => true), thumbnailImage());
  });

  test(
    'background and session disposal keep owner until runtime drains',
    () async {
      final job = f.session.jobs.records.single;
      runtime.release = Completer<void>();
      final work = f.session.libraryThumbnail(job, () => true);
      await runtime.entered.future;
      f.session.sampleLifecycleChanged(AppLifecycleState.paused);
      f.session.dispose();
      expect(runtime.clears, 0);
      runtime.release!.complete();
      expect(await work, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(runtime.clears, 1);
      await f.dispose(disposeSession: false);
      // The per-test disposer must not dispose this fixture again.
      f = await SessionFixture.create();
    },
  );

  for (final grid in [false, true]) {
    testWidgets(
      'scrolling a 35-result ${grid ? 'grid' : 'list'} Library advances the bounded thumbnail window',
      (tester) async {
        await tester.runAsync(() async {
          for (var i = 1; i < 35; i++) {
            await _convert(f);
          }
        });
        final newest = f.session.jobs.records.first;
        final oldest = f.session.jobs.records.last;
        Widget app(bool active) => MaterialApp(
          home: LibraryPage(
            session: f.session,
            active: active,
            onReload: () {},
            onOpen: (_) {},
            onSelectTask: (_) {},
            onAddMedia: (_) {},
          ),
        );
        LibraryRow row(JobRecord job) => tester.widget<LibraryRow>(
          find.ancestor(
            of: find.byKey(ValueKey('open-${job.id}')),
            matching: find.byType(LibraryRow),
          ),
        );
        Future<void> waitFor(JobRecord job) async {
          for (var i = 0; i < 1000 && row(job).thumbnail == null; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 1)),
            );
            await tester.pump(const Duration(milliseconds: 1));
          }
          expect(row(job).thumbnail, isNotNull);
        }

        await tester.pumpWidget(app(true));
        if (grid) await tester.tap(find.byTooltip('Grid view'));
        await tester.pump(const Duration(milliseconds: 300));
        await waitFor(newest);
        expect(row(oldest).thumbnail, isNull);
        await tester.ensureVisible(find.byKey(ValueKey('open-${oldest.id}')));
        await tester.pump(const Duration(milliseconds: 300));
        await waitFor(oldest);
        expect(row(newest).thumbnail, isNull);
        expect(
          find.byType(Image).evaluate().length,
          lessThanOrEqualTo(ResultThumbnailStore.maximumEntries),
        );
        await tester.pumpWidget(app(false));
        for (var i = 0; i < 1000 && f.session.isBusy; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(f.session.isBusy, isFalse);
        expect(find.byType(Image), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'grid renders a verified cached image, hiding Library removes it',
    (tester) async {
      final job = f.session.jobs.records.single;
      await tester.runAsync(
        () =>
            ResultThumbnailStore(f.root)
                .write(job.resultSha256!, thumbnailImage()),
      );
      Widget app(bool active) => MaterialApp(
        home: LibraryPage(
          session: f.session,
          active: active,
          onReload: () {},
          onOpen: (_) {},
          onSelectTask: (_) {},
          onAddMedia: (_) {},
        ),
      );
      await tester.pumpWidget(app(true));
      await tester.tap(find.byTooltip('Grid view'));
      await tester.pump(const Duration(milliseconds: 300));
      for (var i = 0; i < 1000 && find.byType(Image).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1)),
        );
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(find.byType(Image), findsOneWidget);
      expect(runtime.arguments, isNull);
      await tester.pumpWidget(app(false));
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'grid preview survives the manage menu and its actions, not a full page',
    (tester) async {
      final job = f.session.jobs.records.single;
      await tester.runAsync(
        () =>
            ResultThumbnailStore(f.root)
                .write(job.resultSha256!, thumbnailImage()),
      );
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: LibraryPage(
            session: f.session,
            onReload: () {},
            onOpen: (_) {},
            onSelectTask: (_) {},
            onAddMedia: (_) {},
          ),
        ),
      );
      await tester.tap(find.byTooltip('Grid view'));
      Future<void> settlePreview() async {
        await tester.pump(const Duration(milliseconds: 300));
        for (
          var i = 0;
          i < 1000 && find.byType(Image).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(find.byType(Image), findsOneWidget);
      }

      await settlePreview();
      final image = tester.widget<Image>(find.byType(Image)).image;

      // A popup route is not opaque: the preview must neither blink to the
      // type icon nor be regenerated when the menu opens or closes.
      await tester.tap(find.byKey(ValueKey('manage-${job.id}')));
      await tester.pumpAndSettle();
      expect(find.text('Remove from Library'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(tester.widget<Image>(find.byType(Image)).image, image);

      // Choosing an action pauses native work but keeps the cached preview.
      await tester.tap(find.byKey(ValueKey('manage-${job.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete app-owned result'));
      for (
        var i = 0;
        i < 500 && find.text('Keep result').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(find.text('Keep result'), findsOneWidget);
      await tester.tap(find.text('Keep result'));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(tester.widget<Image>(find.byType(Image)).image, image);

      // An opaque page still hides previews.
      navigator.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Cover Library')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image, skipOffstage: false), findsNothing);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      await settlePreview();

      expect(runtime.arguments, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await drainWidgetThumbnails(tester, f.session);
      expect(tester.takeException(), isNull);
    },
  );
  // Capture enabled controls before visibility changes: rebuilding disabled
  // controls alone cannot protect a deferred callback that already exists.
  for (final hiddenBy in ['route', 'tab']) {
    for (final action in ['open', 'remove', 'delete', 'select']) {
      testWidgets('hidden $hiddenBy refuses captured Library $action', (
        tester,
      ) async {
        final navigator = GlobalKey<NavigatorState>();
        var opens = 0;
        Widget app(bool active) => MaterialApp(
          navigatorKey: navigator,
          home: LibraryPage(
            session: f.session,
            active: active,
            onReload: () {},
            onOpen: (_) => opens++,
            onSelectTask: (_) {},
            onAddMedia: (_) {},
          ),
        );
        await tester.pumpWidget(app(true));
        final row = tester.widget<LibraryRow>(find.byType(LibraryRow));
        final select = tester
            .widget<IconButton>(
              find.byKey(const ValueKey('library-select-results')),
            )
            .onPressed!;
        final before = await tester.runAsync(() => _persistent(f.root));
        final calls = runtime.calls;
        if (hiddenBy == 'route') {
          navigator.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text('Cover Library')),
            ),
          );
          await tester.pumpAndSettle();
        } else {
          await tester.pumpWidget(app(false));
          await tester.pump();
        }
        switch (action) {
          case 'open':
            row.onOpen();
          case 'select':
            select();
          default:
            row.onAction(action);
        }
        var confirmationAppeared = false;
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          // Drain a red regression without authorizing a private mutation.
          for (final label in ['Keep entry', 'Keep result']) {
            final keep = find.text(label);
            if (keep.evaluate().isNotEmpty) {
              confirmationAppeared = true;
              await tester.tap(keep.last);
              await tester.pumpAndSettle();
            }
          }
        }
        expect(opens, 0);
        expect(confirmationAppeared, isFalse);
        expect(find.byType(BatchResultsPage), findsNothing);
        expect(runtime.calls, calls);
        expect(f.session.isBusy, isFalse);
        expect(f.platform.chooseCount, 0);
        expect(f.platform.writeCount, 0);
        expect(f.platform.shareCount, 0);
        expect(await tester.runAsync(() => _persistent(f.root)), before);
        if (hiddenBy == 'route') {
          expect(find.text('Cover Library'), findsOneWidget);
          navigator.currentState!.pop();
          await tester.pumpAndSettle();
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await drainWidgetThumbnails(tester, f.session);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final leaveDuringDrain in [true, false]) {
    testWidgets(
      leaveDuringDrain
          ? 'leaving Library during native thumbnail drain drops deferred action'
          : 'two Library callbacks waiting for one drain admit one removal',
      (tester) async {
        var opens = 0;
        Widget app(bool active) => MaterialApp(
          home: LibraryPage(
            session: f.session,
            active: active,
            onReload: () {},
            onOpen: (_) => opens++,
            onSelectTask: (_) {},
            onAddMedia: (_) {},
          ),
        );
        await tester.pumpWidget(app(true));
        final row = tester.widget<LibraryRow>(find.byType(LibraryRow));
        final before = await tester.runAsync(() => _persistent(f.root));
        runtime.release = Completer<void>();
        addTearDown(() async {
          if (!runtime.release!.isCompleted) runtime.release!.complete();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() => f.session.stopLibraryThumbnail());
        });
        await tester.tap(find.byTooltip('Grid view'));
        await tester.pump(const Duration(milliseconds: 300));
        for (var i = 0; i < 1000 && !runtime.entered.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(runtime.entered.isCompleted, isTrue);
        expect(f.session.isBusy, isTrue);
        row.onAction('remove');
        if (!leaveDuringDrain) row.onAction('remove');
        await tester.pump();
        expect(find.text('Remove entry from Library?'), findsNothing);
        expect(
          f.session.isBusy,
          isTrue,
        ); // Cancellation has not released owner.
        if (leaveDuringDrain) await tester.pumpWidget(app(false));
        runtime.release!.complete();
        var maxNotices = 0;
        for (var i = 0; i < 1000; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          final count = find
              .text('Removed from Library', skipOffstage: false)
              .evaluate()
              .length;
          if (count > maxNotices) maxNotices = count;
        }
        // Removal needs no confirmation, so the single admitted callback
        // removes the entry once after the drain; leaving drops it.
        expect(maxNotices, leaveDuringDrain ? 0 : 1);
        expect(
          f.session.jobs.records,
          leaveDuringDrain ? hasLength(1) : isEmpty,
        );
        expect(opens, 0);
        expect(runtime.calls, 1);
        expect(runtime.clears, 1);
        expect(f.session.isBusy, isFalse);
        expect(
          f.platform.chooseCount +
              f.platform.writeCount +
              f.platform.shareCount,
          0,
        );
        if (leaveDuringDrain) {
          expect(await tester.runAsync(() => _persistent(f.root)), before);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }
}
