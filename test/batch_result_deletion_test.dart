import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/results/batch_result_actions.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/results/batch_result_deletion.dart';

import 'support/session_fixture.dart';

void main() {
  late SessionFixture f;
  late BatchResultDeletion batch;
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
    batch = BatchResultDeletion(f.session);
  });
  tearDown(() async {
    batch.dispose();
    await f.dispose();
  });

  test('free deletion reviews exact trees under owner and retains source and history', () async {
    final source = f.session.source!.input.file;
    final outcomes = await batch.run(
      selected,
      confirm: (rows) async {
        expect(f.session.isBusy, isTrue);
        expect(rows.length, 3);
        expect(rows.every((row) => row.review.bytes > 0), isTrue);
        expect(
          f.session.jobs.records.every(
            (job) => job.state == JobState.completed,
          ),
          isTrue,
        );
        return true;
      },
      confirmUncertain: (_) async => fail('No uncertain saves'),
    );
    expect(
      outcomes.map((row) => row.state),
      everyElement(BatchDeletionState.deleted),
    );
    expect(f.session.jobs.retainedRecords.length, 3);
    expect(
      f.session.jobs.retainedRecords.map((job) => job.state),
      everyElement(JobState.deleted),
    );
    expect(await source.exists(), isTrue);
    expect(f.platform.chooseCount, 0);
    expect(f.platform.shareCount, 0);
    expect(f.session.isBusy, isFalse);
  });

  test('canceling review leaves every result intact', () async {
    final outcomes = await batch.run(
      selected,
      confirm: (_) async => false,
      confirmUncertain: (_) async => fail('Canceled'),
    );
    expect(
      outcomes.map((row) => row.state),
      everyElement(BatchDeletionState.skipped),
    );
    for (final row in selected) {
      expect(await f.session.jobs.readResult(row.jobId), isNotNull);
    }
  });

  test(
    'changed result hash fails review while other confirmed results delete',
    () async {
      final changed = [
        selected.first,
        ReviewedResultSelection(
          jobId: selected[1].jobId,
          resultSha256: '0' * 64,
          name: selected[1].name,
        ),
        selected.last,
      ];
      final outcomes = await batch.run(
        changed,
        confirm: (rows) async {
          expect(rows.length, 2);
          return true;
        },
        confirmUncertain: (_) async => false,
      );
      expect(
        outcomes
            .where((row) => row.state == BatchDeletionState.failed)
            .single
            .jobId,
        selected[1].jobId,
      );
      expect(
        outcomes.where((row) => row.state == BatchDeletionState.deleted).length,
        2,
      );
      expect(await f.session.jobs.readResult(selected[1].jobId), isNotNull);
    },
  );

  test('tree changed after confirmation fails independently and preserves unknown file', () async {
    late File unknown;
    final outcomes = await batch.run(
      selected,
      confirm: (rows) async {
        final artifact = await f.session.jobs.readResult(selected[1].jobId);
        unknown = File('${artifact.result.file.parent.path}/unknown.txt');
        await unknown.writeAsString('retain');
        return true;
      },
      confirmUncertain: (_) async => false,
    );
    expect(outcomes.map((row) => row.state), [
      BatchDeletionState.deleted,
      BatchDeletionState.failed,
      BatchDeletionState.deleted,
    ]);
    expect(await unknown.readAsString(), 'retain');
    expect(
      f.session.jobs.retainedRecords
          .firstWhere((job) => job.id == selected[1].jobId)
          .state,
      JobState.completed,
    );
  });

  test(
    'uncertain saves require extra acknowledgement and preserve journals',
    () async {
      final job = f.session.jobs.retainedRecords.firstWhere(
        (job) => job.id == selected[1].jobId,
      );
      await f.session.jobs.store.save(
        job.update(
          exportState: ExportState.interrupted,
          exportKind: ExportKind.save,
          exportAttemptId: 'uncertain-attempt',
        ),
      );
      await f.session.jobs.initialize();
      var acknowledged = false;
      final outcomes = await batch.run(
        selected,
        confirm: (_) async => true,
        confirmUncertain: (rows) async {
          expect(rows.single.selection.jobId, job.id);
          acknowledged = true;
          return false;
        },
      );
      expect(acknowledged, isTrue);
      expect(outcomes.map((row) => row.state), [
        BatchDeletionState.deleted,
        BatchDeletionState.skipped,
        BatchDeletionState.deleted,
      ]);
      expect(await f.session.jobs.readResult(job.id), isNotNull);
      final retry = await batch.run(
        [selected[1]],
        confirm: (_) async => true,
        confirmUncertain: (_) async => true,
      );
      expect(retry.single.state, BatchDeletionState.deleted);
      final retained = await f.session.jobs.store.load(job.id);
      expect(retained.exportAttemptId, 'uncertain-attempt');
      expect(retained.exportState, ExportState.interrupted);
    },
  );
}
