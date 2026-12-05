import 'package:flutter/foundation.dart';

import '../platform/file_types.dart';
import 'diagnostic_store.dart';

class DiagnosticController extends ChangeNotifier {
  DiagnosticController(this.store, this.platform);
  final DiagnosticStore store;
  final ResultPlatform platform;
  List<DiagnosticRecord> records = [];
  bool busy = false;
  String? _attempt;
  bool _cancelRequested = false;
  Future<void> initialize() async {
    records = await store.recover();
    notifyListeners();
  }

  Future<void> _transition(DiagnosticRecord record) async {
    await store.save(record);
    records = [record, ...records.where((r) => r.id != record.id)];
    notifyListeners();
  }

  void _start() {
    if (busy) throw const FileActionFailure(FileActionError.busy);
    busy = true;
    _cancelRequested = false;
    notifyListeners();
  }

  Future<FileActionOutcome> export(String reviewed, ExportKind kind) async {
    _start();
    DiagnosticRecord? record;
    var nativeStarted = false;
    try {
      record = await store.create(reviewed, kind);
      records = [record, ...records];
      _attempt = record.id;
      notifyListeners();
      if (_cancelRequested) {
        await _transition(record.withState(DiagnosticState.canceled));
        return FileActionOutcome.canceled;
      }
      await _transition(record.withState(DiagnosticState.choosing));
      if (_cancelRequested) {
        await _transition(record.withState(DiagnosticState.canceled));
        return FileActionOutcome.canceled;
      }
      nativeStarted = true;
      if (kind == ExportKind.share) {
        final outcome = await platform.share(
          source: store.source(record),
          mime: 'application/json',
          attempt: record.id,
        );
        if (![
          FileActionOutcome.canceled,
          FileActionOutcome.handedOff,
        ].contains(outcome)) {
          throw const FileActionFailure(FileActionError.outcomeUnknown);
        }
        await _transition(
          record.withState(
            outcome == FileActionOutcome.canceled
                ? DiagnosticState.canceled
                : DiagnosticState.handedOff,
          ),
        );
        return outcome;
      }
      final destination = await platform.chooseSave(
        source: store.source(record),
        name: 'Diagnostics-${record.id}.json',
        mime: 'application/json',
        attempt: record.id,
        bytes: record.bytes,
        sha256: record.sha256,
      );
      if (destination == null) {
        await _transition(record.withState(DiagnosticState.canceled));
        return FileActionOutcome.canceled;
      }
      await _transition(record.withState(DiagnosticState.writing));
      if (_cancelRequested) {
        await platform.cancel(record.id);
        throw const FileActionFailure(
          FileActionError.outcomeUnknown,
          cleanupPending: true,
        );
      }
      final copy = await platform.writeCopy(
        source: store.source(record),
        destination: destination,
        attempt: record.id,
        bytes: record.bytes,
        sha256: record.sha256,
      );
      if (copy.outcome == FileActionOutcome.canceled) {
        await _transition(
          record.withState(
            DiagnosticState.canceled,
            cleanupPending: copy.cleanupPending,
          ),
        );
      } else {
        if (copy.outcome != FileActionOutcome.saved ||
            copy.bytes != record.bytes ||
            copy.sha256 != record.sha256) {
          throw const FileActionFailure(
            FileActionError.outcomeUnknown,
            cleanupPending: true,
          );
        }
        await _transition(record.withState(DiagnosticState.saved));
      }
      return copy.outcome;
    } catch (error) {
      if (record == null) rethrow; // No source/native attempt exists yet.
      if (nativeStarted) {
        try {
          await platform.cancel(record.id);
        } catch (_) {
          /* Preserve uncertainty. */
        }
      }
      final failure = error is FileActionFailure
          ? error
          : FileActionFailure(
              nativeStarted
                  ? FileActionError.outcomeUnknown
                  : FileActionError.failed,
              cleanupPending: nativeStarted,
            );
      final next = record.withState(
        failure.code == FileActionError.outcomeUnknown
            ? DiagnosticState.interrupted
            : DiagnosticState.failed,
        error: failure.code,
        cleanupPending: failure.cleanupPending,
      );
      try {
        await _transition(next);
      } catch (_) {
        // Keep the durable in-flight state and reviewed source. Recovery never
        // replays a provider write even when private metadata cannot be saved.
      }
      throw failure;
    } finally {
      busy = false;
      _attempt = null;
      notifyListeners();
    }
  }

  Future<SaveCheckStatus> check(String id) async {
    _start();
    _attempt = id;
    try {
      final record = await store.load(id);
      if (record.kind != ExportKind.save) {
        throw const FileActionFailure(FileActionError.invalidResult);
      }
      final check = await platform.checkSave(
        source: store.source(record),
        attempt: record.id,
        bytes: record.bytes,
        sha256: record.sha256,
      );
      if (check.status == SaveCheckStatus.verified &&
          (check.bytes != record.bytes || check.sha256 != record.sha256)) {
        throw const FileActionFailure(FileActionError.verificationFailed);
      }
      await _transition(
        record.withState(
          check.status == SaveCheckStatus.verified
              ? DiagnosticState.saved
              : DiagnosticState.interrupted,
          error: check.status == SaveCheckStatus.verified ? null : record.error,
          cleanupPending:
              check.status == SaveCheckStatus.verified ||
                  check.status == SaveCheckStatus.missing
              ? false
              : record.cleanupPending,
        ),
      );
      return check.status;
    } finally {
      busy = false;
      _attempt = null;
      notifyListeners();
    }
  }

  Future<void> cancel() async {
    _cancelRequested = true;
    if (_attempt case final id?) await platform.cancel(id);
  }
}
