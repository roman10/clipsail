import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_app.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';

// Observe work in the widget zone where its continuations were created. Awaiting
// that work from runAsync can strand fake-zone continuations during cleanup.
class _ObservedWork {
  _ObservedWork(Future<void> work) {
    unawaited(
      work.then<void>(
        (_) => completed = true,
        onError: (Object error, StackTrace stack) {
          failure = error;
          failureStack = stack;
          completed = true;
        },
      ),
    );
  }
  bool completed = false;
  Object? failure;
  StackTrace? failureStack;
}

Future<void> _pumpWork(
  WidgetTester tester,
  _ObservedWork work, {
  required String reason,
}) async {
  for (var i = 0; i < 500 && !work.completed; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(work.completed, isTrue, reason: reason);
  if (work.failure != null) {
    Error.throwWithStackTrace(work.failure!, work.failureStack!);
  }
}

void main() {
  Future<SessionFixture> fixtureWith(List<QueueMemberState> states) async {
    final fixture = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
      availableBytes: () async => 1 << 40,
    );
    await fixture.session.acquire(InputKind.files);
    final members = <QueueMember>[];
    for (final state in states) {
      final job = await fixture.session.jobs.store.create(
        fixture.session.source!.input.file,
        const JobRequest.video(VideoSettings(encoder: VideoEncoder.mediaCodec)),
      );
      members.add(QueueMember(jobId: job.id, state: state));
    }
    await fixture.session.jobs.initialize();
    await fixture.session.queue.store.save(
      QueueRecord(id: 'discovery-queue', members: members),
      expectedRevision: null,
    );
    await fixture.session.queue.initialize();
    return fixture;
  }

  Finder navigation() => find.byWidgetPredicate(
    (widget) => widget is NavigationBar || widget is CupertinoTabBar,
  );
  void expectBadge(WidgetTester tester, int count) {
    final badges = tester.widgetList<Badge>(
      find.descendant(of: navigation(), matching: find.byType(Badge)),
    );
    expect(badges, isNotEmpty);
    for (final badge in badges) {
      expect(badge.isLabelVisible, count > 0);
      expect((badge.label! as Text).data, '$count');
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform waiting work opens Queue without starting or continuing',
      (tester) async {
        final fixture = (await tester.runAsync(
          () => fixtureWith([
            QueueMemberState.running,
            QueueMemberState.completed,
            QueueMemberState.waiting,
            QueueMemberState.waiting,
          ]),
        ))!;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: ConverterShell(loadSession: () async => fixture.session),
            ),
          );
          await tester.pumpAndSettle();
          expectBadge(tester, 2);
          expect(
            fixture.session.queue.record!.members.first.state,
            QueueMemberState.interrupted,
          );
          final banner = find.byKey(const ValueKey('active-job'));
          await tester.ensureVisible(banner);
          expect(
            find.descendant(of: banner, matching: find.text('2 files waiting')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: banner,
              matching: find.byType(LinearProgressIndicator),
            ),
            findsNothing,
          );
          expect(
            find.text('Review queue · Nothing starts automatically'),
            findsOneWidget,
          );
          await tester.tap(banner);
          await tester.pumpAndSettle();
          expect(find.textContaining('Continue ·'), findsOneWidget);
          expect(fixture.engine.videoCount, 0);
          expect(fixture.session.isConverting, isFalse);
          expect(
            fixture.session.queue.record!.count(QueueMemberState.waiting),
            2,
          );
          expectBadge(tester, 2);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() => fixture.dispose(disposeSession: false));
        }
      },
    );

    testWidgets(
      '$platform completed and interrupted members do not imply pending work',
      (tester) async {
        final fixture = (await tester.runAsync(
          () => fixtureWith([
            QueueMemberState.running,
            QueueMemberState.completed,
            QueueMemberState.failed,
            QueueMemberState.canceled,
            QueueMemberState.removed,
          ]),
        ))!;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: ConverterShell(loadSession: () async => fixture.session),
            ),
          );
          await tester.pumpAndSettle();
          // Nothing is pending, but the interrupted, failed and canceled
          // members still need a decision. The badge used to hide here, which
          // left failed files invisible from other tabs; it now shows the
          // needs-attention count (3) instead of a pending count.
          expectBadge(tester, 3);
          expect(find.byKey(const ValueKey('active-job')), findsNothing);
          await tester.tap(
            find.descendant(of: navigation(), matching: find.text('Queue')),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('Start '), findsNothing);
          expect(find.textContaining('Continue ·'), findsNothing);
          expect(find.textContaining('1 stopped'), findsOneWidget);
          expect(fixture.engine.videoCount, 0);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() => fixture.dispose(disposeSession: false));
        }
      },
    );

    testWidgets(
      '$platform attention-only queue shows an error-coloured count',
      (tester) async {
        final fixture = (await tester.runAsync(
          () => fixtureWith([
            QueueMemberState.completed,
            QueueMemberState.failed,
            QueueMemberState.completed,
          ]),
        ))!;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: ConverterShell(loadSession: () async => fixture.session),
            ),
          );
          await tester.pumpAndSettle();
          expect(fixture.session.pendingWorkCount, 0);
          expectBadge(tester, 1);
          final badge = tester.widget<Badge>(
            find
                .descendant(of: navigation(), matching: find.byType(Badge))
                .first,
          );
          final scheme = Theme.of(tester.element(navigation())).colorScheme;
          expect(badge.backgroundColor, scheme.error);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() => fixture.dispose(disposeSession: false));
        }
      },
    );

    testWidgets(
      '$platform counts the active queue member once plus waiting work',
      (tester) async {
        final fixture = (await tester.runAsync(
          () => fixtureWith(List.filled(3, QueueMemberState.waiting)),
        ))!;
        final entered = Completer<void>();
        final release = Completer<void>();
        _ObservedWork? running;
        fixture.engine.onVideo = (input, directory, settings) async {
          entered.complete();
          await release.future;
          return fixture.engine.publishVideo(input, directory, settings);
        };
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: ConverterShell(loadSession: () async => fixture.session),
            ),
          );
          await tester.pumpAndSettle();
          expectBadge(tester, 3);
          expect(fixture.engine.videoCount, 0);
          running = _ObservedWork(fixture.session.startQueue());
          for (var i = 0; i < 500 && !entered.isCompleted; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(
            entered.isCompleted,
            isTrue,
            reason: 'Actual queue engine entry required',
          );
          final stopping = _ObservedWork(
            fixture.session.queue.setStopAfterCurrent(true),
          );
          await _pumpWork(
            tester,
            stopping,
            reason: 'Actual stop-after-current persistence must complete',
          );
          expect(fixture.session.queue.record!.stopAfterCurrent, isTrue);
          await tester.pumpAndSettle();
          expectBadge(tester, 3);
          expect(
            fixture.session.queue.record!.count(QueueMemberState.running),
            1,
          );
          expect(
            fixture.session.queue.record!.count(QueueMemberState.waiting),
            2,
          );
          expect(find.textContaining('2 more waiting ·'), findsOneWidget);
          release.complete();
          await _pumpWork(
            tester,
            running,
            reason:
                'Actual queue future must finish after releasing the engine',
          );
          expect(fixture.session.queue.isRunning, isFalse);
          await tester.pumpAndSettle();
          expectBadge(tester, 2);
          expect(find.text('2 files waiting'), findsOneWidget);
          expect(fixture.engine.videoCount, 1);
          expect(
            fixture.session.queue.record!.count(QueueMemberState.completed),
            1,
          );
          await tester.tap(find.byKey(const ValueKey('active-job')));
          await tester.pumpAndSettle();
          expect(find.textContaining('Continue ·'), findsOneWidget);
          expect(fixture.engine.videoCount, 1);
        } finally {
          if (!release.isCompleted) release.complete();
          await tester.pumpWidget(const SizedBox());
          if (running != null) {
            await _pumpWork(
              tester,
              running,
              reason: 'Queue cleanup must drain before fixture deletion',
            );
          }
          // Failed drain retains the fixture rather than deleting owned IO.
          await tester.runAsync(() => fixture.dispose(disposeSession: false));
        }
      },
    );
  }
}
