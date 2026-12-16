import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/queue/now_card.dart';
import 'package:video_converter/features/queue/queue_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';
import '../support/widget_session_disposal.dart';

class _Prepared {
  _Prepared(this.fixture, this.done, this.waiting, this.failed);
  final SessionFixture fixture;
  final JobRecord done, failed;
  final List<JobRecord> waiting;
}

Future<_Prepared> _prepare({int waitingCount = 2}) async {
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
  Future<JobRecord> ready() => f.session.jobs.store.create(
    f.session.source!.input.file,
    const JobRequest.video(VideoSettings(encoder: VideoEncoder.mediaCodec)),
  );
  final waiting = [for (var i = 0; i < waitingCount; i++) await ready()];
  final failed = await ready();
  await f.session.jobs.store.save(
    failed.update(state: JobState.failed, error: MediaError.validationFailed),
  );
  await f.session.jobs.initialize();
  await f.session.queue.store.save(
    QueueRecord(
      id: 'recovery',
      members: [
        QueueMember(jobId: done.id, state: QueueMemberState.completed),
        for (final job in waiting) QueueMember(jobId: job.id),
        QueueMember(jobId: failed.id, state: QueueMemberState.failed),
      ],
    ),
    expectedRevision: null,
  );
  await f.session.queue.initialize();
  return _Prepared(f, done, waiting, failed);
}

Future<void> _mount(
  WidgetTester tester,
  _Prepared p, {
  bool disableAnimations = false,
}) async {
  tester.view.physicalSize = const Size(800, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: disableAnimations),
        child: child!,
      ),
      home: QueuePage(session: p.fixture.session),
    ),
  );
  await tester.pumpAndSettle();
}

QueueMemberState _state(_Prepared p, String id) => p
    .fixture
    .session
    .queue
    .record!
    .members
    .singleWhere((m) => m.jobId == id)
    .state;

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

