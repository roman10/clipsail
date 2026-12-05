import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../inputs/input_store.dart';
import '../media/media_engine.dart';
import '../media/result_artifact.dart';
import '../platform/file_types.dart';
import '../platform/export_name.dart';
import '../platform/processing_lifecycle.dart';
import '../storage/storage_budget.dart';
import 'job_record.dart';
import 'completed_result_metadata_reader.dart';
import 'job_store.dart';
import 'compression_preset.dart';
import 'result_deletion_store.dart';

/// One use, process-local admission. It has no serializer and is never recovered
/// from a job's diagnostic entitlement snapshot.
class JobAdmissionPermit {
  JobAdmissionPermit._(
    this._owner,
    this._request,
    this._sourceBytes,
    this._sourceSha256,
    this._paid,
    this._batch,
    this._generation,
  );
  final JobController _owner;
  final String _request, _sourceSha256;
  final int _sourceBytes, _generation;
  final bool _paid, _batch;
  bool _used = false;
}

class _CurrentAdmission {
  const _CurrentAdmission(this.identity, this.paid, this.batch);
  final String identity;
  final bool paid, batch;
}

/// One controller owns one engine and serializes durable transitions. Recovery
/// never starts conversion or an external export without a new user action.
class JobController extends ChangeNotifier {
  JobController(
    this.store,
    this.engine, {
    this.platform,
    this.lifecycle,
    this.admitSource,
    this.admitRequest,
  });

  /// Product admission is repeated from current private bytes on explicit run
  /// and restart. Feasibility harnesses retain their independent test envelopes.
  final void Function(MediaInfo media, int bytes, JobRequest request)?
  admitSource;

  /// Check both new and persisted requests before mutating durable job state.
  final void Function(JobRequest request)? admitRequest;
  final _currentAdmissions = <String, _CurrentAdmission>{};
  int _paidAdmissionGeneration = 0;

  JobAdmissionPermit captureAdmission(
    JobRequest request, {
    required int sourceBytes,
    required String sourceSha256,
    required bool paid,
    bool batch = false,
  }) {
    if (batch && !paid) throw ArgumentError('Batch admission must be paid');
    admitRequest?.call(request);
    if (sourceBytes <= 0 || !RegExp(r'^[a-f0-9]{64}$').hasMatch(sourceSha256)) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    return JobAdmissionPermit._(
      this,
      jsonEncode(request.toJson()),
      sourceBytes,
      sourceSha256,
      paid,
      batch,
      _paidAdmissionGeneration,
    );
  }

  void _checkAdmission(JobRequest request, JobAdmissionPermit permit) {
    if (!identical(permit._owner, this) ||
        permit._used ||
        permit._request != jsonEncode(request.toJson()) ||
        permit._paid && permit._generation != _paidAdmissionGeneration) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
  }

  /// Called only after a fresh explicit admission, never from initialize/recover.
  void rememberAdmission(JobRecord record, JobAdmissionPermit permit) {
    _checkAdmission(record.request, permit);
    if (record.sourceBytes != permit._sourceBytes ||
        record.sourceSha256 != permit._sourceSha256) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    permit._used = true;
    _currentAdmissions[record.id] = _CurrentAdmission(
      _admissionIdentity(record),
      permit._paid,
      permit._batch,
    );
  }

  String _admissionIdentity(JobRecord record) => jsonEncode([
    record.request.toJson(),
    record.inputPath,
    record.sourceBytes,
    record.sourceSha256,
  ]);

  bool hasCurrentAdmission(String id) {
    final record = _records.where((r) => r.id == id).firstOrNull;
    return record != null &&
        _currentAdmissions[id]?.identity == _admissionIdentity(record);
  }

  /// A single-request admission cannot authorize a later batch operation.
  /// This scope exists only in memory and is never inferred from snapshots.
  bool hasCurrentBatchAdmission(String id) =>
      hasCurrentAdmission(id) && _currentAdmissions[id]?.batch == true;

