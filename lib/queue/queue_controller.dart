import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../app/feature_policy.dart';
import '../jobs/job_controller.dart';
import '../jobs/job_record.dart';
import '../media/media_engine.dart';
import 'queue_record.dart';
import 'queue_store.dart';

/// Waiting jobs are durable jobs already admitted from verified private inputs.
/// The host must supply current foreground/lifecycle admission between members.
class QueueController extends ChangeNotifier {
  QueueController({
    required this.store,
    required this.jobs,
    required this.features,
    required this.canContinue,
    this.admitPaidWork,
  });
  final QueueStore store;
  final JobController jobs;
  final FeaturePolicy features;
  final bool Function() canContinue;
  final Future<void> Function()? admitPaidWork;

  Future<void> _ensureAdmissions(Iterable<String> ids) async {
    final pending = ids
        .where((id) => !jobs.hasCurrentBatchAdmission(id))
        .toList();
    if (pending.isEmpty) return;
    if (features.requiresStoreRefresh && admitPaidWork == null) {
      throw const FeatureUnavailable();
    }
    await admitPaidWork?.call();
    features.require(AppFeature.batch);
    for (final id in pending) {
      final job = _job(id);
      if (job == null) throw StateError('Queue job is unavailable');
      features.requireRequest(job.request);
      final permit = jobs.captureAdmission(
        job.request,
        sourceBytes: job.sourceBytes,
        sourceSha256: job.sourceSha256,
        paid: true,
        batch: true,
      );
      jobs.rememberAdmission(job, permit);
    }
  }

  QueueRecord? _record;
  QueueRecord? get record => _record;
  bool _running = false;
  bool _haltRequested = false;
  bool _cancelPending = false;
  String? _activeJobId;
  bool get isRunning => _running;
  Future<void> _mutations = Future.value();
  int _pendingMutations = 0;

  /// Wait for all scheduled durable bodies, without awaiting an already finished
  /// serialization tail whose completion may belong to a UI scheduling zone.
  Future<void> whenSettled() async {
    while (_pendingMutations != 0) {
      await _mutations;
    }
  }

  Future<void> _change(QueueRecord Function(QueueRecord?) update) {
    _pendingMutations++;
    final work = _mutations.then((_) async {
      try {
        final old = _record;
        final next = update(old);
        try {
          await store.save(next, expectedRevision: old?.revision);
          _record = next;
        } catch (_) {
          // A write/cleanup callback can fail after atomic rename. Only the exact
          // committed snapshot proves this transition; never rebase over another.
          QueueRecord? committed;
          try {
            committed = await store.load();
          } catch (_) {}
          if (committed == null ||
              jsonEncode(committed.toJson()) != jsonEncode(next.toJson())) {
            rethrow;
          }
          _record = committed;
        }
        notifyListeners();
      } finally {
        _pendingMutations--;
      }
    });
    _mutations = work.catchError((Object _) {
      if (_running) _haltRequested = true;
    });
    return work;
  }

  JobRecord? _job(String id) =>
      jobs.retainedRecords.where((j) => j.id == id).firstOrNull;
  Future<void> initialize() async {
    if (_running) throw const MediaFailure(MediaError.busy);
    await _mutations;
    _record = await store.load();
    final old = _record;
    if (old != null) {
      final members = old.members.map((member) {
        if (member.state == QueueMemberState.removed) return member;
        final job = _job(member.jobId);
        if (job?.state == JobState.completed) {
          return member.withState(QueueMemberState.completed);
        }
        if (member.state == QueueMemberState.running) {
          return member.withState(QueueMemberState.interrupted);
        }
        if (member.state == QueueMemberState.waiting && job == null) {
          return member.withState(QueueMemberState.failed);
        }
        return member;
      }).toList();
      if (members.asMap().entries.any(
        (entry) => entry.value.state != old.members[entry.key].state,
      )) {
        try {
          await _change(
            (r) => r!.update(members: members, stopAfterCurrent: true),
          );
        } catch (_) {
          // Receipt-backed completion remains visible even when repair cannot
          // allocate metadata. Retain the real durable revision for a retry.
          _record = QueueRecord(
            id: old.id,
            members: members,
            revision: old.revision,
            stopAfterCurrent: true,
          );
          notifyListeners();
          rethrow;
        }
      }
    }
    notifyListeners();
  }

  Future<void> create(String id, List<String> jobIds) async {
    if (_running ||
        jobs.isRunning ||
        jobIds.isEmpty ||
        jobIds.length > 20 ||
        jobIds.toSet().length != jobIds.length ||
        jobIds.any((id) => _job(id)?.state != JobState.ready)) {
      throw StateError('Queue requires 1–20 distinct ready jobs');
    }
    await _ensureAdmissions(jobIds);
    if (_record != null &&
        _record!.members.any(
          (m) => {
            QueueMemberState.waiting,
            QueueMemberState.running,
            QueueMemberState.interrupted,
          }.contains(m.state),
        )) {
      throw StateError('Finish or remove existing waiting jobs');
    }
    await _change((old) {
      if (old != null &&
          old.members.any(
            (m) => {
              QueueMemberState.waiting,
              QueueMemberState.running,
              QueueMemberState.interrupted,
            }.contains(m.state),
          )) {
        throw StateError('Finish or remove existing waiting jobs');
      }
      for (var i = 0; i < jobIds.length; i++) {
        final batch = _job(jobIds[i])!.snapshots?.batch;
        if (batch != null &&
            (batch.id != id ||
                batch.total != jobIds.length ||
                batch.position != i)) {
          throw StateError('Batch admission snapshot does not match queue');
        }
      }
      return QueueRecord(
        id: id,
        members: jobIds.map((id) => QueueMember(jobId: id)),
        revision: old == null ? 0 : old.revision + 1,
      );
    });
  }

