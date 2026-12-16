import 'package:flutter/foundation.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../media/result_artifact.dart';
import '../../platform/file_types.dart';
import '../../platform/export_name.dart';
import '../library/library_model.dart';
import '../../app/feature_policy.dart';
import '../../jobs/compression_preset.dart';

enum ResultAction {
  none,
  opening,
  saving,
  sharing,
  checking,
  renaming,
  reviewingSettings,
}

/// Page state only; JobController owns all result access and native actions.
class ResultController extends ChangeNotifier {
  ResultController(
    this.session,
    this.jobId, {
    this.oversized = false,
    this.queueOrigin = false,
  });
  final bool queueOrigin;
  final bool oversized;
  final ConverterSession session;
  final String jobId;
  ResultArtifact? artifact;
  String? error;
  String? actionMessage;
  bool busy = false;
  bool hasLoaded = false;
  ResultAction action = ResultAction.none;
  bool canceling = false;
  bool _disposed = false;
  int _loadGeneration = 0;
  bool previewAllowed = true;
  bool get actionsBlocked =>
      _disposed || busy || (session.isBusy && !session.isGeneratingThumbnail);

  /// Viewing a completed Queue result does not acquire the encoder owner.
  /// File actions retain their separate exclusive admission above.
  bool get navigationBlocked =>
      _disposed ||
      busy ||
      (session.isBusy &&
          !session.isGeneratingThumbnail &&
          !(queueOrigin && session.canReadCompletedResultMetadata));

  Future<bool> prepareReadOnlyNavigation() async {
    if (!queueOrigin || !session.isBusy || session.isGeneratingThumbnail) {
      return prepareToLeave();
    }
    if (navigationBlocked) return false;
    previewAllowed = false;
    _changed();
    return !navigationBlocked;
  }

  /// Optional derived work yields to explicit access and navigation. The
  /// session keeps its lease until hashing/native callbacks actually drain.
  Future<bool> prepareToLeave() async {
    if (_disposed || actionsBlocked) return false;
    busy = true;
    previewAllowed = false;
    _changed();
    try {
      if (session.isGeneratingThumbnail) await session.stopLibraryThumbnail();
      return !_disposed && !session.isBusy;
    } finally {
      busy = false;
      _changed();
    }
  }

  void resumePreview() {
    if (_disposed) return;
    previewAllowed = true;
    _changed();
  }

  Future<void> reviewSettings(
    Future<void> Function(JobRequest, CompressionPreset?) show,
  ) => _perform(ResultAction.reviewingSettings, () async {
    session.features.require(AppFeature.savedPresets);
    if (oversized) throw StateError('Alternative settings are unavailable');
    final verified = await session.jobs.readResult(jobId);
    final request = JobRequest.fromJson(verified.request);
    var admitted = false;
    await session.withAppTools(() async {
      admitted = true;
      await show(request, job?.compressionPreset);
    });
    if (!admitted) throw const FileActionFailure(FileActionError.busy);
    return null;
  });
  String? resultName, nameWarning;
  int? _nameRevision;
  JobRecord? get job =>
      session.jobs.retainedRecords.where((job) => job.id == jobId).firstOrNull;

  Future<void> load() async {
    if (busy || _disposed) return;
    final generation = ++_loadGeneration;
    bool current() => !_disposed && generation == _loadGeneration;
    busy = true;
    artifact = null;
    error = null;
    actionMessage = null;
    _changed();
    try {
      if (session.isBusy && !queueOrigin) {
        throw const FileActionFailure(FileActionError.busy);
      }
      final verified = queueOrigin && !oversized
          ? await session.readCompletedResultMetadata(jobId, current: current)
          : await session.jobs.readResult(jobId, oversized: oversized);
      if (!current()) return;
      artifact = verified;
      await _loadName();
    } catch (failure) {
      error = failure is FileActionFailure
          ? failure.message
          : 'This result could not be verified. Its files were retained.';
    } finally {
      hasLoaded = true;
      busy = false;
      _changed();
    }
  }

  Future<void> _loadName() async {
    resultName = null;
    nameWarning = null;
    _nameRevision = null;
    if (!oversized) {
      try {
        resultName = (await session.resultNames.read(
          jobId,
          artifact!.resultSha256,
        ))?.name;
        _nameRevision = await session.resultNames.revisionFor(jobId);
      } catch (_) {
        nameWarning = 'The saved name could not be read. Your verified result is still available.';
      }
    }
  }

  bool get needsSaveReview =>
      job?.exportKind == ExportKind.save &&
      (job?.exportState == ExportState.interrupted ||
          job?.exportCleanupPending == true);
  bool get canCheckSave =>
      job?.exportKind == ExportKind.save && job?.exportAttemptId != null;
  bool get canCancel =>
      busy &&
      !canceling &&
      const {
        ResultAction.saving,
        ResultAction.sharing,
        ResultAction.checking,
      }.contains(action);