  /// Refund/revocation prevents subsequent paid starts. Active native work is
  /// deliberately left to its existing lifecycle/commit boundary.
  void invalidatePaidAdmissions() {
    _paidAdmissionGeneration++;
    _currentAdmissions.removeWhere((_, admission) => admission.paid);
  }

  final JobStore store;
  final MediaEngine engine;
  final ResultPlatform? platform;
  final ProcessingLifecycle? lifecycle;
  ProcessingPolicy? processingPolicy;
  final _records = <JobRecord>[];
  List<JobRecord> get records =>
      List.unmodifiable(_records.where((r) => !r.historyRemoved));
  List<JobRecord> get retainedRecords => List.unmodifiable(_records);
  String? _runningId;
  String? _exportingId;
  String? _exportAttempt;
  bool get isExporting => _exportingId != null;
  bool _creating = false;
  bool _readingOrOpening = false;
  bool _managing = false;
  bool _cancelRequested = false;
  bool _interrupted = false;
  String? _processingToken;
  bool get isStopping =>
      _runningId != null && (_cancelRequested || _interrupted);
  bool get isRunning =>
      _runningId != null ||
      _creating ||
      isExporting ||
      _readingOrOpening ||
      _managing;
  double progress = 0;
  bool hasProgress = false;
  bool isCorrectionPass = false;
  Future<void> _writes = Future.value();

  Future<void> initialize() async {
    if (isRunning) throw const MediaFailure(MediaError.busy);
    _records
      ..clear()
      ..addAll(await store.recover());
    notifyListeners();
  }

  JobRecord _record(String id) => _records.firstWhere((r) => r.id == id);
  void _replace(JobRecord record) {
    final i = _records.indexWhere((r) => r.id == record.id);
    if (i < 0) {
      _records.insert(0, record);
    } else {
      _records[i] = record;
    }
    notifyListeners();
  }

  Future<void> _transition(JobRecord record) {
    _replace(record);
    return _writes = _writes.then((_) => store.save(record));
  }

  Future<T> _manage<T>(Future<T> Function() run) async {
    if (isRunning) throw const MediaFailure(MediaError.busy);
    _managing = true;
    notifyListeners();
    try {
      await _writes.catchError((Object _) {});
      return await run();
    } finally {
      _managing = false;
      notifyListeners();
    }
  }

  Future<void> setHistoryRemoved(String id, bool removed) => _manage(() async {
    final record = await store.recoverRecord(await store.load(id));
    if (record.isActive || record.state == JobState.ready) {
      throw const ResultManagementFailure(
        'Finish or cancel this job before removing its Library entry.',
      );
    }
    final next = record.update(historyRemoved: removed);
    try {
      await store.save(next);
      _replace(next);
    } on FileSystemException {
      // A native filesystem error can arrive after an atomic commit.
      final durable = await store.load(id);
      if (jsonEncode(durable.toJson()) == jsonEncode(next.toJson())) {
        _replace(durable);
        return;
      }
      _replace(await store.recoverRecord(durable));
      rethrow;
    }
  });

  Future<ResultDeletionReview> reviewResultDeletion(String id) =>
      _manage(() async => store.deletions.review(await store.load(id)));

  Future<void> deleteResult(
    ResultDeletionReview review, {
    bool acknowledgeUncertainExports = false,
  }) => _manage(() async {
    try {
      await store.deletions.commit(
        review,
        acknowledgeUncertainExports: acknowledgeUncertainExports,
      );
    } catch (_) {
      // A post-rename callback failure cannot undo a committed authorization.
      if (await store.deletions.read(review.record.id) == null) rethrow;
    }
    _replace(await store.recoverRecord(await store.load(review.record.id)));
  });

  Future<void> finishResultDeletion(String id) => _manage(() async {
    if (await store.deletions.read(id) == null) {
      throw const ResultManagementFailure(
        'The deletion authorization is unavailable. Files were retained.',
      );
    }
    _replace(await store.recoverRecord(await store.load(id)));
  });