  Future<void> setStopAfterCurrent(bool value) {
    _haltRequested = value;
    return _change((r) => r!.update(stopAfterCurrent: value));
  }

  Future<void> reorderWaiting(List<String> order) => _change((r) {
    final waiting = r!.members
        .where((m) => m.state == QueueMemberState.waiting)
        .map((m) => m.jobId)
        .toSet();
    if (order.length != waiting.length ||
        order.toSet().length != order.length ||
        !waiting.containsAll(order)) {
      throw StateError('Order must contain every waiting job exactly once');
    }
    var i = 0;
    return r.update(
      members: r.members.map(
        (m) => m.state == QueueMemberState.waiting
            ? QueueMember(jobId: order[i++])
            : m,
      ),
    );
  });
  Future<void> removeWaiting(String jobId) => _change((r) {
    final member = r!.members.where((m) => m.jobId == jobId).first;
    if (!{
      QueueMemberState.waiting,
      QueueMemberState.interrupted,
      QueueMemberState.failed,
      QueueMemberState.canceled,
    }.contains(member.state)) {
      throw StateError('Only unprocessed queue work can be removed');
    }
    return r.update(
      members: r.members.map(
        (m) => m.jobId == jobId ? m.withState(QueueMemberState.removed) : m,
      ),
    );
  });
  /// Undo for [removeWaiting]: the member keeps its position in the record, so
  /// it returns to its original place. Only an exact current removed member of
  /// [queueId] whose job is still retained and unfinished can come back.
  Future<void> restoreRemoved(String jobId, {String? queueId}) =>
      _change((r) {
        if (queueId != null && r?.id != queueId) {
          throw StateError('The queue changed');
        }
        final member = r!.members.where((m) => m.jobId == jobId).firstOrNull;
        final job = _job(jobId);
        if (member == null ||
            member.state != QueueMemberState.removed ||
            job == null ||
            job.state == JobState.completed ||
            job.state == JobState.deleted ||
            job.historyRemoved) {
          throw StateError('This member cannot be restored');
        }
        return r.update(
          members: r.members.map(
            (m) =>
                m.jobId == jobId ? m.withState(QueueMemberState.waiting) : m,
          ),
        );
      });

  /// Forgets a finished queue. Only the queue record is deleted; jobs, results,
  /// staged inputs and export journals are never touched, so Library keeps
  /// every result. Refused while anything is waiting or running.
  Future<void> clearFinished() {
    _pendingMutations++;
    final work = _mutations.then((_) async {
      try {
        final old = _record;
        if (old == null) return;
        if (_running ||
            jobs.isRunning ||
            old.members.any(
              (m) =>
                  m.state == QueueMemberState.waiting ||
                  m.state == QueueMemberState.running,
            )) {
          throw StateError('Only a finished queue can be cleared');
        }
        await store.clear(expectedRevision: old.revision);
        _record = null;
        notifyListeners();
      } finally {
        _pendingMutations--;
      }
    });
    _mutations = work.catchError((Object _) {});
    return work;
  }

  Future<void> retry(String jobId) async {
    await _ensureAdmissions([jobId]);
    return _change((r) {
      final member = r!.members.where((m) => m.jobId == jobId).first;
      final job = _job(jobId);
      if (!{
            QueueMemberState.interrupted,
            QueueMemberState.failed,
            QueueMemberState.canceled,
          }.contains(member.state) ||
          job == null ||
          !(job.canRestart || job.state == JobState.ready)) {
        throw StateError('This member cannot be retried');
      }
      return r.update(
        members: r.members.map(
          (m) => m.jobId == jobId ? m.withState(QueueMemberState.waiting) : m,
        ),
      );
    });
  }