void main() {
  testWidgets('Retry all counts retryable members and retries them once', (
    tester,
  ) async {
    final p = (await tester.runAsync(_prepare))!;
    try {
      await _mount(tester, p);
      expect(find.text('Retry all (1)'), findsOneWidget);
      await tester.tap(find.text('Retry all (1)'));
      await _until(
        tester,
        () => _state(p, p.failed.id) == QueueMemberState.waiting,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Retry all'), findsNothing);
      expect(p.fixture.engine.videoCount, 1); // Retry never starts the file.
    } finally {
      await disposeWidgetSession(tester, p.fixture);
    }
  });

  testWidgets('Retry all is hidden when no member can retry', (tester) async {
    final p = (await tester.runAsync(_prepare))!;
    try {
      await tester.runAsync(
        () => p.fixture.session.queue.removeWaiting(p.failed.id),
      );
      await _mount(tester, p);
      expect(find.textContaining('Retry all'), findsNothing);
    } finally {
      await disposeWidgetSession(tester, p.fixture);
    }
  });

  testWidgets('Remove offers Undo that restores the file in place', (
    tester,
  ) async {
    final p = (await tester.runAsync(_prepare))!;
    final target = p.waiting.first.id;
    try {
      await _mount(tester, p);
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey('queue-member-$target')),
          matching: find.byIcon(Icons.close),
        ),
      );
      await _until(tester, () => _state(p, target) == QueueMemberState.removed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('Removed '), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await _until(tester, () => _state(p, target) == QueueMemberState.waiting);
      await tester.pumpAndSettle();
      expect(
        p.fixture.session.queue.record!.members.map((m) => m.jobId).toList(),
        [p.done.id, ...p.waiting.map((j) => j.id), p.failed.id],
      );
      expect(find.byKey(ValueKey('queue-member-$target')), findsOneWidget);
    } finally {
      await disposeWidgetSession(tester, p.fixture);
    }
  });

  testWidgets(
    'finished queue shows a summary, Save all and clears only the record',
    (tester) async {
      final p = (await tester.runAsync(_prepare))!;
      final f = p.fixture;
      try {
        await tester.runAsync(() async {
          for (final job in [...p.waiting.map((j) => j.id), p.failed.id]) {
            await f.session.queue.removeWaiting(job);
          }
        });
        await _mount(tester, p);
        expect(find.text('1 file done'), findsOneWidget);
        expect(find.textContaining('originals unchanged'), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, 'Save 1 file'),
          findsOneWidget,
        );
        expect(find.textContaining('Start'), findsNothing);
        final jobs = f.session.jobs.records.length;
        await tester.tap(find.text('Clear finished'));
        await tester.pumpAndSettle();
        expect(find.text('Clear this finished queue?'), findsOneWidget);
        expect(find.text('Results stay in Library.'), findsOneWidget);
        await tester.tap(find.text('Keep'));
        await tester.pumpAndSettle();
        expect(f.session.queue.record, isNotNull);
        await tester.tap(find.text('Clear finished'));
        await tester.pumpAndSettle();
        expect(find.text('Results stay in Library.'), findsOneWidget);
        await tester.tap(find.text('Clear finished').last);
        await _until(tester, () => f.session.queue.record == null);
        await tester.pumpAndSettle();
        expect(await tester.runAsync(f.session.queue.store.load), isNull);
        expect(f.session.jobs.records.length, jobs);
        expect(
          f.session.jobs.records.any(
            (j) => j.id == p.done.id && j.state == JobState.completed,
          ),
          isTrue,
        );
      } finally {
        await disposeWidgetSession(tester, p.fixture);
      }
    },
  );

  testWidgets('partly finished queue titles the summary and keeps Retry all', (
    tester,
  ) async {
    final p = (await tester.runAsync(() => _prepare(waitingCount: 0)))!;
    try {
      await _mount(tester, p);
      expect(find.text('1 of 2 done'), findsOneWidget);
      expect(find.text('Retry all (1)'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Save all 1'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Save 1 file'), findsOneWidget);
    } finally {
      await disposeWidgetSession(tester, p.fixture);
    }
  });

  testWidgets('one light haptic when the queue becomes finished', (
    tester,
  ) async {
    final haptics = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final p = (await tester.runAsync(_prepare))!;
    try {
      await _mount(tester, p);
      expect(haptics, isEmpty); // Already-waiting work is not a transition.
      await tester.runAsync(() => p.fixture.session.queue.cancelAll());
      await tester.pumpAndSettle();
      expect(find.text('1 of 4 done'), findsOneWidget);
      expect(haptics, ['HapticFeedbackType.lightImpact']);
      await tester.pumpAndSettle();
      expect(haptics, hasLength(1));
    } finally {
      await disposeWidgetSession(tester, p.fixture);
    }
  });

  testWidgets('reduced motion removes the size animation', (tester) async {
    final p = (await tester.runAsync(_prepare))!;
    try {
      await _mount(tester, p);
      expect(find.byType(AnimatedSize), findsWidgets);
      await _mount(tester, p, disableAnimations: true);
      expect(find.byType(AnimatedSize), findsNothing);
    } finally {
      await disposeWidgetSession(tester, p.fixture);
    }
  });

  group('time left', () {
    test('formats minutes and under a minute', () {
      expect(
        timeLeftMessage(const Duration(seconds: 20)).$1,
        'less than a minute left',
      );
      expect(timeLeftMessage(const Duration(seconds: 59)).$1, contains('less'));
      expect(
        timeLeftMessage(const Duration(seconds: 61)).$1,
        'about {0} min left',
      );
      expect(timeLeftMessage(const Duration(seconds: 61)).$2, [2]);
      expect(timeLeftMessage(const Duration(minutes: 3)).$2, [3]);
    });

    test('needs 5 seconds and 5 percent of measured progress', () {
      var now = DateTime(2026);
      final estimator = ProgressEstimator(clock: () => now);
      estimator.observe('a', .10);
      expect(estimator.remaining, isNull);
      now = now.add(const Duration(seconds: 4));
      estimator.observe('a', .30);
      expect(estimator.remaining, isNull); // too early
      now = now.add(const Duration(seconds: 6));
      estimator.observe('a', .30);
      expect(estimator.remaining, isNull); // no new progress; still 4s measured
      estimator.observe('a', .40);
      // 30% in 10s => the remaining 60% takes about 20s.
      expect(estimator.remaining!.inSeconds, 20);
    });

    test('small progress stays unknown and resets clear samples', () {
      var now = DateTime(2026);
      final estimator = ProgressEstimator(clock: () => now);
      estimator.observe('a', .10);
      now = now.add(const Duration(seconds: 30));
      estimator.observe('a', .12);
      expect(estimator.remaining, isNull);
      estimator.observe('a', .20);
      expect(estimator.remaining, isNotNull);
      estimator.observe('a', null); // indeterminate or stopping
      expect(estimator.remaining, isNull);
      estimator.observe('a', .50);
      now = now.add(const Duration(seconds: 30));
      estimator.observe('a', .60);
      expect(estimator.remaining, isNotNull);
      estimator.observe('b', .60); // another job starts over
      expect(estimator.remaining, isNull);
    });
  });
}