  Future<ConversionResult> createAndRun(
    File input,
    JobRequest request, {
    CompressionPreset? compressionPreset,
    JobSnapshots? snapshots,
    JobAdmissionPermit? admission,
  }) async {
    if (isRunning) throw const MediaFailure(MediaError.busy);
    if (admission == null) {
      admitRequest?.call(request);
    } else {
      _checkAdmission(request, admission);
    }
    _cancelRequested = false;
    _creating = true;
    try {
      final record = await store.create(
        input,
        request,
        compressionPreset: compressionPreset,
        snapshots: snapshots,
      );
      if (admission != null) rememberAdmission(record, admission);
      _replace(record);
      if (_cancelRequested) {
        final canceled = record.update(
          state: JobState.canceled,
          error: MediaError.canceled,
        );
        await store.save(canceled);
        _replace(canceled);
        throw const MediaFailure(MediaError.canceled);
      }
      _creating = false;
      return await run(record.id);
    } on FileSystemException catch (error) {
      if (isDiskFull(error)) {
        throw const MediaFailure(MediaError.insufficientStorage);
      }
      rethrow;
    } finally {
      _creating = false;
    }
  }

  Future<ConversionResult> run(String id) async {
    try {
      return await _run(id);
    } on FileSystemException catch (error) {
      if (isDiskFull(error)) {
        throw const MediaFailure(MediaError.insufficientStorage);
      }
      rethrow;
    }
  }