  /// Reselection creates a new immutable job; the failed historical job stays.
  Future<void> replaceMember(String oldJobId, String newJobId) async {
    await _ensureAdmissions([newJobId]);
    return _change((r) {
      if (_running || jobs.isRunning) throw const MediaFailure(MediaError.busy);
      final member = r!.members.firstWhere((m) => m.jobId == oldJobId);
      final oldJob = _job(oldJobId), newJob = _job(newJobId);
      if (!{
            QueueMemberState.waiting,
            QueueMemberState.failed,
            QueueMemberState.interrupted,
            QueueMemberState.canceled,
          }.contains(member.state) ||
          oldJob == null ||
          newJob == null ||
          newJob.state != JobState.ready ||
          oldJob.state == JobState.completed ||
          oldJob.state == JobState.deleted ||
          r.members.any((m) => m.jobId == newJobId) ||
          newJob.sourceSha256 != oldJob.sourceSha256 ||
          newJob.sourceBytes != oldJob.sourceBytes ||
          jsonEncode(newJob.request.toJson()) !=
              jsonEncode(oldJob.request.toJson()) ||
          jsonEncode(newJob.snapshots?.batch?.toJson()) !=
              jsonEncode(oldJob.snapshots?.batch?.toJson()) ||
          jsonEncode(newJob.snapshots?.preset?.toJson()) !=
              jsonEncode(oldJob.snapshots?.preset?.toJson())) {
        throw StateError(
          'Replacement must preserve the original media and reviewed request',
        );
      }
      return r.update(
        members: r.members.map(
          (m) => m.jobId == oldJobId ? QueueMember(jobId: newJobId) : m,
        ),
      );
    });
  }

  Future<void> _state(String id, QueueMemberState state) => _change(
    (r) => r!.update(
      members: r.members.map((m) => m.jobId == id ? m.withState(state) : m),
    ),
  );
  Future<void> start() async {
    if (_running || jobs.isRunning) throw const MediaFailure(MediaError.busy);
    _running = true;
    notifyListeners();
    try {
      await _mutations;
      if (_record == null) throw StateError('No queue');
      final waiting = _record!.members
          .where((m) => m.state == QueueMemberState.waiting)
          .map((m) => m.jobId)
          .toList();
      if (waiting.isEmpty) return;
      await _ensureAdmissions(waiting);
      await setStopAfterCurrent(false);
      while (true) {
        await _mutations;
        final queue = _record!;
        if (_haltRequested || queue.stopAfterCurrent || !canContinue()) break;
        final next = queue.members
            .where((m) => m.state == QueueMemberState.waiting)
            .firstOrNull;
        if (next == null) break;
        await _ensureAdmissions([next.jobId]);
        var claimed = false;
        await _change((record) {
          final current = record!.members.firstWhere(
            (m) => m.jobId == next.jobId,
          );
          if (current.state != QueueMemberState.waiting) return record.update();
          claimed = true;
          _activeJobId = next.jobId;
          _cancelPending = false;
          return record.update(
            members: record.members.map(
              (m) => m.jobId == next.jobId
                  ? m.withState(QueueMemberState.running)
                  : m,
            ),
          );
        });
        if (!claimed) continue;
        await _mutations;
        try {
          if (_cancelPending) {
            await _state(next.jobId, QueueMemberState.canceled);
            continue;
          }
          if (_haltRequested ||
              _record!.stopAfterCurrent ||
              !canContinue() ||
              !jobs.hasCurrentBatchAdmission(next.jobId)) {
            await _state(next.jobId, QueueMemberState.waiting);
            if (_cancelPending) {
              await _state(next.jobId, QueueMemberState.canceled);
            }
            break;
          }
          await jobs.run(next.jobId);
          await _state(next.jobId, QueueMemberState.completed);
        } on MediaFailure catch (failure) {
          final actual = _job(next.jobId);
          final state = actual?.state == JobState.completed
              ? QueueMemberState.completed
              : failure.code == MediaError.interrupted
              ? QueueMemberState.interrupted
              : failure.code == MediaError.canceled
              ? QueueMemberState.canceled
              : QueueMemberState.failed;
          await _state(next.jobId, state);
          if (state == QueueMemberState.interrupted) {
            await setStopAfterCurrent(true);
            break;
          }
        } catch (_) {
          // An uncertain metadata failure must not admit the next encode.
          await setStopAfterCurrent(true);
          rethrow;
        }
      }
    } finally {
      _running = false;
      _activeJobId = null;
      notifyListeners();
    }
  }

  /// The host presents the user's batch cancellation confirmation first.
  Future<void> cancelAll() async {
    _haltRequested = true;
    try {
      await _change(
        (r) => r!.update(
          stopAfterCurrent: true,
          members: r.members.map(
            (m) => m.state == QueueMemberState.waiting
                ? m.withState(QueueMemberState.canceled)
                : m,
          ),
        ),
      );
    } finally {
      await cancelCurrent();
    }
  }

  Future<void> cancelOne(String jobId) async {
    var running = false;
    try {
      await _change((r) {
        final member = r!.members.where((m) => m.jobId == jobId).first;
        if (member.state == QueueMemberState.running) {
          running = true;
          _cancelPending = true;
          return r.update();
        }
        if (member.state != QueueMemberState.waiting) {
          throw StateError('Only running or waiting work can be canceled');
        }
        return r.update(
          members: r.members.map(
            (m) =>
                m.jobId == jobId ? m.withState(QueueMemberState.canceled) : m,
          ),
        );
      });
    } finally {
      if (running) await jobs.cancel();
    }
  }

  Future<void> cancelCurrent() async {
    if (_running &&
        _activeJobId != null &&
        _record!.members.any(
          (m) => m.jobId == _activeJobId && m.state == QueueMemberState.running,
        )) {
      _cancelPending = true;
      await jobs.cancel();
    }
  }
}