  /// Name offered when the result has not been renamed: the original's name
  /// with the output extension and, if that would equal the original, a task
  /// suffix (see [defaultResultName]).
  String get defaultName {
    final current = job;
    final input = current == null ? null : session.jobDisplayName(current);
    return input == null
        ? 'Converted'
        : defaultResultName(
            current,
            input,
            artifact!.result.file.path.split('.').last,
          );
  }

  String normalizedName(String raw) =>
      ExportName.normalize(raw, artifact!.result.file.path.split('.').last);

  Future<void> rename(
    String reviewedName,
  ) => _perform(ResultAction.renaming, () async {
    if (oversized || nameWarning != null) {
      throw StateError('Result name unavailable');
    }
    final renamed = await session.renameResult(
      jobId: jobId,
      resultSha256: artifact!.resultSha256,
      reviewedName: reviewedName,
      extension: artifact!.result.file.path.split('.').last,
      expectedRevision: _nameRevision,
    );
    resultName = renamed.name;
    _nameRevision = renamed.revision;
    return 'Result renamed to ${renamed.name}. Existing external copies keep their names.';
  });

  Future<void> open({bool savedCopy = false}) =>
      _perform(ResultAction.opening, () async {
        await session.jobs.openResult(
          jobId,
          savedCopy: savedCopy,
          oversized: oversized,
        );
        return null;
      });

  Future<String?> rememberedFolderLabel() async {
    final platform = session.jobs.platform;
    if (platform is! RememberedDestinationPlatform) return null;
    try {
      return await (platform as RememberedDestinationPlatform)
          .rememberedFolderLabel();
    } catch (_) {
      return null;
    }
  }

  Future<void> save(
    String name, {
    SaveTarget target = SaveTarget.files,
    bool rememberFolder = false,
    bool useRememberedFolder = true,
  }) => _perform(ResultAction.saving, () async {
    final outcome = await session.jobs.saveResult(
      jobId,
      name: name,
      target: target,
      rememberFolder: rememberFolder,
      useRememberedFolder: useRememberedFolder,
      oversized: oversized,
    );
    return outcome == FileActionOutcome.saved
        ? job!.exportSystemConfirmed
              ? 'Saved to Photos.'
              : 'Copy saved and verified.'
        : 'Saving canceled. Your result is still in the app.';
  });

  Future<void> share() => _perform(ResultAction.sharing, () async {
    final outcome = await session.jobs.shareResult(jobId, oversized: oversized);
    return outcome == FileActionOutcome.canceled
        ? 'Sharing canceled. Your result is still in the app.'
        : 'Share sheet closed.';
  });

  Future<void> checkSave() => _perform(ResultAction.checking, () async {
    final status = await session.jobs.checkSavedCopy(
      jobId,
      oversized: oversized,
    );
    return switch (status) {
      SaveCheckStatus.systemConfirmed => 'Photos confirmed this save earlier. Current library availability has not been checked.',
      SaveCheckStatus.verified => 'Saved copy verified.',
      SaveCheckStatus.missing =>
        'The copy is unavailable. Check the destination before saving again.',
      SaveCheckStatus.incomplete => 'The copy is incomplete or changed. Check the destination before saving again.',
      SaveCheckStatus.unknown => 'The save is still uncertain. Check the destination before saving again.',
      SaveCheckStatus.canceled =>
        'Check canceled. The save is still uncertain.',
    };
  });

  Future<void> cancelAction() async {
    if (!canCancel) return;
    canceling = true;
    actionMessage = 'Stopping the file action safely…';
    _changed();
    try {
      await session.jobs.cancel();
    } catch (_) {
      actionMessage = 'Waiting for the file action to stop safely…';
      _changed();
    }
  }

  Future<void> _perform(
    ResultAction next,
    Future<String?> Function() run,
  ) async {
    if (actionsBlocked || _disposed || artifact == null) return;
    busy = true;
    action = next;
    actionMessage = null;
    canceling = false;
    _changed();
    try {
      if (session.isGeneratingThumbnail) await session.stopLibraryThumbnail();
      if (_disposed) return;
      if (session.isBusy) throw const FileActionFailure(FileActionError.busy);
      actionMessage = await run();
    } catch (failure) {
      if (next == ResultAction.renaming && artifact != null) {
        await _loadName();
      }
      actionMessage = failure is FileActionFailure
          ? failure.message
          : next == ResultAction.renaming
          ? 'The name changed or could not be saved. Review the current name and try again.'
          : 'The file action did not finish. Your result is still in the app.';
      if (failure is FileActionFailure &&
          failure.code == FileActionError.invalidResult) {
        artifact = null;
        error = failure.message;
      }
    } finally {
      busy = false;
      action = ResultAction.none;
      canceling = false;
      _changed();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    previewAllowed = false;
    super.dispose();
  }
}