  Future<ConversionResult> _run(String id) async {
    if (isRunning) throw const MediaFailure(MediaError.busy);
    final initial = _record(id);
    if (initial.state != JobState.ready && !initial.canRestart) {
      throw StateError('Only a ready or interrupted/failed job can be started');
    }
    if (!hasCurrentAdmission(id)) admitRequest?.call(initial.request);
    final keepUncertainExport =
        const [
          ExportState.interrupted,
          ExportState.choosing,
          ExportState.writing,
        ].contains(initial.exportState) ||
        initial.exportCleanupPending;
    _runningId = id;
    _cancelRequested = false;
    _interrupted = false;
    _writes = Future.value();
    progress = 0;
    hasProgress = false;
    isCorrectionPass = false;
    notifyListeners();
    final token = '$id-${initial.runCount + 1}';
    _processingToken = token;
    processingPolicy = null;
    Future<void>? lifecycleStop;
    var completed = false;
    var currentStage = MediaStage.inspecting;
    try {
      if (await store.deletions.read(id) != null) {
        _replace(await store.recoverRecord(await store.load(id)));
        throw const ResultManagementFailure(
          'This app result was explicitly deleted. Select an input to create a new job.',
        );
      }
      final retained = RegExp(
        r'^inputs/import-([A-Za-z0-9-]{8,120})/source\.media$',
      ).firstMatch(initial.inputPath);
      if (retained != null) {
        try {
          await InputStore(store.root).assertNotExpired(retained.group(1)!);
        } catch (_) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
      }
      await _transition(
        initial.update(
          state: JobState.inspecting,
          runCount: initial.runCount + 1,
          clearError: true,
          clearOversized: true,
          exportState: keepUncertainExport
              ? ExportState.interrupted
              : ExportState.none,
          clearExportDetails: !keepUncertainExport,
          clearExportAttempt: !keepUncertainExport,
          exportVerified: false,
          exportSystemConfirmed: false,
        ),
      );
      final input = store.file(initial.inputPath);
      if (!await input.exists() ||
          await input.length() != initial.sourceBytes ||
          await fileSha256(input) != initial.sourceSha256) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      if (_cancelRequested) throw const MediaFailure(MediaError.canceled);
      if (admitSource != null) {
        final media = await engine.probe(input.path);
        if (_cancelRequested) throw const MediaFailure(MediaError.canceled);
        admitSource!(media, initial.sourceBytes, initial.request);
      }
      if (lifecycle != null) {
        processingPolicy = await lifecycle!.begin(token, (reason) {
          if (_runningId != id || _processingToken != token) return;
          _interrupted = _interrupted || reason == ProcessingStop.interrupted;
          _cancelRequested = true;
          lifecycleStop ??= engine.cancel().catchError((_) {});
          notifyListeners();
        });
        notifyListeners();
      }
      if (_cancelRequested) throw const MediaFailure(MediaError.canceled);
      void reportLifecycleProgress(MediaStage stage) {
        // A target request may need two complete passes. Use that bounded work
        // budget for system progress; the app still shows actual per-pass work.
        final fraction = initial.request.videoSettings?.targetBytes == null
            ? progress
            : (isCorrectionPass ? .5 : 0) + progress.clamp(0, 1) * .49;
        final systemStage = isCorrectionPass && stage == MediaStage.processing
            ? MediaStage.correction
            : stage;
        lifecycle?.progress(token, fraction, systemStage);
      }

      void onStage(MediaStage stage) {
        currentStage = stage;
        if (stage == MediaStage.correction) {
          isCorrectionPass = true;
          hasProgress = false;
          progress = 0;
          notifyListeners();
        }
        final state = switch (stage) {
          MediaStage.inspecting || MediaStage.planning => JobState.inspecting,
          MediaStage.processing || MediaStage.correction => JobState.processing,
          MediaStage.validating => JobState.validating,
        };
        if (_record(id).state != state) {
          _transition(_record(id).update(state: state)).ignore();
        }
        reportLifecycleProgress(stage);
      }

      void onProgress(double value) {
        hasProgress = value.isFinite && value >= 0 && value <= 1;
        progress = hasProgress ? value : 0;
        reportLifecycleProgress(currentStage);
        notifyListeners();
      }

      final request = initial.request;
      await (request.operation == JobOperation.audio
          ? engine.extractAudio(
              input: input,
              outputDirectory: store.runOutputDirectory(_record(id)),
              target: request.audioTarget!,
              edits: request.edits,
              settings: request.audioSettings,
              onStage: onStage,
              onProgress: onProgress,
            )
          : engine.convertVideo(
              input: input,
              outputDirectory: store.runOutputDirectory(_record(id)),
              settings: request.videoSettings!,
              onStage: onStage,
              onProgress: onProgress,
            ));
      await _writes;
      final artifact = await store.artifact(_record(id));
      if (artifact == null) {
        throw const MediaFailure(MediaError.validationFailed);
      }
      await _transition(store.completed(_record(id), artifact));
      completed = true;
      return artifact.result;
    } catch (error) {
      try {
        await _writes;
      } catch (_) {
        _writes = Future.value();
      }
      ProcessingStop? nativeStop;
      try {
        nativeStop = await lifecycle?.stopReason(token);
        if (nativeStop == ProcessingStop.interrupted) {
          _interrupted = true;
        } else if (nativeStop == ProcessingStop.canceled) {
          _cancelRequested = true;
        }
      } catch (_) {
        /* Retain stop evidence already received. */
      }
      if (lifecycle != null &&
          !_cancelRequested &&
          error is MediaFailure &&
          error.code == MediaError.canceled) {
        _interrupted = true;
      }
      // Rebase through the real durable revision, even when a queued write
      // failed. An optimistic in-memory phase must not hide a published receipt.
      final recovered = await store.recoverRecord(await store.load(id));
      _replace(recovered);
      if (recovered.state == JobState.completed) {
        completed = true;
        return (await store.artifact(recovered))!.result;
      }
      if (recovered.state == JobState.deleted) rethrow;
      if (recovered.oversizedPath != null &&
          recovered.error == MediaError.targetUnreachable) {
        throw const MediaFailure(MediaError.targetUnreachable);
      }
      final code = _interrupted
          ? MediaError.interrupted
          : nativeStop == ProcessingStop.canceled
          ? MediaError.canceled
          : error is MediaFailure
          ? error.code
          : isDiskFull(error)
          ? MediaError.insufficientStorage
          : MediaError.processingFailed;
      final baseline = await store.load(id);
      final failed = recovered.update(
        state: code == MediaError.interrupted
            ? JobState.interrupted
            : code == MediaError.canceled
            ? JobState.canceled
            : JobState.failed,
        error: code,
      );
      try {
        await _transition(failed);
      } catch (_) {
        _writes = Future.value();
        final durable = await store.load(id);
        if (jsonEncode(durable.toJson()) == jsonEncode(failed.toJson())) {
          _replace(durable); // The error followed a proven metadata commit.
        } else if (jsonEncode(durable.toJson()) ==
            jsonEncode(baseline.toJson())) {
          store.warnings.add(
            'A job update could not be stored. Its private files were retained.',
          );
          _replace(
            JobRecord.fromJson(
              failed.toJson()..['revision'] = durable.revision,
            ),
          );
        } else {
          // A different durable revision is never overwritten or guessed at.
          _replace(await store.recoverRecord(durable));
        }
      }
      if (_interrupted) throw const MediaFailure(MediaError.interrupted);
      if (code == MediaError.canceled) {
        throw const MediaFailure(MediaError.canceled);
      }
      rethrow;
    } finally {
      try {
        await lifecycleStop;
      } catch (_) {
        /* Drain before releasing ownership. */
      }
      try {
        await lifecycle?.finish(token, success: completed);
      } catch (_) {
        /* Releasing cannot invalidate a committed receipt. */
      }
      _processingToken = null;
      _runningId = null;
      notifyListeners();
    }
  }

