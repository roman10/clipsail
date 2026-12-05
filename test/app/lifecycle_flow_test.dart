import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/features/processing/processing_page.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';

import '../support/session_fixture.dart';

class TestLease implements ProcessingLifecycle {
  ProcessingPolicy policy = ProcessingPolicy.foregroundOnly;
  bool deny = false, holdFinish = false;
  final began = <String>[], outcomes = <bool>[];
  final finishEntered = Completer<void>(), release = Completer<void>();
  void Function(ProcessingStop)? callback;
  ProcessingStop? reason;
  @override
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) stop,
  ) async {
    began.add(token);
    callback = stop;
    reason = null;
    if (deny) throw const MediaFailure(MediaError.lifecycleUnavailable);
    return policy;
  }

  void stop(ProcessingStop value) {
    reason = value;
    callback!(value);
  }

  @override
  void progress(String token, double fraction, MediaStage stage) {}
  @override
  Future<ProcessingStop?> stopReason(String token) async => reason;
  @override
  Future<void> finish(String token, {required bool success}) async {
    outcomes.add(success);
    if (!finishEntered.isCompleted) finishEntered.complete();
    if (holdFinish) await release.future;
  }
}

void main() {
  late SessionFixture f;
  late TestLease lease;
  late AudioConversionPlan plan;
  setUp(() async {
    lease = TestLease();
    f = await SessionFixture.create(lifecycle: lease);
    await f.session.acquire(InputKind.files);
    plan = AudioConversionPlan.create(
      source: f.session.source!,
      capabilities: await f.engine.initialize(),
      target: AudioTarget.mp3,
    );
  });
  tearDown(() => f.dispose());

  const copy = {
    ProcessingPolicy.foregroundOnly: 'Leaving it stops processing safely',
    ProcessingPolicy.foregroundService: 'subject to system limits',
    ProcessingPolicy.continuedProcessing: 'system has allowed this conversion',
  };
  for (final entry in copy.entries) {
    testWidgets(
      '${entry.key} admission is explicit and OS stop offers restart',
      (tester) async {
        lease.policy = entry.key;
        late Completer<void> entered, stopped;
        late Future<void> running;
        await tester.runAsync(() async {
          entered = Completer<void>();
          stopped = Completer<void>();
          f.engine.onAudio = (input, directory, target) async {
            entered.complete();
            await stopped.future;
            throw const MediaFailure(MediaError.canceled);
          };
          // Native cancellation is acknowledged before the engine drains.
          f.engine.onCancel = () {};
          running = f.session.convertAudio(plan);
          await entered.future;
        });
        await tester.pumpWidget(
          MaterialApp(home: ProcessingPage(session: f.session)),
        );
        await tester.pump();
        await tester.scrollUntilVisible(find.textContaining(entry.value), 180);
        expect(find.textContaining(entry.value), findsOneWidget);
        await tester.runAsync(() async {
          lease.stop(ProcessingStop.interrupted);
        });
        await tester.pump();
        expect(f.session.isCancelingConversion, isTrue);
        expect(find.text('Stopping safely…'), findsOneWidget);
        expect(
          find.textContaining('Waiting for processing to stop safely'),
          findsOneWidget,
        );
        stopped.complete();
        await tester.runAsync(() => running);
        await tester.pumpAndSettle();
        expect(f.session.currentJob!.state, JobState.interrupted);
        expect(f.session.conversionError, MediaError.interrupted);
        expect(find.text('Conversion interrupted'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('Restart conversion'), 180);
        expect(find.text('Restart conversion'), findsOneWidget);
        expect(f.engine.audioCount, 1);
        expect(lease.outcomes, [false]);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  test('lease denial prevents audio encoding, and only explicit restart retries admission', () async {
    lease.deny = true;
    await f.session.convertAudio(plan);
    final id = f.session.currentJob!.id;
    expect(f.session.currentJob!.state, JobState.failed);
    expect(f.session.conversionError, MediaError.lifecycleUnavailable);
    expect(f.engine.audioCount, 0);
    expect(f.session.currentJob!.request.audioTarget, AudioTarget.mp3);
    lease.deny = false;
    await f.session.restartJob(id);
    expect(f.session.currentJob!.state, JobState.completed);
    expect(f.engine.audioCount, 1);
    expect(lease.began.toSet(), hasLength(2));
    expect(lease.outcomes, [false, true]);
    expect(f.input.acquireCount, 1);
  });

  test('private deletion/import/export remain excluded until the completed lease release drains', () async {
    lease.holdFinish = true;
    final running = f.session.convertAudio(plan);
    await lease.finishEntered.future;
    expect(f.session.currentJob!.state, JobState.completed);
    expect(f.session.isBusy, isTrue);
    await expectLater(
      f.session.reviewResultDeletion(f.session.currentJob!.id),
      throwsA(isA<MediaFailure>()),
    );
    await expectLater(
      f.session.jobs.shareResult(f.session.currentJob!.id),
      throwsA(isA<FileActionFailure>()),
    );
    await f.session.acquire(InputKind.files);
    expect(f.input.acquireCount, 1);
    expect(f.platform.shareCount, 0);
    lease.release.complete();
    await running;
    expect(f.session.isBusy, isFalse);
    final review = await f.session.reviewResultDeletion(
      f.session.currentJob!.id,
    );
    expect(review.record.state, JobState.completed);
    expect(await f.session.source!.input.file.readAsBytes(), [1, 2, 3, 4]);
  });
}
