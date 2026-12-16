import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/queue/queue_page.dart';
import 'package:video_converter/features/queue/queue_row.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';

class _Queue {
  _Queue(this.fixture, this.waiting, this.failed, this.removed);
  final SessionFixture fixture;
  final List<String> waiting;
  final String failed, removed;
}

Future<_Queue> _prepare() async {
  final f = await SessionFixture.create(
    features: const FeaturePolicy(internalProEnabled: true),
    availableBytes: () async => 1 << 40,
  );
  f.input.displayName = 'Waiting-source.mp4';
  await f.session.acquire(InputKind.files);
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
      id: 'waiting-drag',
      members: [
        QueueMember(jobId: failed.id, state: QueueMemberState.failed),
        for (final job in waiting) QueueMember(jobId: job.id),
        QueueMember(jobId: removed.id, state: QueueMemberState.removed),
      ],
    ),
    expectedRevision: null,
  );
  await f.session.queue.initialize();
  return _Queue(f, waiting.map((j) => j.id).toList(), failed.id, removed.id);
}

List<String> _waiting(_Queue p) => p.fixture.session.queue.record!.members
    .where((m) => m.state == QueueMemberState.waiting)
    .map((m) => m.jobId)
    .toList();
Finder _row(String id) => find.byKey(ValueKey('queue-member-$id'));
Finder _handle(String id) => find.byKey(ValueKey('queue-drag-$id'));
Finder _earlier(String id) =>
    find.widgetWithText(PopupMenuItem<QueueRowAction>, 'Move earlier');
Future<void> _openMenu(WidgetTester tester, String id) async {
  await tester.longPress(_row(id));
  await tester.pumpAndSettle();
}

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 300; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail('Waiting queue mutation did not settle');
}