  Future<void> cancel() async {
    if (_managing) {
      return; // Committed private deletion drains to its safe boundary.
    }
    _cancelRequested = true;
    if (_exportAttempt != null) {
      await platform!.cancel(_exportAttempt!);
      return;
    }
    await engine.cancel();
  }

  String _mime(File source) => switch (source.path.split('.').last) {
    'mp4' => 'video/mp4',
    'mp3' => 'audio/mpeg',
    'm4a' => 'audio/mp4',
    'wav' => 'audio/wav',
    _ => throw const FileActionFailure(FileActionError.invalidResult),
  };
  Future<ResultArtifact> _artifact(String id, {bool oversized = false}) async {
    if (oversized) {
      _replace(await store.recoverRecord(_record(id)));
      if (_record(id).state == JobState.failed &&
          _record(id).error == MediaError.targetUnreachable) {
        final candidate = await store.oversizedArtifact(_record(id));
        if (candidate != null) return candidate;
      }
      throw const FileActionFailure(FileActionError.invalidResult);
    }
    if (_record(id).state != JobState.completed) {
      throw const FileActionFailure(FileActionError.invalidResult);
    }
    final artifact = await store.artifact(_record(id));
    if (artifact == null) {
      _replace(await store.recoverRecord(_record(id)));
      throw const FileActionFailure(FileActionError.invalidResult);
    }
    return artifact;
  }

  Future<FileActionOutcome> saveResult(
    String id, {
    String? name,
    SaveTarget target = SaveTarget.files,
    bool rememberFolder = false,
    bool useRememberedFolder = true,
    bool oversized = false,
  }) {
    if (target == SaveTarget.library &&
        _record(id).request.operation != JobOperation.video) {
      return Future.error(
        const FileActionFailure(FileActionError.invalidResult),
      );
    }
    if (name != null) {
      final request = _record(id).request;
      final extension = request.operation == JobOperation.audio
          ? request.audioTarget!.extension
          : 'mp4';
      if (name != ExportName.normalize(name, extension)) {
        return Future.error(
          const FileActionFailure(FileActionError.invalidName),
        );
      }
    }
    return _export(
      id,
      ExportKind.save,
      name: name,
      target: target,
      rememberFolder: rememberFolder,
      useRememberedFolder: useRememberedFolder,
      oversized: oversized,
    );
  }

