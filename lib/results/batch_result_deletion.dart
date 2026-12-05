import 'package:flutter/foundation.dart';

import '../app/converter_session.dart';
import '../jobs/job_record.dart';
import '../jobs/result_deletion_store.dart';
import '../platform/file_types.dart';
import 'batch_result_actions.dart';

enum BatchDeletionState { deleted, cleanupPending, failed, skipped }

class ReviewedBatchDeletion {
  const ReviewedBatchDeletion(this.selection, this.review);
  final ReviewedResultSelection selection;
  final ResultDeletionReview review;
}

class BatchDeletionOutcome {
  const BatchDeletionOutcome(this.jobId, this.name, this.state, this.message);
  final String jobId, name, message;
  final BatchDeletionState state;
}

/// Holds one app-tools owner across exact-tree review, confirmations and the
/// independent ADR 0016 authorizations. Completed deletions are never retried.
class BatchResultDeletion extends ChangeNotifier {
  BatchResultDeletion(this.session);
  final ConverterSession session;
  bool running = false, _disposed = false;
  final _outcomes = <BatchDeletionOutcome>[];
  List<BatchDeletionOutcome> get outcomes => List.unmodifiable(_outcomes);
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<List<BatchDeletionOutcome>> run(
    List<ReviewedResultSelection> selections, {
    required Future<bool> Function(List<ReviewedBatchDeletion>) confirm,
    required Future<bool> Function(List<ReviewedBatchDeletion>)
    confirmUncertain,
  }) async {
    if (running || session.isBusy) {
      throw const FileActionFailure(FileActionError.busy);
    }
    if (selections.isEmpty ||
        selections.map((row) => row.jobId).toSet().length !=
            selections.length) {
      throw ArgumentError('Choose distinct completed results');
    }
    final selected = List<ReviewedResultSelection>.unmodifiable(selections);
    running = true;
    _outcomes.clear();
    _changed();
    var admitted = false;
    void outcome(
      ReviewedResultSelection row,
      BatchDeletionState state,
      String message,
    ) {
      _outcomes.add(BatchDeletionOutcome(row.jobId, row.name, state, message));
      _changed();
    }

    try {
      await session.withAppTools(() async {
        admitted = true;
        final reviewed = <ReviewedBatchDeletion>[];
        for (final row in selected) {
          try {
            final artifact = await session.jobs.readResult(row.jobId);
            if (artifact.resultSha256 != row.resultSha256) {
              throw const ResultManagementFailure(
                'The result changed. Review it again before deleting.',
              );
            }
            // Direct job methods are intentional: this service already owns
            // the session lease, so session management methods would nest it.
            final review = await session.jobs.reviewResultDeletion(row.jobId);
            if (review.record.state != JobState.completed ||
                review.record.resultSha256 != row.resultSha256) {
              throw const ResultManagementFailure(
                'The result changed. Review it again before deleting.',
              );
            }
            reviewed.add(ReviewedBatchDeletion(row, review));
          } catch (error) {
            outcome(
              row,
              BatchDeletionState.failed,
              error is ResultManagementFailure ? error.message : 'This result could not be reviewed. Its files were retained.',
            );
          }
        }
        final immutable = List<ReviewedBatchDeletion>.unmodifiable(reviewed);
        final confirmed = immutable.isNotEmpty && await confirm(immutable);
        final uncertain = List<ReviewedBatchDeletion>.unmodifiable(
          reviewed.where((row) => row.review.uncertainExports),
        );
        final acknowledged =
            confirmed &&
            (uncertain.isEmpty || await confirmUncertain(uncertain));
        for (final row in reviewed) {
          if (!confirmed || row.review.uncertainExports && !acknowledged) {
            outcome(
              row.selection,
              BatchDeletionState.skipped,
              'Not authorized; app result retained.',
            );
            continue;
          }
          try {
            await session.jobs.deleteResult(
              row.review,
              acknowledgeUncertainExports:
                  row.review.uncertainExports && acknowledged,
            );
            final job = session.jobs.retainedRecords.firstWhere(
              (job) => job.id == row.selection.jobId,
            );
            outcome(
              row.selection,
              job.resultDeletionPending
                  ? BatchDeletionState.cleanupPending
                  : BatchDeletionState.deleted,
              job.resultDeletionPending
                  ? 'Deletion authorized. Private cleanup is pending.'
                  : 'App-owned result deleted. Originals and external copies are unchanged.',
            );
          } catch (error) {
            outcome(
              row.selection,
              BatchDeletionState.failed,
              error is ResultManagementFailure
                  ? error.message
                  : 'Deletion could not finish. Remaining files were retained.',
            );
          }
        }
      });
      if (!admitted) throw const FileActionFailure(FileActionError.busy);
      return outcomes;
    } finally {
      running = false;
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