Future<void> _mount(
  WidgetTester tester,
  _Queue p,
  TargetPlatform platform, {
  bool narrow = false,
}) async {
  tester.view.physicalSize = narrow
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
            .copyWith(textScaler: TextScaler.linear(narrow ? 2 : 1)),
        child: child!,
      ),
      home: QueuePage(session: p.fixture.session),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _drag(WidgetTester tester, String from, String to) async {
  final start = tester.getCenter(_handle(from));
  final originalTop = tester.getTopLeft(_row(from)).dy;
  final targetY = tester.getBottomLeft(_row(to)).dy + 12;
  final gesture = await tester.startGesture(start);
  // Match the pinned SDK's physical reorder tests: let pointer-down settle,
  // then cross touch slop before carrying the proxy to the destination.
  await tester.pump(kPressTimeout);
  await gesture.moveBy(const Offset(0, 32));
  await tester.pump();
  // The winning move starts the recognizer at its initial position. A later
  // pointer event must update the acquired proxy before release.
  await gesture.moveBy(const Offset(0, 4));
  await tester.pump(const Duration(milliseconds: 100));
  expect(
    tester.getTopLeft(_row(from)).dy,
    greaterThan(originalTop + 20),
    reason: 'The handle must acquire a real moving reorder proxy',
  );
  for (var step = 1; step <= 5; step++) {
    await gesture.moveTo(
      Offset(start.dx, start.dy + 36 + (targetY - start.dy - 36) * step / 5),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
  await tester.pump(const Duration(milliseconds: 300));
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _durable(
  WidgetTester tester,
  _Queue p,
  List<String> expected,
) async {
  await _wait(tester, () => _waiting(p).join(',') == expected.join(','));
  final stored = await tester.runAsync(p.fixture.session.queue.store.load);
  expect(
    stored!.members
        .where((m) => m.state == QueueMemberState.waiting)
        .map((m) => m.jobId),
    expected,
  );
}

Future<void> _dispose(WidgetTester tester, _Queue p) async {
  await tester.pumpWidget(const SizedBox());
  await disposeWidgetSession(tester, p.fixture);
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform physical waiting drag persists order and preserves other slots',
      (tester) async {
        final p = (await tester.runAsync(_prepare))!;
        try {
          await _mount(tester, p, platform);
          expect(find.byType(ReorderableDragStartListener), findsNWidgets(3));
          expect(_handle(p.failed), findsNothing);
          expect(_handle(p.removed), findsNothing);
          final before = p.fixture.session.queue.record!;
          await _drag(tester, p.waiting.first, p.waiting.last);
          await _durable(tester, p, [p.waiting[1], p.waiting[2], p.waiting[0]]);
          final after = p.fixture.session.queue.record!;
          expect(after.members.first.toJson(), before.members.first.toJson());
          expect(after.members.last.toJson(), before.members.last.toJson());
          expect(p.fixture.engine.videoCount, 0);
          expect(tester.takeException(), isNull);
        } finally {
          await _dispose(tester, p);
        }
      },
    );

    testWidgets(
      '$platform narrow 200 percent text retains accessible earlier action',
      (tester) async {
        final p = (await tester.runAsync(_prepare))!;
        try {
          await _mount(tester, p, platform, narrow: true);
          await tester.scrollUntilVisible(
            _row(p.waiting.last),
            180,
            scrollable: find.byType(Scrollable),
            maxScrolls: 60,
          );
          await tester.ensureVisible(_row(p.waiting.last));
          await tester.pump();
          expect(tester.getSize(_handle(p.waiting.last)), const Size(48, 48));
          final semantics = tester.widget<Semantics>(
            find
                .descendant(
                  of: _handle(p.waiting.last),
                  matching: find.byType(Semantics),
                )
                .first,
          );
          expect(
            semantics.properties.hint,
            contains('Move earlier and Move later'),
          );
          await _openMenu(tester, p.waiting.last);
          await tester.tap(_earlier(p.waiting.last));
          await _durable(tester, p, [p.waiting[0], p.waiting[2], p.waiting[1]]);
          expect(p.fixture.engine.videoCount, 0);
          expect(tester.takeException(), isNull);
        } finally {
          await _dispose(tester, p);
        }
      },
    );
  }

  testWidgets(
    'captured drop rejects a new owner and disables both reorder controls',
    (tester) async {
      final p = (await tester.runAsync(_prepare))!;
      final release = Completer<void>();
      Future<void>? owner;
      try {
        await _mount(tester, p, TargetPlatform.iOS);
        final drop = tester
            .widget<SliverReorderableList>(find.byType(SliverReorderableList))
            .onReorderItem!;
        final revision = p.fixture.session.queue.record!.revision;
        // A real foreign owner must enter: optional previews are busy-rejected
        // by withAppTools until explicitly stopped and fully drained.
        final previewDrain = p.fixture.session.stopLibraryThumbnail();
        await _wait(tester, () => !p.fixture.session.isBusy);
        await previewDrain;
        var ownerEntered = false;
        owner = p.fixture.session.withAppTools(() {
          ownerEntered = true;
          return release.future;
        });
        expect(ownerEntered, isTrue);
        expect(p.fixture.session.isBusy, isTrue);
        expect(p.fixture.session.hasPreemptibleThumbnail, isFalse);
        drop(0, 2);
        await tester.pump();
        expect(find.byType(SliverReorderableList), findsNothing);
        expect(
          tester
              .widget<ReorderableDragStartListener>(_handle(p.waiting[1]))
              .enabled,
          isFalse,
        );
        await _openMenu(tester, p.waiting[1]);
        expect(
          tester
              .widget<PopupMenuItem<QueueRowAction>>(_earlier(p.waiting[1]))
              .enabled,
          isFalse,
        );
        await tester.tapAt(const Offset(2, 2));
        await tester.pumpAndSettle();
        expect(p.fixture.session.queue.record!.revision, revision);
        release.complete();
        await owner;
        await tester.pump();
        expect(find.byType(SliverReorderableList), findsOneWidget);
      } finally {
        if (!release.isCompleted) release.complete();
        if (owner != null) await owner;
        await _dispose(tester, p);
      }
    },
  );

  testWidgets(
    'captured drop rejects changed waiting membership; overlapping writes do not race',
    (tester) async {
      final p = (await tester.runAsync(_prepare))!;
      try {
        await _mount(tester, p, TargetPlatform.android);
        final drop = tester
            .widget<SliverReorderableList>(find.byType(SliverReorderableList))
            .onReorderItem!;
        drop(0, 2);
        drop(2, 0); // Same-frame callback must not enqueue a second write.
        await _durable(tester, p, [p.waiting[1], p.waiting[2], p.waiting[0]]);
        final fresh = tester
            .widget<SliverReorderableList>(find.byType(SliverReorderableList))
            .onReorderItem!;
        await tester.runAsync(
          () => p.fixture.session.queue.removeWaiting(p.waiting[1]),
        );
        final revision = p.fixture.session.queue.record!.revision;
        fresh(0, 2);
        await tester.pump();
        expect(p.fixture.session.queue.record!.revision, revision);
        expect(_waiting(p), [p.waiting[2], p.waiting[0]]);
        expect(p.fixture.engine.videoCount, 0);
        expect(find.byType(SnackBar), findsNothing);
      } finally {
        await _dispose(tester, p);
      }
    },
  );

  testWidgets(
    'real drag while one file is active preserves active slot and durable waiting order',
    (tester) async {
      final p = (await tester.runAsync(_prepare))!;
      Completer<void>? release;
      bool finished = false;
      Object? error;
      try {
        await tester.runAsync(() async {
          final entered = Completer<void>();
          release = Completer<void>();
          p.fixture.engine.onVideo = (input, directory, settings) async {
            entered.complete();
            await release!.future;
            return p.fixture.engine.publishVideo(input, directory, settings);
          };
          p.fixture.session.startQueue().then<void>(
            (_) => finished = true,
            onError: (Object e, StackTrace _) {
              error = e;
              finished = true;
            },
          );
          await entered.future.timeout(const Duration(seconds: 5));
          await p.fixture.session.queue.setStopAfterCurrent(true);
        });
        await _mount(tester, p, TargetPlatform.iOS);
        final active = p.fixture.session.queue.record!.members.singleWhere(
          (m) => m.state == QueueMemberState.running,
        );
        expect(_handle(active.jobId), findsNothing);
        expect(find.byType(ReorderableDragStartListener), findsNWidgets(2));
        // Move the earlier waiting item down without touching the running slot.
        await _drag(tester, p.waiting[1], p.waiting[2]);
        await _durable(tester, p, [p.waiting[2], p.waiting[1]]);
        expect(
          p.fixture.session.queue.record!.members
              .singleWhere((m) => m.state == QueueMemberState.running)
              .toJson(),
          active.toJson(),
        );
        expect(p.fixture.engine.videoCount, 1);
        await tester.runAsync(() async {
          release!.complete();
        });
        await _wait(tester, () => finished);
        expect(error, isNull);
        expect(_waiting(p), [p.waiting[2], p.waiting[1]]);
        expect(p.fixture.engine.videoCount, 1);
      } finally {
        if (release != null && !release!.isCompleted) {
          await tester.runAsync(() async {
            release!.complete();
          });
        }
        if (release != null) await _wait(tester, () => finished);
        await _dispose(tester, p);
      }
    },
  );
}