  Future<FileActionOutcome> shareResult(String id, {bool oversized = false}) =>
      _export(id, ExportKind.share, oversized: oversized);
  Future<FileActionOutcome> _export(
    String id,
    ExportKind kind, {
    String? name,
    SaveTarget target = SaveTarget.files,
    bool rememberFolder = false,
    bool useRememberedFolder = true,
    bool oversized = false,
  }) async {
    if (isRunning) throw const FileActionFailure(FileActionError.busy);
    if (platform == null) {
      throw StateError('A native result platform is required');
    }
    _exportingId = id;
    _cancelRequested = false;
    progress = 0;
    _writes = Future.value();
    final attempt =
        '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    _exportAttempt = attempt;
    var nativeStarted = false;
    try {
      final artifact = await _artifact(id, oversized: oversized);
      final file = artifact.result.file;
      await _transition(
        _record(id).update(
          exportState: ExportState.choosing,
          exportKind: kind,
          exportTarget: target,
          exportAttemptId: attempt,
          clearExportDetails: true,
        ),
      );
      if (_cancelRequested) {
        await _transition(
          _record(id).update(exportState: ExportState.canceled),
        );
        return FileActionOutcome.canceled;
      }
      if (kind == ExportKind.share) {
        nativeStarted = true;
        final outcome = await platform!.share(
          source: file,
          mime: _mime(file),
          attempt: attempt,
        );
        if (outcome == FileActionOutcome.saved) {
          throw const FileActionFailure(FileActionError.verificationFailed);
        }
        await _transition(
          _record(id).update(
            exportState: outcome == FileActionOutcome.canceled
                ? ExportState.canceled
                : ExportState.handedOff,
          ),
        );
        return outcome;
      }
      nativeStarted = true;
      final destination = await platform!.chooseSave(
        target: target,
        rememberFolder: target == SaveTarget.files && rememberFolder,
        useRememberedFolder: useRememberedFolder,
        source: file,
        name: name ?? 'Converted-$attempt.${file.path.split('.').last}',
        mime: _mime(file),
        attempt: attempt,
        bytes: artifact.result.bytes,
        sha256: artifact.resultSha256,
      );
      if (destination == null) {
        await _transition(
          _record(id).update(exportState: ExportState.canceled),
        );
        return FileActionOutcome.canceled;
      }
      // Persist the opaque destination before any app-managed write. Native
      // cancellation remains attached to this attempt across this await.
      await _transition(
        _record(id).update(
          exportState: ExportState.writing,
          exportDestination: destination,
        ),
      );
      final copy = await platform!.writeCopy(
        source: file,
        destination: destination,
        attempt: attempt,
        bytes: artifact.result.bytes,
        sha256: artifact.resultSha256,
        onProgress: (bytes, total) {
          progress = total > 0 ? (bytes / total).clamp(0, .99) : 0;
          notifyListeners();
        },
      );
      if (copy.outcome == FileActionOutcome.canceled) {
        await _transition(
          _record(id).update(
            exportState: ExportState.canceled,
            exportCleanupPending: copy.cleanupPending,
          ),
        );
        return copy.outcome;
      }
      final systemConfirmed =
          copy.confirmation == SaveConfirmation.systemConfirmed;
      if (copy.outcome != FileActionOutcome.saved ||
          (systemConfirmed
              ? target != SaveTarget.library
              : copy.bytes != artifact.result.bytes ||
                    copy.sha256 != artifact.resultSha256)) {
        throw const FileActionFailure(FileActionError.verificationFailed);
      }
      await _transition(
        _record(id).update(
          exportState: ExportState.saved,
          exportBytes: copy.bytes,
          exportVerified: !systemConfirmed,
          exportSystemConfirmed: systemConfirmed,
        ),
      );
      progress = 1;
      return copy.outcome;
    } catch (error) {
      var persistenceFailed = false;
      try {
        await _writes;
      } catch (_) {
        persistenceFailed = true;
        _writes = Future.value();
      }
      if (nativeStarted) {
        try {
          // Also abandons a selected, newly-created Android document when
          // persistence fails before writeCopy. Never removes a committed copy.
          await platform!.cancel(attempt);
        } catch (_) {}
      }
      if (persistenceFailed) {
        // A rejected write left an optimistic revision in memory. Abandon the
        // native attempt before rebasing, since private metadata reads can
        // also fail when storage/access is unavailable.
        try {
          // A previously deferred Completed repair may still have Validating
          // on disk. Rebase through its verified receipt, not that lagging state.
          _replace(await store.recoverRecord(await store.load(id)));
        } catch (_) {
          throw FileActionFailure(
            FileActionError.outcomeUnknown,
            cleanupPending: nativeStarted,
          );
        }
      }
      final failure = persistenceFailed
          ? FileActionFailure(
              FileActionError.outcomeUnknown,
              cleanupPending: nativeStarted,
            )
          : error is FileActionFailure
          ? error
          : const FileActionFailure(FileActionError.failed);
      try {
        await _transition(
          _record(id).update(
            exportState:
                persistenceFailed ||
                    failure.code == FileActionError.outcomeUnknown
                ? ExportState.interrupted
                : ExportState.failed,
            exportError: failure.code,
            exportCleanupPending: failure.cleanupPending,
          ),
        );
      } catch (_) {
        // A still-full/private disk cannot record the warning. Preserve the
        // committed result and leave the durable in-flight state for recovery.
        _writes = Future.value();
        if (!persistenceFailed) {
          throw const FileActionFailure(
            FileActionError.outcomeUnknown,
            cleanupPending: true,
          );
        }
      }
      throw failure;
    } finally {
      _exportingId = null;
      _exportAttempt = null;
      notifyListeners();
    }
  }

