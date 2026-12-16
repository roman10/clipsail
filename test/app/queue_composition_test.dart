import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/queue/queue_page.dart';
import 'package:video_converter/features/results/batch_results_page.dart';
import 'package:video_converter/features/results/result_page.dart';
import 'package:video_converter/features/results/media_inspector_page.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';

class _Prepared {
  _Prepared(
    this.fixture,
    this.done,
    this.other,
    this.waiting,
    this.failed,
    this.removed,
  );
  final SessionFixture fixture;
  final JobRecord done, other, failed, removed;
  final List<JobRecord> waiting;
}

/// Keep the held engine's completers and start/drain futures in the real I/O
/// zone, as the existing queue widget tests do. Widget assertions stay pumped.
class _HeldQueue {
  Completer<void>? _release;
  bool _started = false, _finished = false;
  Object? _error;

  Future<void> start(
    WidgetTester tester,
    SessionFixture f, {
    bool cancelReleases = false,
  }) async {
    await tester.runAsync(() async {
      final entered = Completer<void>();
      final release = _release = Completer<void>();
      f.engine.onVideo = (input, directory, settings) async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
        return f.engine.publishVideo(input, directory, settings);
      };
      if (cancelReleases) {
        f.engine.onCancel = () {
          if (!release.isCompleted) {
            release.completeError(const MediaFailure(MediaError.canceled));
          }
        };
      }
      _started = true;
      f.session.startQueue().then<void>(
        (_) {
          _finished = true;
        },
        onError: (Object error, StackTrace _) {
          _error = error;
          _finished = true;
        },
      );
      await entered.future.timeout(const Duration(seconds: 5));
      // onStage publishes processing in memory before its queued atomic save
      // finishes. Freeze the durable baseline only after that real publication;
      // otherwise enumeration can race the legitimate .json.tmp rename.
      final active = f.session.jobs.records.singleWhere((job) => job.isActive);
      final temporary = File('${f.root.path}/jobs/${active.id}.json.tmp');
      final clock = Stopwatch()..start();
      while (true) {
        final committed = await f.session.jobs.store.load(active.id);
        if (committed.state == JobState.processing &&
            !await temporary.exists()) {
          break;
        }
        if (clock.elapsed >= const Duration(seconds: 5)) {
          fail('Held Queue processing state did not finish its atomic save');
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
  }

  Future<void> finish(WidgetTester tester) async {
    if (!_started) return;
    await tester.runAsync(() async {
      if (!_release!.isCompleted) _release!.complete();
    });
    // Mid-flight UI mutations use the widget zone. Drain with bounded frames
    // and real I/O rather than blocking their completion inside runAsync.
    await _wait(tester, () => _finished);
    _started = false;
    if (_error != null) throw StateError('Held queue failed: $_error');
  }
}

Future<_Prepared> _prepare() async {
  final f = await SessionFixture.create(
    features: const FeaturePolicy(internalProEnabled: true),
    availableBytes: () async => 1 << 40,
  );
  f.input.displayName = 'Queue-source.mp4';
  await f.session.acquire(InputKind.files);
  final plan = ConversionPlan.mp4(
    source: f.session.source!,
    capabilities: await f.engine.initialize(),
    encoder: VideoEncoder.mediaCodec,
  );
  await f.session.convertVideo(plan);
  final done = f.session.currentJob!;
  await f.session.resultNames.rename(
    jobId: done.id,
    resultSha256: done.resultSha256!,
    reviewedName: 'Queue-done.mp4',
    extension: 'mp4',
    expectedRevision: null,
  );
  await f.session.convertVideo(plan);
  final other = f.session.currentJob!;
  await f.session.resultNames.rename(
    jobId: other.id,
    resultSha256: other.resultSha256!,
    reviewedName: 'Other-Library.mp4',
    extension: 'mp4',
    expectedRevision: null,
  );
  Future<JobRecord> ready() => f.session.jobs.store.create(
    f.session.source!.input.file,
    const JobRequest.video(VideoSettings(encoder: VideoEncoder.mediaCodec)),
  );
  final waiting = [await ready(), await ready(), await ready()];
  final failed = await ready(), removed = await ready();
  await f.session.jobs.store.save(
    failed.update(state: JobState.failed, error: MediaError.validationFailed),
  );
  await f.session.jobs.initialize();
  await f.session.queue.store.save(
    QueueRecord(
      id: 'composition',
      members: [
        QueueMember(jobId: done.id, state: QueueMemberState.completed),
        for (final job in waiting) QueueMember(jobId: job.id),
        QueueMember(jobId: failed.id, state: QueueMemberState.failed),
        QueueMember(jobId: removed.id, state: QueueMemberState.removed),
      ],
    ),
    expectedRevision: null,
  );
  await f.session.queue.initialize();
  return _Prepared(f, done, other, waiting, failed, removed);
}

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var frame = 0; frame < 300; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail('Queue presentation did not settle');
}

Future<void> _mount(
  WidgetTester tester,
  _Prepared p,
  TargetPlatform platform, {
  bool largeText = false,
}) async {
  tester.view.physicalSize = largeText
      ? const Size(320, 640)
      : const Size(800, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(largeText ? 2 : 1)),
        child: child!,
      ),
      home: QueuePage(session: p.fixture.session),
    ),
  );
  if (p.fixture.session.queue.isRunning) {
    await _wait(
      tester,
      () => p.fixture.session.jobs.records.any(
        (job) => job.state == JobState.processing,
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
  } else {
    await tester.pumpAndSettle();
  }
}

Finder _row(String id) => find.byKey(ValueKey('queue-member-$id'));
Finder _action(String id, String label) => find.descendant(
  of: _row(id),
  matching: find.widgetWithText(TextButton, label),
);

/// Long-presses a row and picks one of its menu entries.
Future<void> _menu(WidgetTester tester, String id, String label) async {
  await tester.longPress(_row(id));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
}

Finder _removeButton(String id) =>
    find.descendant(of: _row(id), matching: find.byIcon(Icons.close));
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final page = find.byType(BatchResultsPage).evaluate().isNotEmpty
      ? find.byType(BatchResultsPage)
      : find.byType(QueuePage);
  final vertical = find.descendant(
    of: page,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable &&
          (widget.axisDirection == AxisDirection.down ||
              widget.axisDirection == AxisDirection.up),
    ),
  );
  await tester.scrollUntilVisible(
    finder,
    180,
    scrollable: vertical,
    maxScrolls: 60,
  );
  await tester.ensureVisible(finder);
  await tester.pump();
}

