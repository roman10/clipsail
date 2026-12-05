import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/results/batch_result_actions.dart';

import 'support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late BatchResultActions batch;
  late List<ReviewedResultSelection> selected;
  setUp(() async {
    f = await SessionFixture.create();
    await f.session.acquire(InputKind.files);
    selected = [];
    for (var i = 0; i < 3; i++) {
      await f.session.convertAudio(
        AudioConversionPlan.create(
          source: f.session.source!,
          capabilities: await f.engine.initialize(),
          target: AudioTarget.mp3,
        ),
      );
      final job = f.session.currentJob!;
      selected.add(
        ReviewedResultSelection(
          jobId: job.id,
          resultSha256: job.resultSha256!,
          name: 'Result-$i.mp3',
        ),
      );
    }
    batch = BatchResultActions(f.session);
  });
  tearDown(() async {
    batch.dispose();
    await f.dispose();
  });
  test(
    'explicit export serializes every result and retains independent journals',
    () async {
      var active = 0, maximum = 0;
      f.platform.onWrite = () async {
        active++;
        if (active > maximum) maximum = active;
        await Future<void>.delayed(Duration.zero);
        active--;
      };
      final result = await batch.run(selected);
      expect(result.map((r) => r.state), everyElement(BatchResultState.saved));
      expect(maximum, 1);
      expect(f.platform.chooseCount, 3);
      expect(f.platform.writeCount, 3);
      expect(
        f.session.jobs.records.map((j) => j.exportAttemptId).toSet().length,
        3,
      );
      expect(f.engine.audioCount, 3);
      expect(f.session.isBusy, isFalse);
    },
  );
  test('one failed result does not discard or retry unrelated successful exports', () async {
    // Failure is injected by write so the callback can select only member two.
    f.platform.onChoose = () async {
      f.platform.writeError = f.platform.chooseCount == 2
          ? FileActionError.permissionDenied
          : null;
    };
    final result = await batch.run(selected);
    expect(result.map((r) => r.state), [
      BatchResultState.saved,
      BatchResultState.failed,
      BatchResultState.saved,
    ]);
    expect(f.platform.chooseCount, 3);
    expect(f.platform.writeCount, 3);
    expect(batch.count(BatchResultState.saved), 2);
  });
  test('canceled member retains completion and proceeds to the next selected result', () async {
    f.platform.onChoose = () async {
      f.platform.chooseCanceled = f.platform.chooseCount == 2;
    };
    final result = await batch.run(selected);
    expect(result.map((r) => r.state), [
      BatchResultState.saved,
      BatchResultState.canceled,
      BatchResultState.saved,
    ]);
    expect(f.platform.writeCount, 2);
    expect(f.engine.audioCount, 3);
  });
  test(
    'stop remaining finishes current export and never opens remaining pickers',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      f.platform.onWrite = () async {
        entered.complete();
        await release.future;
      };
      final exporting = batch.run(selected);
      await entered.future;
      expect(f.session.isBusy, isTrue);
      await batch.stopRemaining();
      release.complete();
      final result = await exporting;
      expect(result.map((r) => r.state), [
        BatchResultState.saved,
        BatchResultState.skipped,
        BatchResultState.skipped,
      ]);
      expect(f.platform.chooseCount, 1);
      expect(f.session.isBusy, isFalse);
    },
  );
  test(
    'stale byte identity is rejected before a provider picker opens',
    () async {
      final altered = ReviewedResultSelection(
        jobId: selected.first.jobId,
        resultSha256: List.filled(64, '0').join(),
        name: 'Old.mp3',
      );
      final result = await batch.run([altered]);
      expect(result.single.state, BatchResultState.failed);
      expect(f.platform.chooseCount, 0);
    },
  );
  test(
    'new uncertain export is reported for review while other results proceed',
    () async {
      f.platform.onChoose = () async {
        f.platform.writeError = f.platform.chooseCount == 2
            ? FileActionError.outcomeUnknown
            : null;
      };
      final result = await batch.run(selected);
      expect(result.map((r) => r.state), [
        BatchResultState.saved,
        BatchResultState.needsReview,
        BatchResultState.saved,
      ]);
      expect(f.platform.chooseCount, 3);
      expect(f.platform.writeCount, 3);
    },
  );
  test(
    'uncertain prior save needs explicit review and never replays its attempt',
    () async {
      f.platform.writeError = FileActionError.outcomeUnknown;
      await expectLater(
        f.session.jobs.saveResult(
          selected.first.jobId,
          name: selected.first.name,
        ),
        throwsA(isA<FileActionFailure>()),
      );
      final priorAttempt = f.session.jobs.retainedRecords
          .firstWhere((job) => job.id == selected.first.jobId)
          .exportAttemptId;
      final priorChoices = f.platform.chooseCount;
      f.platform.writeError = null;
      final skipped = await batch.run([selected.first]);
      expect(skipped.single.state, BatchResultState.needsReview);
      expect(f.platform.chooseCount, priorChoices);
      expect(
        f.session.jobs.retainedRecords
            .firstWhere((job) => job.id == selected.first.jobId)
            .exportAttemptId,
        priorAttempt,
      );
      final confirmed = await batch.run([
        selected.first,
      ], confirmUncertain: (_) async => true);
      expect(confirmed.single.state, BatchResultState.saved);
      expect(f.platform.chooseCount, priorChoices + 1);
      expect(
        f.session.jobs.retainedRecords
            .firstWhere((job) => job.id == selected.first.jobId)
            .exportAttemptId,
        isNot(priorAttempt),
      );
    },
  );
  test(
    'duplicate result selection is rejected before any external action',
    () async {
      await expectLater(
        batch.run([selected.first, selected.first]),
        throwsArgumentError,
      );
      expect(f.platform.chooseCount, 0);
      expect(f.session.isBusy, isFalse);
    },
  );
}