  Future<T> _readOrOpen<T>(
    String id,
    Future<T> Function(ResultArtifact) action, {
    bool oversized = false,
  }) async {
    if (isRunning) throw const FileActionFailure(FileActionError.busy);
    _readingOrOpening = true;
    notifyListeners();
    try {
      return await action(await _artifact(id, oversized: oversized));
    } finally {
      _readingOrOpening = false;
      notifyListeners();
    }
  }

  /// The encoder may keep its owner while a different completed job is read.
  /// File actions and management remain exclusively owned by their old paths.
  bool get canReadCompletedResultMetadata =>
      !_creating && !isExporting && !_readingOrOpening && !_managing;

  Future<ResultArtifact> readCompletedResultMetadata(
    String id, {
    required bool Function() current,
  }) async {
    if (!canReadCompletedResultMetadata || !current()) {
      throw const FileActionFailure(FileActionError.busy);
    }
    final reviewed = _records.where((record) => record.id == id).firstOrNull;
    if (reviewed == null || id == _runningId) {
      throw const FileActionFailure(FileActionError.invalidResult);
    }
    final identity = jsonEncode(reviewed.toJson());
    bool unchanged() =>
        canReadCompletedResultMetadata &&
        id != _runningId &&
        current() &&
        _records.any(
          (record) =>
              record.id == id && jsonEncode(record.toJson()) == identity,
        );
    return CompletedResultMetadataReader(store)
        .read(reviewed, current: unchanged);
  }

  Future<ResultArtifact> readResult(String id, {bool oversized = false}) =>
      _readOrOpen(id, (artifact) async => artifact, oversized: oversized);

