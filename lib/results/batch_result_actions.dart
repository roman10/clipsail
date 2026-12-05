import 'package:flutter/foundation.dart';

import '../app/converter_session.dart';
import '../jobs/job_record.dart';
import '../platform/export_name.dart';
import '../platform/file_types.dart';

class ReviewedResultSelection {
  const ReviewedResultSelection({
    required this.jobId,
    required this.resultSha256,
    required this.name,
  });
  final String jobId, resultSha256, name;
}

enum BatchResultState {
  saved,
  handedOff,
  canceled,
  failed,
  needsReview,
  skipped,
}

class BatchResultOutcome {
  const BatchResultOutcome(this.jobId, this.state, [this.message]);
  final String jobId;
  final BatchResultState state;
  final String? message;
}

/// One explicit user action, with independent ordinary export journals. A
/// partial failure never rolls back successful external copies or retries them.
class BatchResultActions extends ChangeNotifier {
  BatchResultActions(this.session);
  final ConverterSession session;
  bool running = false, _stop = false, _disposed = false;
  final _outcomes = <BatchResultOutcome>[];
  List<BatchResultOutcome> get outcomes => List.unmodifiable(_outcomes);
  String? activeJobId;
  int count(BatchResultState state) =>
      _outcomes.where((row) => row.state == state).length;

  Future<void> stopRemaining({bool cancelCurrent = false}) async {
    if (!running) return;
    _stop = true;
    if (cancelCurrent && session.jobs.isRunning) await session.jobs.cancel();
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<List<BatchResultOutcome>> run(
    List<ReviewedResultSelection> selections, {
    bool share = false,
    Future<bool> Function(JobRecord)? confirmUncertain,
  }) async {
    if (running || session.isBusy) {
      throw const FileActionFailure(FileActionError.busy);
    }
    if (selections.isEmpty ||
        selections.map((item) => item.jobId).toSet().length !=
            selections.length) {
      throw ArgumentError('Choose distinct completed results');
    }
    final reviewed = List<ReviewedResultSelection>.unmodifiable(selections);
    running = true;
    _stop = false;
    _outcomes.clear();
    _changed();
    var admitted = false;
    try {
      await session.withAppTools(() async {
        admitted = true;
        for (final item in reviewed) {
          if (_stop) {
            _outcomes.add(
              BatchResultOutcome(item.jobId, BatchResultState.skipped),
            );
            _changed();
            continue;
          }
          activeJobId = item.jobId;
          _changed();
          try {
            final artifact = await session.jobs.readResult(item.jobId);
            final extension = artifact.result.file.path.split('.').last;
            if (artifact.resultSha256 != item.resultSha256 ||
                item.name != ExportName.normalize(item.name, extension)) {
              throw const FileActionFailure(FileActionError.invalidResult);
            }
            final job = session.jobs.retainedRecords.firstWhere(
              (job) => job.id == item.jobId,
            );
            if (job.exportKind == ExportKind.save &&
                (job.exportState == ExportState.interrupted ||
                    job.exportCleanupPending)) {
              final confirmed = await confirmUncertain?.call(job) ?? false;
              if (!confirmed) {
                _outcomes.add(
                  BatchResultOutcome(
                    item.jobId,
                    BatchResultState.needsReview,
                    'Check the earlier external save before exporting this result again.',
                  ),
                );
                _changed();
                continue;
              }
            }
            if (_stop) {
              _outcomes.add(
                BatchResultOutcome(item.jobId, BatchResultState.skipped),
              );
              _changed();
              continue;
            }
            final outcome = share
                ? await session.jobs.shareResult(item.jobId)
                : await session.jobs.saveResult(item.jobId, name: item.name);
            _outcomes.add(
              BatchResultOutcome(item.jobId, switch (outcome) {
                FileActionOutcome.saved => BatchResultState.saved,
                FileActionOutcome.handedOff => BatchResultState.handedOff,
                FileActionOutcome.canceled => BatchResultState.canceled,
              }),
            );
          } catch (error) {
            _outcomes.add(
              BatchResultOutcome(
                item.jobId,
                error is FileActionFailure &&
                        (error.code == FileActionError.outcomeUnknown ||
                            error.cleanupPending)
                    ? BatchResultState.needsReview
                    : BatchResultState.failed,
                error is FileActionFailure ? error.message : 'This result could not be exported. Its retained files are unchanged.',
              ),
            );
          }
          _changed();
        }
      });
      if (!admitted) throw const FileActionFailure(FileActionError.busy);
      return outcomes;
    } finally {
      activeJobId = null;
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