Future<Map<String, String>> _durable(SessionFixture f) async {
  final files = await f.root
      .list(recursive: true, followLinks: false)
      .where((entity) => entity is File)
      .cast<File>()
      .toList();
  return {
    for (final file in files)
      file.path.substring(f.root.path.length): await fileSha256(file),
  };
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform waiting/attention/done/removed compose truthfully and Save done reviews only this queue',
      (tester) async {
        final p = (await tester.runAsync(_prepare))!;
        final f = p.fixture;
        try {
          await _mount(tester, p, platform);
          expect(find.text('Now'), findsNothing);
          for (final label in ['Up next', 'Needs attention', 'Done']) {
            expect(find.text(label), findsOneWidget);
          }
          // Removed members collapse to one line until the user asks.
          expect(find.text('1 removed'), findsOneWidget);
          expect(find.text('Removed'), findsNothing);
          expect(
            find.byKey(ValueKey('queue-member-${p.removed.id}')),
            findsNothing,
          );
          expect(find.text('0 processing'), findsNothing);
          await tester.tap(find.text('Show'));
          await tester.pump();
          expect(
            find.byKey(ValueKey('queue-member-${p.removed.id}')),
            findsOneWidget,
          );
          await tester.tap(find.text('Hide'));
          await tester.pump();
          expect(
            tester.getTopLeft(find.text('Up next')).dy,
            lessThan(tester.getTopLeft(find.text('Needs attention')).dy),
          );
          expect(
            tester.getTopLeft(find.text('Needs attention')).dy,
            lessThan(tester.getTopLeft(find.text('Done')).dy),
          );
          expect(find.text('Continue · 3 left'), findsOneWidget);
          expect(find.textContaining('Paused ·'), findsOneWidget);
          expect(find.text('1 done'), findsOneWidget);
          expect(find.text('3 waiting'), findsOneWidget);
          expect(f.engine.videoCount, 2);
          await tester.tap(_action(p.failed.id, 'Retry'));
          await _wait(
            tester,
            () =>
                f.session.queue.record!.members
                    .singleWhere((m) => m.jobId == p.failed.id)
                    .state ==
                QueueMemberState.waiting,
          );
          expect(
            f.engine.videoCount,
            2,
          ); // Retry queues a reviewed attempt; it never starts it.
          await tester.tap(find.widgetWithText(FilledButton, 'Save 1 result'));
          await _wait(
            tester,
            () =>
                !f.session.isBusy &&
                find.byType(CheckboxListTile).evaluate().isNotEmpty,
          );
          await tester.pumpAndSettle();
          expect(find.byType(BatchResultsPage), findsOneWidget);
          final rows = tester
              .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
              .toList();
          expect(rows, hasLength(1));
          expect(rows.single.value, isTrue);
          expect(find.text('Queue-done.mp4'), findsOneWidget);
          expect(find.text('Other-Library.mp4'), findsNothing);
          expect(find.text('1 selected · 4 bytes'), findsOneWidget);
          expect(f.platform.chooseCount, 0);
          expect(f.platform.writeCount, 0);
          expect(f.engine.videoCount, 2);
          expect(f.session.jobs.records, hasLength(7));
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await disposeWidgetSession(tester, f);
        }
      },
    );

    for (final hidden in [false, true]) {
      testWidgets(
        '$platform ${hidden ? 'Library-hidden' : 'visible'} completed result and Details remain readable during another Queue encode',
        (tester) async {
          final p = (await tester.runAsync(_prepare))!;
          final f = p.fixture;
          final held = _HeldQueue();
          try {
            if (hidden) {
              await tester.runAsync(
                () => f.session.jobs.setHistoryRemoved(p.done.id, true),
              );
            }
            await held.start(tester, f);
            await _mount(tester, p, platform);
            final before = await tester.runAsync(() => _durable(f));
            final queue = f.session.queue.record!.toJson();
            final active = f.session.jobs.records
                .singleWhere((job) => job.isActive)
                .id;
            final probes = f.engine.probeCount;
            final view = _row(p.done.id);
            await _reveal(tester, view);
            await tester.tap(view);
            await _wait(
              tester,
              () =>
                  find.byType(ResultView).evaluate().isNotEmpty &&
                  tester
                      .widget<ResultView>(find.byType(ResultView))
                      .controller
                      .hasLoaded,
            );
            await tester.pump(const Duration(milliseconds: 500));
            final controller = tester
                .widget<ResultView>(find.byType(ResultView))
                .controller;
            expect(controller.error, isNull);
            expect(controller.artifact!.resultSha256, p.done.resultSha256);
            expect(find.text('Queue-done.mp4'), findsOneWidget);
            expect(controller.actionsBlocked, isTrue);
            expect(controller.navigationBlocked, isFalse);
            for (final label in ['Save to Files', 'Share']) {
              final button = find.widgetWithText(FilledButton, label);
              expect(tester.widget<FilledButton>(button).onPressed, isNull);
            }
            expect(
              tester
                  .widget<IconButton>(
                    find.widgetWithIcon(IconButton, Icons.edit_outlined),
                  )
                  .onPressed,
              isNull,
            );
            expect(
              tester
                  .widget<InkWell>(find.byKey(const Key('result-open')))
                  .onTap,
              isNull,
            );
            expect(
              tester
                  .widget<FilledButton>(
                    find.widgetWithText(
                      FilledButton,
                      platform == TargetPlatform.iOS
                          ? 'Save to Photos'
                          : 'Save to Gallery',
                    ),
                  )
                  .onPressed,
              isNull,
            );
            expect(
              tester
                  .widget<ListTile>(
                    find.widgetWithText(ListTile, 'Save as preset'),
                  )
                  .onTap,
              isNull,
            );
            final details = find.widgetWithText(ListTile, 'Media details');
            await tester.ensureVisible(details);
            await tester.tap(details);
            await _wait(
              tester,
              () =>
                  find.byType(MediaInspectorPage).evaluate().isNotEmpty &&
                  !tester
                      .widget<MediaInspectorView>(
                        find.byType(MediaInspectorView),
                      )
                      .controller
                      .loading &&
                  tester
                          .widget<MediaInspectorView>(
                            find.byType(MediaInspectorView),
                          )
                          .controller
                          .originalState
                          .name ==
                      'busy',
            );
            expect(find.text('Output'), findsOneWidget);
            expect(find.text('Size: 4 bytes'), findsOneWidget);
            expect(
              find.textContaining('Original details are waiting.'),
              findsOneWidget,
            );
            expect(f.engine.probeCount, probes);
            Navigator.of(tester.element(find.byType(MediaInspectorPage))).pop();
            await _wait(
              tester,
              () => find.byType(MediaInspectorPage).evaluate().isEmpty,
            );
            await tester.pump(const Duration(milliseconds: 500));
            if (platform == TargetPlatform.iOS) {
              await tester.tap(find.widgetWithText(TextButton, 'Done'));
            } else {
              final back = find.widgetWithText(ListTile, 'Back to queue');
              await tester.ensureVisible(back);
              await tester.tap(back);
            }
            await _wait(
              tester,
              () => find.byType(ResultView).evaluate().isEmpty,
            );
            await tester.pump(const Duration(milliseconds: 500));
            expect(find.byType(QueuePage), findsOneWidget);
            expect(f.session.queue.isRunning, isTrue);
            expect(
              f.session.jobs.records.singleWhere((job) => job.isActive).id,
              active,
            );
            expect(f.session.queue.record!.toJson(), queue);
            expect(await tester.runAsync(() => _durable(f)), before);
            expect(f.engine.videoCount, 3);
            expect(f.engine.probeCount, probes);
            expect(f.platform.openCount, 0);
            expect(f.platform.chooseCount, 0);
            expect(f.platform.writeCount, 0);
            expect(f.platform.shareCount, 0);
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox());
            await held.finish(tester);
            await disposeWidgetSession(tester, f);
          }
        },
      );
    }

    testWidgets(
      '$platform captured Queue View result rejects a newly acquired tools owner',
      (tester) async {
        final p = (await tester.runAsync(_prepare))!;
        final f = p.fixture;
        final release = Completer<void>();
        Future<void>? owner;
        try {
          await _mount(tester, p, platform);
          final view = _row(p.done.id);
          await _reveal(tester, view);
          final callback = tester
              .widget<InkWell>(
                find.descendant(of: view, matching: find.byType(InkWell)),
              )
              .onTap!;
          owner = f.session.withAppTools(() => release.future);
          callback();
          await tester.pump();
          expect(find.byType(ResultPage), findsNothing);
          expect(f.engine.videoCount, 2);
          expect(f.platform.openCount, 0);
          expect(f.platform.chooseCount, 0);
        } finally {
          if (!release.isCompleted) release.complete();
          await owner;
          await tester.pumpWidget(const SizedBox());
          await disposeWidgetSession(tester, f);
        }
      },
    );

    testWidgets(
      '$platform Now uses actual named progress while stop/reorder/remove preserve sequential waiting work',
      (tester) async {
        final p = (await tester.runAsync(_prepare))!;
        final f = p.fixture;
        final held = _HeldQueue();
        try {
          await held.start(tester, f);
          await _mount(tester, p, platform);
          expect(find.text('Now'), findsOneWidget);
          expect(find.text('Up next'), findsOneWidget);
          expect(find.text('Done'), findsOneWidget);
          expect(find.text('Converting'), findsOneWidget);
          expect(find.text('File checked'), findsOneWidget);
          expect(find.text('Checking the result plays'), findsOneWidget);
          expect(find.text('50%'), findsOneWidget);
          // The processing policy lives in the page banner, not the card.
          expect(find.textContaining('Keep this app open'), findsOneWidget);
          expect(find.textContaining('File '), findsWidgets);
          expect(find.text('Pause after this file'), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'Save 1 result'),
                )
                .onPressed,
            isNull,
          );
          await tester.tap(find.text('Pause after this file'));
          await _wait(tester, () => f.session.queue.record!.stopAfterCurrent);
          expect(find.text('Pausing after this file'), findsOneWidget);
          // The toggle turns the pause off again, then on for the rest.
          await tester.tap(find.text('Pausing after this file'));
          await _wait(tester, () => !f.session.queue.record!.stopAfterCurrent);
          expect(find.text('Pause after this file'), findsOneWidget);
          await tester.tap(find.text('Pause after this file'));
          await _wait(tester, () => f.session.queue.record!.stopAfterCurrent);
          await _menu(tester, p.waiting.last.id, 'Move earlier');
          await _wait(
            tester,
            () =>
                f.session.queue.record!.members
                    .where((m) => m.state == QueueMemberState.waiting)
                    .first
                    .jobId ==
                p.waiting.last.id,
          );
          await tester.tap(_removeButton(p.waiting[1].id));
          await _wait(
            tester,
            () =>
                f.session.queue.record!.members
                    .singleWhere((m) => m.jobId == p.waiting[1].id)
                    .state ==
                QueueMemberState.removed,
          );
          expect(f.engine.videoCount, 3);
          await held.finish(tester);
          await _wait(
            tester,
            () =>
                find.text('Now').evaluate().isEmpty &&
                find.text('Continue · 1 left').evaluate().isNotEmpty,
          );
          expect(find.text('Now'), findsNothing);
          expect(find.text('Continue · 1 left'), findsOneWidget);
          expect(f.session.queue.record!.count(QueueMemberState.waiting), 1);
          expect(f.session.queue.record!.count(QueueMemberState.completed), 2);
          expect(
            f.engine.videoCount,
            3,
          ); // No next admission after stop-after-current.
          expect(f.platform.chooseCount, 0);
          expect(tester.takeException(), isNull);
        } finally {
          await held.finish(tester);
          await tester.pumpWidget(const SizedBox());
          await disposeWidgetSession(tester, f);
        }
      },
    );

    testWidgets(
      '$platform 320x640/200% Save done scrolls to verified selection and never preselects corrupt output',
      (tester) async {
        final p = (await tester.runAsync(_prepare))!;
        final f = p.fixture;
        final semantics = tester.ensureSemantics();
        try {
          await tester.runAsync(
            () =>
                f.session.jobs.store.file(p.done.resultPath!).writeAsBytes([9]),
          );
          await _mount(tester, p, platform, largeText: true);
          final save = find.widgetWithText(FilledButton, 'Save 1 result');
          await _reveal(tester, save);
          expect(tester.getSize(save).height, greaterThanOrEqualTo(48));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(
            tester,
            meetsGuideline(
              platform == TargetPlatform.iOS
                  ? iOSTapTargetGuideline
                  : androidTapTargetGuideline,
            ),
          );
          await tester.tap(save);
          await _wait(
            tester,
            () =>
                !f.session.isBusy &&
                find.byType(LinearProgressIndicator).evaluate().isEmpty,
          );
          await _reveal(tester, find.text('0 selected · 0 bytes'));
          await _reveal(tester, find.text('Unavailable result'));
          final row = tester.widget<CheckboxListTile>(
            find.byType(CheckboxListTile),
          );
          expect(row.value, isFalse);
          expect(row.onChanged, isNull);
          await _reveal(
            tester,
            find.widgetWithText(FilledButton, 'Save selected copies'),
          );
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'Save selected copies'),
                )
                .onPressed,
            isNull,
          );
          expect(f.platform.chooseCount, 0);
          expect(f.engine.videoCount, 2);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
          await tester.pumpWidget(const SizedBox());
          await disposeWidgetSession(tester, f);
        }
      },
    );
  }

  testWidgets(
    'Now Cancel this file retains the queue member cancellation path and completed results',
    (tester) async {
      final p = (await tester.runAsync(_prepare))!;
      final f = p.fixture;
      final held = _HeldQueue();
      try {
        final original = (await tester.runAsync(
          () => f.session.jobs.store.file(p.done.resultPath!).readAsBytes(),
        ))!;
        await held.start(tester, f, cancelReleases: true);
        await tester.runAsync(() => f.session.queue.setStopAfterCurrent(true));
        await _mount(tester, p, TargetPlatform.iOS);
        await tester.tap(find.byTooltip('Cancel this file'));
        await _wait(tester, () => !f.session.isBusy);
        await held.finish(tester);
        expect(find.text('Cancel this conversion?'), findsNothing);
        expect(
          f.session.queue.record!.members
              .singleWhere((m) => m.jobId == p.waiting.first.id)
              .state,
          QueueMemberState.canceled,
        );
        expect(f.session.queue.record!.count(QueueMemberState.waiting), 2);
        expect(f.engine.cancelCount, 1);
        expect(f.engine.videoCount, 3);
        expect(
          await tester.runAsync(
            () => f.session.jobs.store.file(p.done.resultPath!).readAsBytes(),
          ),
          original,
        );
        expect(f.platform.chooseCount, 0);
      } finally {
        await held.finish(tester);
        await tester.pumpWidget(const SizedBox());
        await disposeWidgetSession(tester, f);
      }
    },
  );

  testWidgets(
    'captured Save done callback rechecks a new owner before opening result review',
    (tester) async {
      final p = (await tester.runAsync(_prepare))!;
      final f = p.fixture;
      final release = Completer<void>();
      Future<void>? owner;
      try {
        await _mount(tester, p, TargetPlatform.iOS);
        final callback = tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save 1 result'),
            )
            .onPressed!;
        owner = f.session.withAppTools(() => release.future);
        expect(f.session.isBusy, isTrue);
        callback(); // No intervening frame can refresh the captured button.
        await tester.pump();
        expect(find.byType(BatchResultsPage), findsNothing);
        expect(f.platform.chooseCount, 0);
        release.complete();
        await owner;
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Save 1 result'));
        await _wait(
          tester,
          () =>
              !f.session.isBusy &&
              find.byType(CheckboxListTile).evaluate().isNotEmpty,
        );
        expect(find.byType(BatchResultsPage), findsOneWidget);
      } finally {
        if (!release.isCompleted) release.complete();
        if (owner != null) await owner;
        await tester.pumpWidget(const SizedBox());
        await disposeWidgetSession(tester, f);
      }
    },
  );
}