  Future<void> openResult(
    String id, {
    bool savedCopy = false,
    bool oversized = false,
  }) => _readOrOpen(id, (artifact) async {
    if (platform == null) {
      throw StateError('A native result platform is required');
    }
    final job = _record(id);
    if (savedCopy && (!job.exportVerified || job.exportDestination == null)) {
      throw const FileActionFailure(FileActionError.destinationUnavailable);
    }
    await platform!.open(
      source: artifact.result.file,
      mime: _mime(artifact.result.file),
      destination: savedCopy ? job.exportDestination : null,
    );
  }, oversized: oversized);

  /// Drain operation callbacks before disposing an application-scoped owner.
  Future<void> whenIdle() {
    if (!isRunning) return Future.value();
    final done = Completer<void>();
    void changed() {
      if (!isRunning) {
        removeListener(changed);
        done.complete();
      }
    }

    addListener(changed);
    return done.future;
  }

  /// Explicit reconciliation performs no external write, cleanup or retry.
  Future<SaveCheckStatus> checkSavedCopy(
    String id, {
    bool oversized = false,
  }) async {
    if (isRunning) throw const FileActionFailure(FileActionError.busy);
    if (platform == null) {
      throw StateError('A native result platform is required');
    }
    final initial = _record(id);
    if (initial.exportKind != ExportKind.save ||
        initial.exportAttemptId == null) {
      throw const FileActionFailure(FileActionError.outcomeUnknown);
    }
    _exportingId = id;
    _exportAttempt = initial.exportAttemptId;
    _cancelRequested = false;
    progress = 0;
    _writes = Future.value();
    try {
      final artifact = await _artifact(id, oversized: oversized);
      if (_cancelRequested) return SaveCheckStatus.canceled;
      final check = await platform!.checkSave(
        source: artifact.result.file,
        attempt: initial.exportAttemptId!,
        bytes: artifact.result.bytes,
        sha256: artifact.resultSha256,
      );
      if (check.status == SaveCheckStatus.verified &&
          (check.destination == null ||
              check.bytes != artifact.result.bytes ||
              check.sha256 != artifact.resultSha256)) {
        throw const FileActionFailure(FileActionError.verificationFailed);
      }
      final confirmed = check.status == SaveCheckStatus.systemConfirmed;
      if (confirmed && initial.exportTarget != SaveTarget.library) {
        throw const FileActionFailure(FileActionError.verificationFailed);
      }
      final verified = check.status == SaveCheckStatus.verified;
      final missing = check.status == SaveCheckStatus.missing;
      await _transition(
        _record(id).update(
          exportState: verified || confirmed
              ? ExportState.saved
              : missing
              ? ExportState.failed
              : ExportState.interrupted,
          exportDestination: check.destination,
          exportBytes: verified ? check.bytes : null,
          exportVerified: verified,
          exportSystemConfirmed: confirmed,
          exportCleanupPending: !verified && !confirmed && !missing,
          clearExportError: verified || confirmed,
          exportError: missing
              ? FileActionError.destinationUnavailable
              : check.status == SaveCheckStatus.incomplete
              ? FileActionError.verificationFailed
              : FileActionError.outcomeUnknown,
        ),
      );
      return check.status;
    } catch (error) {
      // A failed observation must not alter/delete an external file or turn a
      // retained result into a failed conversion. Persist uncertainty if able.
      try {
        await _writes;
      } catch (_) {
        _writes = Future.value();
      }
      try {
        final durable = await store.recoverRecord(await store.load(id));
        final warning = durable.update(
          exportState: ExportState.interrupted,
          exportVerified: false,
          exportSystemConfirmed: false,
          exportError: error is FileActionFailure
              ? error.code
              : FileActionError.outcomeUnknown,
          exportCleanupPending: true,
        );
        await store.save(warning);
        _replace(warning);
      } catch (_) {
        _replace(
          _record(id).update(
            exportState: ExportState.interrupted,
            exportVerified: false,
            exportSystemConfirmed: false,
          ),
        );
      }
      rethrow;
    } finally {
      _exportingId = null;
      _exportAttempt = null;
      notifyListeners();
    }
  }
}
