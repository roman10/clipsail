import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../diagnostics/startup_timing.dart';
import '../reviews/review_requests.dart';
import '../inputs/input_controller.dart';
import '../platform/inbound_platform.dart';
import '../inputs/batch_input_platform.dart';
import '../features/batch/batch_plan.dart';
import '../queue/queue_controller.dart';
import '../profiles/preset_store.dart';
import '../results/result_name_store.dart';
import '../queue/queue_store.dart';
import '../queue/queue_record.dart';
import 'feature_policy.dart';
import '../inputs/input_platform.dart';
import '../inputs/input_store.dart';
import '../inputs/selected_source.dart';
import '../features/configure/conversion_plan.dart';
import '../features/configure/audio_conversion_plan.dart';
import '../features/configure/source_profile.dart';
import '../jobs/job_record.dart';
import '../jobs/compression_preset.dart';
import '../jobs/job_controller.dart';
import '../jobs/job_store.dart';
import '../jobs/result_deletion_store.dart';
import '../media/ffmpeg_media_engine.dart';
import '../media/ffmpeg_runtime.dart';
import '../storage/storage_budget.dart';
import '../storage/application_support_root.dart';
import '../media/media_engine.dart';
import '../media/media_filmstrip.dart';
import '../media/result_artifact.dart';
import '../media/result_thumbnail.dart';
import '../media/result_thumbnail_verifier.dart';
import '../storage/result_thumbnail_store.dart';
import '../media/compression_sample.dart';
import '../features/configure/compression_sample_lease.dart';
import '../storage/compression_sample_store.dart';
import '../platform/media_platform.dart';
import '../platform/processing_lifecycle.dart';
import '../storage/cache_maintenance.dart';
import '../storage/input_retention_store.dart';
import '../commerce/commerce_controller.dart';
import '../commerce/entitlement_verifier.dart';
import '../commerce/store_contract.dart';
import '../commerce/native_store.dart';
import '../commerce/commerce_configuration.dart';

export '../inputs/selected_source.dart';

enum AcquisitionState { idle, acquiring, inspecting, ready, canceled, failed }

bool _currentStorePro(CommerceController? commerce, DateTime Function() clock) {
  final proof = commerce?.lastVerification;
  if (!CommerceConfiguration.current.permitsVerifiedStoreAccess ||
      commerce?.entitlementStatus != EntitlementStatus.active ||
      proof == null ||
      proof.source != EntitlementSource.platformCurrent ||
      proof.status != EntitlementStatus.active) {
    return false;
  }
  final expiry = proof.graceExpiresAt ?? proof.storeExpiresAt;
  return expiry == null || expiry.isAfter(clock().toUtc());
}

class QueueReselectionFailure implements Exception {
  const QueueReselectionFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Application-scoped owner: navigation never creates another native operation.
/// Only verified private imports may become selected sources.
class ConverterSession extends ChangeNotifier {
  ConverterSession({
    required this.inputs,
    required this.jobs,
    required this.engine,
    DateTime Function()? clock,
    FeaturePolicy? features,
    this.commerce,
    BatchInputPlatform? batchInputs,
    bool Function()? foregroundCheck,
    Future<int> Function()? availableBytes,
    MediaFilmstrip? previewFilmstrip,
    ResultThumbnailGenerator? thumbnailGenerator,
    Future<Directory> Function()? thumbnailTemporaryDirectory,
  }) : _thumbnailTemporaryDirectory =
           thumbnailTemporaryDirectory ?? getTemporaryDirectory,
       _thumbnailGenerator = thumbnailGenerator ?? ResultThumbnailGenerator(),
       _previewFilmstrip = previewFilmstrip ?? MediaFilmstrip(),
       _clock = clock ?? DateTime.now,
       features =
           features ??
           FeaturePolicy(
             internalProEnabled: const bool.fromEnvironment(
               'CLIPSAIL_INTERNAL_PRO',
             ),
             currentVerifiedPro: commerce == null
                 ? null
                 : () => _currentStorePro(commerce, clock ?? DateTime.now),
           ),
       batchInputs = batchInputs ?? MethodBatchInputPlatform(),
       _foregroundCheck = foregroundCheck ?? (() => true),
       _availableBytes =
           availableBytes ??
           (() => FfmpegRuntime().availableBytes(inputs.store.root)) {
    inputs.addListener(_changed);
    jobs.addListener(_jobChanged);
    queue = QueueController(
      store: QueueStore(Directory('${inputs.store.root.path}/queue')),
      jobs: jobs,
      features: this.features,
      canContinue: () => !_disposed && !_paidRevoked && _foregroundCheck(),
      admitPaidWork: () async {
        await _freshAdmission(requiredFeatures: {AppFeature.batch});
      },
    );
    queue.addListener(_changed);
    presetStore = PresetStore(
      Directory('${inputs.store.root.path}/profiles'),
      policy: this.features,
      admitPaidWork: () async {
        await _freshAdmission(requiredFeatures: {AppFeature.savedPresets});
      },
    );
    resultNames = ResultNameStore(inputs.store.root);
    maintenance = CacheMaintenance(
      inputs.store.root,
      isBusy: () => _mediaBusy,
      selectedInputs: () => _sources.map((source) => source.input.file.path),
    );
    reviews = ReviewRequests(
      File('${inputs.store.root.path}/review-policy-v1.json'),
    );
    retention = InputRetentionStore(
      inputs.store.root,
      isBusy: () => _mediaBusy,
      selectedInputs: () => _sources.map((source) => source.input.file.path),
      clock: _clock,
    );
    commerce?.addListener(_commerceChanged);
  }

  late final ReviewRequests reviews;
  final Set<String> _reviewRunning = {}, _reviewCompleted = {};
  Future<void> considerReview(
    String id,
    ResultArtifact verified,
    bool Function() routeCurrent,
  ) async {
    if (!_reviewCompleted.remove(id)) return;
    bool current() =>
        !_disposed &&
        _foregroundCheck() &&
        routeCurrent() &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    // Library previews restart as Result dismisses and hold the app owner;
    // withAppTools silently refuses a busy owner, which would lose this
    // once-only attempt and its completion count. Like Start, the review
    // preempts that optional work, at each of its owner acquisitions (the
    // previews may restart during the native prepare in between).
    Future<void> idle(Future<void> Function() body) async {
      if (hasPreemptibleThumbnail) await stopLibraryThumbnail();
      await withAppTools(body);
    }

    await reviews.consider(
      id,
      canPresent: current,
      idle: idle,
      verify: () async {
        final job = jobs.retainedRecords
            .where((job) => job.id == id)
            .firstOrNull;
        // ResultController already performed the full receipt/byte verification.
        // Reuse that immutable snapshot; optional review must not hash large media
        // again or open an engine/provider while the user returns to Library.
        return job?.state == JobState.completed &&
            verified.disposition == ArtifactDisposition.completed &&
            job!.resultSha256 == verified.resultSha256 &&
            job.resultBytes == verified.result.bytes &&
            job.resultPath == jobs.store.relative(verified.result.file.path);
      },
    );
  }

  final Future<Directory> Function() _thumbnailTemporaryDirectory;
  final ResultThumbnailGenerator _thumbnailGenerator;
  final MediaFilmstrip _previewFilmstrip;
  final FeaturePolicy features;

  /// Owned by this session. Durable job snapshots never restore its authority.
  final CommerceController? commerce;
  bool _paidRevoked = false;

  void _commerceChanged() {
    if (_disposed) return;
    final status = commerce?.entitlementStatus;
    final proof = commerce?.lastVerification;
    // Google empty current ownership cannot distinguish expiry, refund, or an
    // account switch. It permits no subsequent paid starts, without inventing
    // a revocation reason or canceling the active native operation.
    final googleOwnershipMissing =
        status == EntitlementStatus.none &&
        proof != null &&
        proof.status == EntitlementStatus.none &&
        proof.platform == StorePlatform.google &&
        proof.source == EntitlementSource.platformCurrent;
    if (status == EntitlementStatus.refunded ||
        status == EntitlementStatus.revoked ||
        googleOwnershipMissing) {
      _paidRevoked = true;
      jobs.invalidatePaidAdmissions();
      // Preserve active work and all results; only subsequent starts halt.
      if (queue.record != null) queue.setStopAfterCurrent(true).ignore();
    }
    _changed();
  }

  Future<EntitlementSnapshot> _freshAdmission({
    Set<AppFeature> requiredFeatures = const {},
    Iterable<JobRequest> requests = const [],
  }) async {
    final needed = {...requiredFeatures};
    for (final request in requests) {
      FeaturePolicy.validateRequest(request);
      needed.addAll(FeaturePolicy.requestFeatures(request));
    }
    final paid = needed.any(FeaturePolicy.proFeatures.contains);
    if (!paid) {
      return EntitlementSnapshot(
        evidence: EntitlementEvidence.free,
        admittedAt: _clock().toUtc(),
      );
    }
    if (_disposed) throw const FeatureUnavailable();
    if (features.communityBuild) {
      return EntitlementSnapshot(
        evidence: EntitlementEvidence.communityBuild,
        admittedAt: _clock().toUtc(),
      );
    }
    if (!features.storeAdmissionEnabled) {
      throw const FeatureUnavailable();
    }
    final store = commerce;
    final verified = store != null && await store.refreshForAdmission();
    if (_disposed) throw const FeatureUnavailable();
    if (!verified && !features.internalPreviewAllowed) {
      throw const FeatureUnavailable();
    }
    for (final feature in needed) {
      features.require(feature);
    }
    if (verified && _currentStorePro(store, _clock)) {
      _paidRevoked = false;
      final proof = store.lastVerification!;
      final expiry = proof.platform == StorePlatform.apple
          ? proof.graceExpiresAt ?? proof.storeExpiresAt
          : null;
      return EntitlementSnapshot(
        evidence: EntitlementEvidence.verifiedStore,
        admittedAt: _clock().toUtc(),
        expiresAt: expiry,
      );
    }
    if (!features.internalPreviewAllowed) throw const FeatureUnavailable();
    _paidRevoked = false;
    return EntitlementSnapshot(
      evidence: EntitlementEvidence.internalPreview,
      admittedAt: _clock().toUtc(),
    );
  }

  final BatchInputPlatform batchInputs;
  final bool Function() _foregroundCheck;
  final Future<int> Function() _availableBytes;
  Future<int> batchAvailableBytes() => _availableBytes();
  late final QueueController queue;
  late final PresetStore presetStore;
  late final ResultNameStore resultNames;

  Future<ResultName> renameResult({
    required String jobId,
    required String resultSha256,
    required String reviewedName,
    required String extension,
    required int? expectedRevision,
  }) async {
    if (isBusy || _disposed) throw const MediaFailure(MediaError.busy);
    ResultName? renamed;
    await withAppTools(() async {
      final verified = await jobs.readResult(jobId);
      if (verified.resultSha256 != resultSha256 ||
          verified.result.file.path.split('.').last != extension) {
        throw StateError(
          'The result changed. Review it again before renaming.',
        );
      }
      renamed = await resultNames.rename(
        jobId: jobId,
        resultSha256: resultSha256,
        reviewedName: reviewedName,
        extension: extension,
        expectedRevision: expectedRevision,
      );
    });
    return renamed ?? (throw const MediaFailure(MediaError.busy));
  }

  final _sources = <SelectedSource>[];
  List<SelectedSource> get sources => List.unmodifiable(_sources);
  final acquisitionIssues = <String>[];
  bool _queueOwned = false;
  Future<void>? _queueWork;
  String? _batchInputId;
  Future<void> Function(String)? _cancelBatchInput;
  InputProgress _batchProgress = const InputProgress(
    InputPhase.choosing,
    0,
    null,
  );
  InputProgress get inputProgress =>
      _batchInputId == null ? inputs.progress : _batchProgress;
  String? queueMessage;
  String? get queueWaitReason => queue.record?.hasWaiting != true
      ? null
      : !_foregroundCheck()
      ? 'Keep ClipSail open, then tap Continue to start the next file.'
      : queue.record!.stopAfterCurrent
      ? 'Stopped after the current file. Tap Continue when ready.'
      : 'Waiting for you to start or continue the queue.';
  void _selectSources(Iterable<SelectedSource> value) {
    _sources
      ..clear()
      ..addAll(value);
    _source = _sources.firstOrNull;
  }

  void removeSource(String attempt) {
    if (isBusy) return;
    _selectSources(_sources.where((s) => s.input.attempt != attempt).toList());
    _changed();
  }

  final InputController inputs;
  final JobController jobs;
  final MediaEngine engine;
  late final CacheMaintenance maintenance;
  late final InputRetentionStore retention;
  final DateTime Function() _clock;
  final _retainedInputs = <String, InputRetentionStatus>{};
  Timer? _retentionTimer;
  bool _retaining = false;

  /// The provider's display name for a job's staged input while that input is
  /// still retained. Presentation only; job records do not store names yet.
  String? inputDisplayName(JobRecord job) => jobDisplayName(job);

  InputRetentionStatus? retainedInputStatus(JobRecord job) {
    final attempt = RegExp(
      r'^inputs/import-([A-Za-z0-9-]{8,120})/source\.media$',
    ).firstMatch(job.inputPath)?.group(1);
    final status = _retainedInputs[attempt];
    if (status == null || status.expired) return status;
    final shared = jobs.retainedRecords.where(
      (other) => other.inputPath == job.inputPath,
    );
    var deadline = status.expiresAt;
    for (final other in shared) {
      final protection = other.createdAt.toUtc().add(
        InputRetentionStore.lifetime,
      );
      if (protection.isAfter(deadline)) deadline = protection;
    }
    return InputRetentionStatus(deadline);
  }

  Future<void> _refreshRetentionStatus() async {
    final attempts = <String>{
      ...inputs.entries.map((input) => input.attempt),
      ..._sources.map((source) => source.input.attempt),
    };
    for (final job in jobs.retainedRecords) {
      final match = RegExp(
        r'^inputs/import-([A-Za-z0-9-]{8,120})/source\.media$',
      ).firstMatch(job.inputPath);
      if (match != null) attempts.add(match.group(1)!);
    }
    for (final attempt in attempts) {
      try {
        final value = await retention.status(attempt);
        if (value != null) _retainedInputs[attempt] = value;
      } catch (_) {
        _retentionWarning();
      }
    }
  }

  Future<void>? _retentionWork;
  Future<void> maintainRetention() {
    if (_disposed || isBusy) return Future.value();
    return _retentionWork = _maintainRetention();
  }

  Future<void> _maintainRetention() async {
    _retaining = true;
    _changed();
    try {
      final recovered = await retention.recover();
      for (final input in inputs.entries) {
        final status = await retention.status(input.attempt);
        if (status?.expired != true) await retention.track(input);
      }
      final sweep = await retention.sweep();
      await startupTiming.phase(StartupStage.temporaryInventory,
        () => maintenance.expireTemporary(_clock()),
      );
      if (recovered.retained + sweep.retained > 0) {
        _retentionWarning();
      }
    } catch (_) {
      _retentionWarning();
    } finally {
      try {
        await _refreshRetentionStatus();
      } catch (_) {
        _retentionWarning();
      }
      _retaining = false;
      _changed();
    }
  }

  void _retentionWarning() {
    const warning =
        'Some private storage could not be checked for expiry. Its files were retained.';
    if (!warnings.contains(warning)) warnings.add(warning);
  }

  SelectedSource? _source;
  SelectedSource? get source => _source;
  AcquisitionState acquisition = AcquisitionState.idle;
  String? message;
  final warnings = <String>[];
  bool _disposed = false;
  Future<void>? _acquisition;
  bool _acquiring = false;
  bool _cancelRequested = false;
  bool _acquisitionAdmissionPending = false;
  bool _converting = false;
  bool _conversionCancelRequested = false;
  Future<void>? _conversion;
  String? _jobId;
  ConversionResult? result;
  MediaError? conversionError;
  String? conversionMessage;
  bool get isConverting => _converting;

  /// Pending work excludes completed and interrupted members. The current
  /// conversion is counted once, independently of its queue membership.
  int get waitingQueueCount =>
      queue.record?.count(QueueMemberState.waiting) ?? 0;
  int get activeWorkCount =>
      isConverting ||
          (queue.isRunning &&
              (queue.record?.count(QueueMemberState.running) ?? 0) > 0)
      ? 1
      : 0;
  int get pendingWorkCount => waitingQueueCount + activeWorkCount;
  String? jobDisplayName(JobRecord job) {
    for (final input in [..._sources.map((s) => s.input), ...inputs.entries]) {
      if (jobs.store.relative(input.file.path) == job.inputPath &&
          input.displayName != null) {
        return input.displayName;
      }
    }
    return null;
  }

  JobRecord? get currentJob =>
      jobs.retainedRecords.where((job) => job.id == _jobId).firstOrNull;
  bool _toolsOpen = false;
  bool get _mediaBusy =>
      _acquiring ||
      _converting ||
      _queueOwned ||
      queue.isRunning ||
      inputs.isBusy ||
      jobs.isRunning;
  bool get isBusy => _toolsOpen || _retaining || _mediaBusy;

  /// Metadata-only reads may coexist with this session's Queue encoder, never
  /// with import, retention, app tools, standalone conversion or file actions.
  bool get canReadCompletedResultMetadata =>
      !_disposed &&
      !_toolsOpen &&
      !_retaining &&
      !_acquiring &&
      !_converting &&
      !inputs.isBusy &&
      jobs.canReadCompletedResultMetadata &&
      (!isBusy || (_queueOwned && queue.isRunning));

  Future<ResultArtifact> readCompletedResultMetadata(
    String jobId, {
    required bool Function() current,
  }) async {
    if (!canReadCompletedResultMetadata || !current()) {
      throw const FileActionFailure(FileActionError.busy);
    }
    return jobs.readCompletedResultMetadata(
      jobId,
      current: () => canReadCompletedResultMetadata && current(),
    );
  }

  /// Own an app-tools route, including preparation, confirmation and native actions.
  /// The collector checks media owners separately so this lease cannot deny its
  /// own work. Other product commands still see isBusy and cannot start.
  Future<void> withStorage(Future<void> Function() show) => withAppTools(show);

  Future<void> withAppTools(Future<void> Function() show) async {
    if (isBusy || _disposed) return;
    _toolsOpen = true;
    _changed();
    try {
      await show();
    } finally {
      _toolsOpen = false;
      _changed();
    }
  }

  CompressionSampleLease? _sampleLease;

  void sampleLifecycleChanged(AppLifecycleState state) {
    _thumbnailForeground = state == AppLifecycleState.resumed;
    if (state != AppLifecycleState.resumed) {
      _sampleLease?.background();
      stopLibraryThumbnail().ignore();
    }
  }

  Future<void> withCompressionSample(
    ConversionPlan reviewed,
    Future<void> Function(CompressionSampleLease) show,
  ) async {
    if (commerce == null) {
      features.require(AppFeature.compressionPreview);
      features.requireRequest(reviewed.request);
    }
    if (isBusy || _disposed || !reviewed.matches(source)) {
      throw const MediaFailure(MediaError.busy);
    }
    final lifecycle = jobs.lifecycle;
    if (lifecycle == null || engine is! CompressionSampleEngine) {
      throw const MediaFailure(MediaError.lifecycleUnavailable);
    }
    await withAppTools(() async {
      CompressionSampleLease? operationLease;
      var generationAdmitted = false;
      Future<File> verify() async {
        if (_disposed || !_foregroundCheck() || !reviewed.matches(source)) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
        if (!generationAdmitted) {
          await _freshAdmission(
            requiredFeatures: {AppFeature.compressionPreview},
            requests: [reviewed.request],
          );
          generationAdmitted =
              operationLease?.state == CompressionSampleState.generating;
        }
        FeaturePolicy.validateRequest(reviewed.request);
        final input = await inputs.store.read(reviewed.source.input.attempt);
        if (input.sha256 != reviewed.source.input.sha256 ||
            input.bytes != reviewed.source.input.bytes ||
            input.file.path != reviewed.source.input.file.path ||
            input.kind != reviewed.source.input.kind ||
            !reviewed.matches(source) ||
            _disposed) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
        final capabilities = await engine.initialize();
        ConversionPlan.fromRequest(
          source: reviewed.source,
          capabilities: capabilities,
          encoder: reviewed.video.encoder,
          request: reviewed.request,
        );
        if (_disposed || !reviewed.matches(source)) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
        return input.file;
      }

      final lease = CompressionSampleLease(
        reviewed: reviewed,
        engine: engine,
        lifecycle: lifecycle,
        store: CompressionSampleStore(inputs.store.root),
        verify: verify,
        isForeground: () => !_disposed && _foregroundCheck(),
      );
      operationLease = lease;
      _sampleLease = lease;
      try {
        await verify();
        if (!_disposed) await show(lease);
      } finally {
        await lease.close();
        if (identical(_sampleLease, lease)) _sampleLease = null;
      }
    });
  }

  bool _previewActive = false;

  /// Setup's filmstrip holds the operation owner (so Start waits for it).
  /// Presentation only: it lets Setup say why Start is unavailable.
  bool get isPreparingPreview => _previewActive;

  /// Ephemeral previews share the same operation owner as import and encode.
  Future<List<Uint8List>> previewFrames(SelectedSource reviewed) async {
    if (isBusy || _disposed || !identical(reviewed, source)) return const [];
    List<Uint8List> frames = const [];
    await withAppTools(() async {
      // Set before the first await and cleared before the owner releases and
      // notifies, so every rebuild sees the same state as isBusy.
      _previewActive = true;
      try {
        final verified = await inputs.store.read(reviewed.input.attempt);
        if (!identical(reviewed, source) ||
            verified.sha256 != reviewed.input.sha256 ||
            verified.bytes != reviewed.input.bytes) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
        frames = await _previewFilmstrip.extract(
          input: verified.file,
          temporaryRoot: await getTemporaryDirectory(),
        );
        if (!identical(reviewed, source)) frames = const [];
      } finally {
        _previewActive = false;
      }
    });
    return frames;
  }

  Future<void>? _thumbnailWork;
  Timer? _thumbnailDeadline;
  bool _thumbnailActive = false;
  bool _thumbnailToolsOwned = false;

  /// Only the optional preview's *current* tools lease may be preempted.
  /// Cleared inside show/finally, before withAppTools releases and notifies.
  bool get hasPreemptibleThumbnail =>
      !_disposed &&
      _thumbnailToolsOwned &&
      _toolsOpen &&
      !_mediaBusy &&
      !_retaining;
  bool _thumbnailForeground = true;
  int _thumbnailEpoch = 0;
  int get thumbnailEpoch => _thumbnailEpoch;
  bool get isGeneratingThumbnail => _thumbnailActive;

  Future<void> stopLibraryThumbnail() async {
    // This timer only requests cancellation; removing it never releases the
    // tools/media lease or the work future, which still drain below.
    _thumbnailDeadline?.cancel();
    _thumbnailDeadline = null;
    _thumbnailEpoch++;
    if (_thumbnailActive) {
      _thumbnailActive = false;
      try {
        if (_thumbnailToolsOwned) await _thumbnailGenerator.cancel();
      } catch (_) {
        /* Drain below. */
      }
    }
    await _thumbnailWork;
  }

  /// Only the saved output is read. Read-only receipt verification must succeed
  /// both before a cache hit and after native extraction, without job recovery.
  Future<Uint8List?> libraryThumbnail(
    JobRecord reviewed,
    bool Function() wanted,
  ) async {
    if (isBusy ||
        _disposed ||
        !_thumbnailForeground ||
        _thumbnailWork != null ||
        !wanted()) {
      return null;
    }
    final cache = ResultThumbnailStore(inputs.store.root);
    Uint8List? image;
    bool current() =>
        _thumbnailActive &&
        _thumbnailForeground &&
        !_disposed &&
        _foregroundCheck() &&
        wanted();
    final verifier = ResultThumbnailVerifier(
      check: () {
        if (!current()) throw const MediaFailure(MediaError.canceled);
      },
    );
    Future<ResultArtifact> verify() async {
      if (!current()) throw const MediaFailure(MediaError.canceled);
      final job = await jobs.store.load(reviewed.id);
      if (job.state != JobState.completed ||
          job.historyRemoved ||
          job.resultDeletionPending ||
          job.resultSha256 != reviewed.resultSha256 ||
          job.resultPath != reviewed.resultPath ||
          job.resultBytes != reviewed.resultBytes ||
          jsonEncode(job.actual?.toJson()) !=
              jsonEncode(reviewed.actual?.toJson()) ||
          job.sourceSha256 != reviewed.sourceSha256 ||
          job.sourceBytes != reviewed.sourceBytes ||
          jsonEncode(job.request.toJson()) !=
              jsonEncode(reviewed.request.toJson())) {
        throw const FormatException('Library result changed');
      }
      final artifact = await jobs.store.artifact(
        job,
        hashFile: verifier.hash,
        check: verifier.checkCurrent,
      );
      if (!current() ||
          artifact == null ||
          artifact.resultSha256 != job.resultSha256 ||
          jobs.store.relative(artifact.result.file.path) != job.resultPath ||
          artifact.result.bytes != job.resultBytes ||
          jsonEncode(artifact.result.media.toJson()) !=
              jsonEncode(job.actual?.toJson()) ||
          artifact.result.media.video == null) {
        throw const FormatException('Library result unavailable');
      }
      return artifact;
    }

    _thumbnailActive = true;
    final deadline = _thumbnailDeadline = Timer(
      const Duration(seconds: 5),
      () => stopLibraryThumbnail().ignore(),
    );
    final work = withAppTools(() async {
      _thumbnailToolsOwned = true;
      var scratchOwned = false;
      try {
        final artifact = await verify();
        image = await cache.read(artifact.resultSha256);
        if (image == null) {
          await cache.prepare(artifact.resultSha256);
          if (!current()) return;
          final output = cache.scratch(artifact.resultSha256);
          if (await FileSystemEntity.type(output.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            return;
          }
          scratchOwned = true;
          final generated = await _thumbnailGenerator.generate(
            artifact,
            output,
            current,
          );
          verifier.nativeReadCompleted();
          await verify();
          if (!current()) return;
          StorageBudget.require(
            await _availableBytes(),
            StorageBudget.reserveBytes + ResultThumbnailStore.maximumEntryBytes,
          );
          await cache.write(artifact.resultSha256, generated, current: current);
          image = generated;
        }
        await verify();
        if (!current()) image = null;
      } catch (_) {
        // A derived preview can fail independently; preserve jobs and originals.
        image = null;
      } finally {
        if (scratchOwned) {
          try {
            await cache.removeScratch(reviewed.resultSha256!);
          } catch (_) {
            /* Retain unknown storage. */
          }
        }
        _thumbnailToolsOwned = false;
      }
    });
    _thumbnailWork = work;
    try {
      await work;
      return current() ? image : null;
    } finally {
      deadline.cancel();
      if (identical(_thumbnailDeadline, deadline)) _thumbnailDeadline = null;
      _thumbnailActive = false;
      _thumbnailWork = null;
      _changed();
    }
  }

  /// Memory previews may survive processing, but never a changed/expired source.
  bool queueThumbnailEligible(JobRecord job) {
    if (queue.record?.members.any(
          (m) => m.jobId == job.id && m.state == QueueMemberState.removed,
        ) ==
        true) {
      return false;
    }
    if (job.historyRemoved ||
        job.resultDeletionPending ||
        job.state == JobState.deleted) {
      return false;
    }
    if (job.state == JobState.completed) {
      return job.request.operation == JobOperation.video;
    }
    final status = retainedInputStatus(job);
    return status != null &&
        !status.expired &&
        _clock().toUtc().isBefore(status.expiresAt);
  }

  /// A source thumbnail is not a result artifact. No result cache receipt grants
  /// input access: re-read the staged receipt and retention under the app owner.
  Future<Uint8List?> queueThumbnail(
    JobRecord reviewed,
    bool Function() wanted,
  ) async {
    if (reviewed.state == JobState.completed) {
      return libraryThumbnail(reviewed, wanted);
    }
    if (isBusy ||
        _disposed ||
        !_thumbnailForeground ||
        _thumbnailWork != null ||
        !wanted() ||
        !queueThumbnailEligible(reviewed)) {
      return null;
    }
    final attempt = RegExp(
      r'^inputs/import-([A-Za-z0-9-]{8,120})/source\.media$',
    ).firstMatch(reviewed.inputPath)?.group(1);
    if (attempt == null) return null;
    Uint8List? image;
    Directory? scratch;
    bool current() =>
        _thumbnailActive &&
        !_disposed &&
        _thumbnailForeground &&
        _foregroundCheck() &&
        wanted() &&
        queueThumbnailEligible(reviewed);
    final verifier = ResultThumbnailVerifier(
      check: () {
        if (!current()) throw const MediaFailure(MediaError.canceled);
      },
    );
    Future<StagedInput> verify() async {
      verifier.checkCurrent();
      final job = await jobs.store.load(reviewed.id);
      if (job.historyRemoved ||
          job.resultDeletionPending ||
          job.state == JobState.deleted ||
          job.state == JobState.completed ||
          job.inputPath != reviewed.inputPath ||
          job.sourceBytes != reviewed.sourceBytes ||
          job.sourceSha256 != reviewed.sourceSha256 ||
          jsonEncode(job.request.toJson()) !=
              jsonEncode(reviewed.request.toJson())) {
        throw const FormatException('Queue input changed');
      }
      Future<void> verifyRetention() async {
        final status = await retention.verifyIdentity(
          attempt,
          bytes: reviewed.sourceBytes,
          sha256: reviewed.sourceSha256,
        );
        if (status.expired || !_clock().toUtc().isBefore(status.expiresAt)) {
          throw const FormatException('Queue input expired');
        }
        verifier.checkCurrent();
      }

      await verifyRetention();
      final input = await inputs.store.read(
        attempt,
        hashFile: verifier.hash,
        check: verifier.checkCurrent,
      );
      await verifyRetention();
      if (jobs.store.relative(input.file.path) != reviewed.inputPath ||
          input.bytes != reviewed.sourceBytes ||
          input.sha256 != reviewed.sourceSha256) {
        throw const FormatException('Queue receipt changed');
      }
      verifier.checkCurrent();
      return input;
    }

    _thumbnailActive = true;
    final deadline = _thumbnailDeadline = Timer(
      const Duration(seconds: 5),
      () => stopLibraryThumbnail().ignore(),
    );
    final work = withAppTools(() async {
      _thumbnailToolsOwned = true;
      try {
        final input = await verify();
        // Scratch only, outside input/result/cache authority; always remove our
        // fresh directory after the generator and native cancellation drain.
        final temporary = await _thumbnailTemporaryDirectory();
        if (!current() ||
            await FileSystemEntity.type(temporary.path, followLinks: false) !=
                FileSystemEntityType.directory) {
          return;
        }
        scratch = await temporary.createTemp('queue-thumbnail-');
        image = await _thumbnailGenerator.generateInput(
          input.file,
          File('${scratch!.path}/frame.jpg'),
          current,
        );
        verifier.nativeReadCompleted();
        await verify();
        if (!current()) image = null;
      } catch (_) {
        image = null;
      } finally {
        try {
          await scratch?.delete(recursive: true);
        } catch (_) {
          /* Retain unknown scratch. */
        }
        _thumbnailToolsOwned = false;
      }
    });
    _thumbnailWork = work;
    try {
      await work;
      return current() ? image : null;
    } finally {
      deadline.cancel();
      if (identical(_thumbnailDeadline, deadline)) _thumbnailDeadline = null;
      _thumbnailActive = false;
      _thumbnailWork = null;
      _changed();
    }
  }

  bool get isAcquiring => _acquiring;

  static Future<ConverterSession> open() =>
      startupTiming.phase(StartupStage.startup, _open);

  static Future<ConverterSession> _open() async {
    final root = await startupTiming.phase(StartupStage.supportRoot, () async =>
      canonicalApplicationSupportRoot(await getApplicationSupportDirectory()),
    );
    final engine = FfmpegMediaEngine();
    final commerce = createNativeCommerce();
    final features = FeaturePolicy(
      internalProEnabled: const bool.fromEnvironment('CLIPSAIL_INTERNAL_PRO'),
      currentVerifiedPro: commerce == null
          ? null
          : () => _currentStorePro(commerce, DateTime.now),
    );
    final session = ConverterSession(
      inputs: InputController(InputStore(root), MethodInputPlatform()),
      jobs: JobController(
        JobStore(root),
        engine,
        platform: MethodResultPlatform(),
        lifecycle: NativeProcessingLifecycle(),
        admitSource: (media, bytes, request) => checkSourceProfile(
          media,
          bytes: bytes,
          audioOnly: request.operation == JobOperation.audio,
        ),
        admitRequest: features.requireRequest,
      ),
      engine: engine,
      commerce: commerce,
      features: features,
      foregroundCheck: () =>
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    );
    try {
      await session.initialize();
      return session;
    } catch (_) {
      session.dispose();
      rethrow;
    }
  }

  Future<void> initialize() async {
    // Billing availability never blocks free input/result recovery.
    final billing = commerce;
    if (billing != null) billing.initialize().ignore();
    var expiryRetained = false;
    try {
      expiryRetained = (await startupTiming.phase(
        StartupStage.retentionRecovery, retention.recover,
      )).retained > 0;
    } catch (_) {
      expiryRetained = true;
    }
    final retained = await startupTiming.phase(
      StartupStage.trashRecovery, maintenance.recoverTrash,
    );
    await startupTiming.phase(StartupStage.inputs, inputs.initialize);
    await startupTiming.phase(StartupStage.jobs, jobs.initialize);
    String? queueWarning;
    try {
      await startupTiming.phase(StartupStage.queue, queue.initialize);
    } catch (_) {
      queueWarning =
          'The saved queue could not be read. Jobs and results were retained.';
    }
    warnings
      ..clear()
      ..addAll(inputs.warnings)
      ..addAll(jobs.store.warnings);
    if (queueWarning != null) warnings.add(queueWarning);
    if (expiryRetained) _retentionWarning();
    if (retained > 0) {
      warnings.add(
        'Some earlier storage cleanup could not finish. Its private files were retained.',
      );
    }
    await startupTiming.phase(StartupStage.finalRetention, maintainRetention);
    _retentionTimer ??= Timer.periodic(
      const Duration(hours: 1),
      (_) => maintainRetention().ignore(),
    );
  }

  Future<void> acquire(InputKind kind, {bool append = false}) {
    if (append && commerce == null) features.require(AppFeature.batch);
    if (append && _sources.length >= 20) return Future.value();
    if (isBusy || _disposed) return Future.value();
    return _acquisition = _acquire(kind, append: append);
  }

  Future<void> _acquire(InputKind kind, {required bool append}) async {
    _acquiring = true;
    _cancelRequested = false;
    acquisition = AcquisitionState.acquiring;
    acquisitionIssues.clear();
    message = null;
    _changed();
    try {
      if (append && commerce != null) {
        _acquisitionAdmissionPending = true;
        try {
          await _freshAdmission(requiredFeatures: {AppFeature.batch});
        } finally {
          _acquisitionAdmissionPending = false;
        }
        if (_cancelRequested || _disposed) {
          throw const MediaFailure(MediaError.canceled);
        }
      }
      final input = await inputs.acquire(kind);
      if (input == null || _cancelRequested) {
        acquisition = AcquisitionState.canceled;
        message = 'Import canceled. Your original and earlier selection are unchanged.';
        return;
      }
      try {
        await retention.track(input);
        final status = await retention.status(input.attempt);
        if (status != null) _retainedInputs[input.attempt] = status;
      } catch (_) {
        _retentionWarning();
      }
      acquisition = AcquisitionState.inspecting;
      _changed();
      final media = await engine.probe(input.file.path);
      if (_cancelRequested) {
        acquisition = AcquisitionState.canceled;
        message = 'Import canceled. Your earlier selection is unchanged.';
        return;
      }
      _selectSources([if (append) ..._sources, SelectedSource(input, media)]);
      acquisition = AcquisitionState.ready;
    } catch (error) {
      acquisition = _cancelRequested
          ? AcquisitionState.canceled
          : AcquisitionState.failed;
      message = _cancelRequested
          ? 'Import canceled. Your earlier selection is unchanged.'
          : switch (error) {
              InputFailure() => error.message,
              MediaFailure() => error.message,
              FileSystemException() =>
                'The imported copy could not be read. Select the file again.',
              _ => 'The file could not be inspected. Select another file or try again.',
            };
    } finally {
      _acquiring = false;
      _changed();
    }
  }

  // Warm inbound adoption bypasses InputController.acquire. Keep only copies
  // actually verified/reviewed here so replacing the selection preserves history.
  final _reviewedImportedCopies = <String, StagedInput>{};

  /// Explicit local history, not a pending share inbox. Dismissing a delivery
  /// does not delete its verified private copy or its existing retention policy.
  List<StagedInput> get importedCopies {
    final copies = <String, StagedInput>{};
    for (final input in [
      ..._sources.map((s) => s.input),
      ..._reviewedImportedCopies.values,
      ...inputs.entries,
    ]) {
      final status = _retainedInputs[input.attempt];
      if (status?.expired == true ||
          (status != null && !status.expiresAt.isAfter(_clock()))) {
        continue;
      }
      copies.putIfAbsent(input.attempt, () => input);
    }
    return List.unmodifiable(copies.values);
  }

  /// Review only an explicitly chosen retained copy. No provider is reopened,
  /// retention renewed, or job created; the caller still chooses a task/Start.
  Future<void> reviewImportedCopy(
    StagedInput reviewed, {
    required bool Function() current,
  }) {
    if (isBusy ||
        _disposed ||
        !_foregroundCheck() ||
        !current() ||
        !importedCopies.any((input) => identical(input, reviewed))) {
      return Future.value();
    }
    return _acquisition = _reviewImportedCopy(reviewed, current: current);
  }

  Future<void> _reviewImportedCopy(
    StagedInput reviewed, {
    required bool Function() current,
  }) async {
    final previous = source;
    final previousSources = List<SelectedSource>.of(_sources);
    bool requestCurrent() =>
        !_disposed &&
        !_cancelRequested &&
        _foregroundCheck() &&
        current() &&
        identical(source, previous) &&
        _sources.length == previousSources.length &&
        List.generate(
          _sources.length,
          (i) => identical(_sources[i], previousSources[i]),
        ).every((v) => v);
    void checkCurrent() {
      if (!requestCurrent()) throw const MediaFailure(MediaError.canceled);
    }

    _acquiring = true;
    _cancelRequested = false;
    acquisition = AcquisitionState.inspecting;
    message = null;
    _changed();
    try {
      checkCurrent();
      final input = await inputs.store.read(
        reviewed.attempt,
        check: checkCurrent,
      );
      checkCurrent();
      if (input.attempt != reviewed.attempt ||
          input.file.path != reviewed.file.path ||
          input.kind != reviewed.kind ||
          input.bytes != reviewed.bytes ||
          input.sha256 != reviewed.sha256 ||
          input.displayName != reviewed.displayName) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      final retained = await retention.verifyIdentity(
        input.attempt,
        bytes: input.bytes,
        sha256: input.sha256,
      );
      checkCurrent();
      if (!retained.expiresAt.isAfter(_clock())) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      final media = await engine.probe(input.file.path);
      checkCurrent();
      final finalInput = await inputs.store.read(
        input.attempt,
        check: checkCurrent,
      );
      checkCurrent();
      if (finalInput.attempt != input.attempt ||
          finalInput.file.path != input.file.path ||
          finalInput.kind != input.kind ||
          finalInput.bytes != input.bytes ||
          finalInput.sha256 != input.sha256 ||
          finalInput.displayName != input.displayName) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      // Recheck the deadline after probing; a held read grants no new lease.
      final finalRetention = await retention.verifyIdentity(
        input.attempt,
        bytes: input.bytes,
        sha256: input.sha256,
      );
      checkCurrent();
      if (!finalRetention.expiresAt.isAfter(_clock())) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      _selectSources([SelectedSource(finalInput, media)]);
      acquisition = AcquisitionState.ready;
    } catch (_) {
      acquisition = requestCurrent()
          ? AcquisitionState.failed
          : AcquisitionState.canceled;
      message = acquisition == AcquisitionState.canceled
          ? 'Review canceled. Your earlier selection is unchanged.'
          : 'This imported copy is no longer available. Select the original file again.';
    } finally {
      _acquiring = false;
      _changed();
    }
  }

  /// Adopt only a receipt-backed private input staged by the inbound platform.
  /// Merely sharing never starts an encode or touches the original provider.
  Future<void> adoptInbound(String attempt, {bool Function()? current}) {
    if (isBusy || _disposed || current?.call() == false) return Future.value();
    return _acquisition = _adoptInbound(attempt, current: current);
  }

  Future<void> _adoptInbound(String attempt, {bool Function()? current}) async {
    _acquiring = true;
    _cancelRequested = false;
    acquisition = AcquisitionState.inspecting;
    message = null;
    _changed();
    try {
      final input = await inputs.store.read(attempt);
      if (_cancelRequested || _disposed || current?.call() == false) {
        throw const MediaFailure(MediaError.canceled);
      }
      await retention.track(input);
      if (_cancelRequested || _disposed || current?.call() == false) {
        throw const MediaFailure(MediaError.canceled);
      }
      final status = await retention.status(attempt);
      if (_cancelRequested || _disposed || current?.call() == false) {
        throw const MediaFailure(MediaError.canceled);
      }
      if (status != null) _retainedInputs[attempt] = status;
      final media = await engine.probe(input.file.path);
      if (_cancelRequested || _disposed || current?.call() == false) {
        throw const MediaFailure(MediaError.canceled);
      }
      // A probe can outlive the receipt/body or retention authority it read.
      // Revalidate without renewing retention or reopening the provider.
      void checkCurrent() {
        if (_cancelRequested || _disposed || current?.call() == false) {
          throw const MediaFailure(MediaError.canceled);
        }
      }

      final verifiedInput = await inputs.store.read(
        attempt,
        check: checkCurrent,
      );
      checkCurrent();
      if (verifiedInput.attempt != input.attempt ||
          verifiedInput.file.path != input.file.path ||
          verifiedInput.kind != input.kind ||
          verifiedInput.bytes != input.bytes ||
          verifiedInput.sha256 != input.sha256 ||
          verifiedInput.displayName != input.displayName) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      final verifiedRetention = await retention.verifyIdentity(
        attempt,
        bytes: verifiedInput.bytes,
        sha256: verifiedInput.sha256,
      );
      checkCurrent();
      if (!verifiedRetention.expiresAt.isAfter(_clock())) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      _retainedInputs[attempt] = verifiedRetention;
      _selectSources([SelectedSource(verifiedInput, media)]);
      _reviewedImportedCopies[verifiedInput.attempt] = verifiedInput;
      acquisition = AcquisitionState.ready;
    } catch (error) {
      final canceled =
          _cancelRequested || _disposed || current?.call() == false;
      acquisition = canceled
          ? AcquisitionState.canceled
          : AcquisitionState.failed;
      message = canceled
          ? 'Import canceled. Your earlier selection is unchanged.'
          : 'The shared copy could not be verified. Share the file again.';
    } finally {
      _acquiring = false;
      _changed();
    }
  }

  Future<void> cancelAcquisition() async {
    if (!_acquiring) return;
    _cancelRequested = true;
    message = 'Canceling import…';
    _changed();
    // No provider owns an attempt while a current-store query is pending.
    // Keep the session owner until it settles, then refuse to open the provider.
    if (_acquisitionAdmissionPending) return;
    try {
      if (acquisition == AcquisitionState.inspecting) {
        await engine.cancel();
      } else if (_batchInputId != null) {
        await (_cancelBatchInput ?? batchInputs.cancel)(_batchInputId!);
      } else {
        await inputs.cancel();
      }
    } catch (_) {
      // Cancellation is still pending. Do not release the operation lease until
      // acquire/probe settles, even when the native cancel callback fails.
      message = 'Waiting for the import to stop safely…';
      _changed();
    }
  }

  /// Explicitly inspect a retained input; no provider access or encoding.
  Future<void> reviewJobInput(String id) {
    if (isBusy || _disposed) return Future.value();
    return _acquisition = _reviewJobInput(id);
  }

  Future<void> _reviewJobInput(String id) async {
    _acquiring = true;
    _cancelRequested = false;
    acquisition = AcquisitionState.inspecting;
    message = null;
    _changed();
    try {
      final record = jobs.retainedRecords.firstWhere((job) => job.id == id);
      final match = RegExp(
        r'^inputs/import-([A-Za-z0-9-]{8,120})/source\.media$',
      ).firstMatch(record.inputPath);
      if (match == null) throw const MediaFailure(MediaError.inputUnavailable);
      final input = await inputs.store.read(match.group(1)!);
      if (_cancelRequested) throw const MediaFailure(MediaError.canceled);
      if (jobs.store.relative(input.file.path) != record.inputPath ||
          input.sha256 != record.sourceSha256 ||
          input.bytes != record.sourceBytes) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      final media = await engine.probe(input.file.path);
      if (_cancelRequested) throw const MediaFailure(MediaError.canceled);
      _selectSources([SelectedSource(input, media)]);
      acquisition = AcquisitionState.ready;
    } catch (error) {
      acquisition = _cancelRequested
          ? AcquisitionState.canceled
          : AcquisitionState.failed;
      message = _cancelRequested
          ? 'Review canceled. Your earlier selection is unchanged.'
          : 'The retained input could not be verified. Select the original file again.';
    } finally {
      _acquiring = false;
      _changed();
    }
  }

  /// Reuse the last reviewed compression choice, never settings from another task.
  CompressionPreset get preferredCompressionPreset {
    final previous =
        jobs.retainedRecords
            .where((job) => job.compressionPreset != null)
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return previous.firstOrNull?.compressionPreset ??
        CompressionPreset.balanced;
  }

  Future<void> acquireMany(InputKind kind) {
    if (commerce == null) features.require(AppFeature.batch);
    if (isBusy || _disposed || sources.length >= 20) return Future.value();
    return _acquisition = _acquireMany(kind);
  }

  /// Explicit Pro review action, not arrival authorization. Keep earlier sources.
  Future<void> acquireInboundMany(
    InboundDelivery delivery,
    MethodInboundPlatform platform,
  ) {
    if (commerce == null) features.require(AppFeature.batch);
    if (isBusy || _disposed) return Future.value();
    if (!delivery.needsChoice ||
        delivery.count < 2 ||
        delivery.count > 20 - _sources.length) {
      throw const InputFailure(InputError.tooMany);
    }
    return _acquisition = _acquireMany(
      InputKind.files,
      inbound: delivery,
      platform: platform,
    );
  }

  Future<void> _acquireMany(
    InputKind kind, {
    InboundDelivery? inbound,
    MethodInboundPlatform? platform,
  }) async {
    _acquiring = true;
    _cancelRequested = false;
    _batchInputId = 'batch-${DateTime.now().microsecondsSinceEpoch}';
    _cancelBatchInput = platform?.cancelMany;
    acquisition = AcquisitionState.acquiring;
    acquisitionIssues.clear();
    message = null;
    _changed();
    final added = <SelectedSource>[];
    try {
      if (commerce != null) {
        _acquisitionAdmissionPending = true;
        try {
          await _freshAdmission(requiredFeatures: {AppFeature.batch});
        } finally {
          _acquisitionAdmissionPending = false;
        }
        if (_cancelRequested || _disposed) {
          acquisition = AcquisitionState.canceled;
          message = _canceledBatchImportMessage();
          return;
        }
      }
      final result = inbound != null
          ? await platform!.acquireMany(
              id: inbound.id,
              batchId: _batchInputId!,
              limit: 20 - _sources.length,
              onProgress: (progress) {
                _batchProgress = progress;
                _changed();
              },
            )
          : await batchInputs.acquire(
              batchId: _batchInputId!,
              kind: kind,
              limit: 20 - _sources.length,
              onProgress: (progress) {
                _batchProgress = progress;
                _changed();
              },
            );
      if (inbound != null && result.entries.length != inbound.count) {
        throw const FormatException('Incomplete shared acquisition outcomes');
      }
      acquisition = AcquisitionState.inspecting;
      for (final entry in result.entries) {
        if (entry.status != BatchInputStatus.staged) {
          acquisitionIssues.add(
            'File ${entry.index + 1}: ${entry.status == BatchInputStatus.canceled ? 'Import canceled.' : InputFailure(entry.error ?? InputError.failed).message}',
          );
          continue;
        }
        try {
          final input = await inputs.store.read(entry.attempt!);
          if (input.kind != kind) {
            throw const InputFailure(InputError.verificationFailed);
          }
          await retention.track(input);
          final status = await retention.status(input.attempt);
          if (status != null) _retainedInputs[input.attempt] = status;
          if (_cancelRequested) {
            acquisitionIssues.add(
              'File ${entry.index + 1}: Private copy retained; inspection canceled.',
            );
            continue;
          }
          final media = await engine.probe(input.file.path);
          if (_cancelRequested) throw const MediaFailure(MediaError.canceled);
          added.add(SelectedSource(input, media));
        } catch (error) {
          acquisitionIssues.add(
            'File ${entry.index + 1}: ${error is MediaFailure ? error.message : 'The imported copy could not be verified. Its files were retained.'}',
          );
        }
      }
      _selectSources([..._sources, ...added]);
      acquisition = _cancelRequested || result.canceled
          ? AcquisitionState.canceled
          : AcquisitionState.ready;
      final attentionCount = acquisitionIssues.length;
      final attention =
          '$attentionCount ${attentionCount == 1 ? 'file needs' : 'files need'} attention.';
      if (acquisition == AcquisitionState.canceled) {
        message = _canceledBatchImportMessage();
      } else {
        message =
            '${added.length} ${added.length == 1 ? 'file' : 'files'} added. $attention';
      }
    } catch (error) {
      acquisition = _cancelRequested
          ? AcquisitionState.canceled
          : AcquisitionState.failed;
      message = _cancelRequested
          ? _canceledBatchImportMessage()
          : error is InputFailure
          ? error.message
          : 'The selected files could not be imported. Earlier selections were retained.';
    } finally {
      _batchInputId = null;
      _cancelBatchInput = null;
      _acquiring = false;
      _changed();
    }
  }

  String _canceledBatchImportMessage() {
    final selected = _sources.isEmpty
        ? 'No files selected.'
        : '${_sources.length} ${_sources.length == 1 ? 'file remains' : 'files remain'} selected.';
    final count = acquisitionIssues.length;
    final issues = count == 0
        ? ''
        : ' $count ${count == 1 ? 'file needs' : 'files need'} attention.';
    return 'Import canceled. $selected$issues';
  }

  /// Commit selected members only. This action never starts encoding.
  Future<void> prepareBatch(List<BatchPlan> reviewed) {
    if (isBusy || _disposed) throw const MediaFailure(MediaError.busy);
    return _queueWork = _prepareBatch(reviewed);
  }

  Future<void> _prepareBatch(List<BatchPlan> reviewed) async {
    if (commerce == null) features.require(AppFeature.batch);
    if (isBusy || _disposed) throw const MediaFailure(MediaError.busy);
    if (reviewed.isEmpty ||
        reviewed.length > 20 ||
        reviewed.any((p) => !p.isReady) ||
        reviewed.map((p) => p.source.input.attempt).toSet().length !=
            reviewed.length) {
      throw StateError('Choose ready batch members');
    }
    _queueOwned = true;
    queueMessage = null;
    _changed();
    final created = <JobRecord>[];
    try {
      if (queue.record?.members.any(
            (m) => {
              QueueMemberState.waiting,
              QueueMemberState.running,
              QueueMemberState.interrupted,
            }.contains(m.state),
          ) ==
          true) {
        throw StateError('Finish or remove the existing queue first');
      }
      final capabilities = await engine.initialize();
      final verified = <StagedInput>[];
      for (final plan in reviewed) {
        if (!_sources.any((s) => identical(s, plan.source))) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
        FeaturePolicy.validateRequest(plan.request!);
        final input = await inputs.store.read(plan.source.input.attempt);
        if (input.sha256 != plan.source.input.sha256 ||
            input.bytes != plan.source.input.bytes) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
        final media = await engine.probe(input.file.path);
        if (_disposed) throw const MediaFailure(MediaError.canceled);
        final request = plan.request!;
        checkSourceProfile(
          media,
          bytes: input.bytes,
          audioOnly: request.operation == JobOperation.audio,
        );
        if (request.operation == JobOperation.video) {
          VideoPlan.create(
            media,
            request.videoSettings!,
            request.videoSettings!.encoder!,
          );
          if (!capabilities.encoders.contains(
                request.videoSettings!.encoder!.name,
              ) ||
              media.hasAudio &&
                  !request.edits.mute &&
                  !capabilities.encoders.contains('aac')) {
            throw const MediaFailure(MediaError.unsupportedEncoder);
          }
        } else {
          if (!media.hasAudio) throw const MediaFailure(MediaError.noAudio);
          request.edits.validateFor(media, audioOnly: true);
          request.audioSettings?.validateFor(media);
          if (!capabilities.encoders.contains(request.audioTarget!.encoder)) {
            throw const MediaFailure(MediaError.unsupportedEncoder);
          }
        }
        verified.add(input);
      }
      StorageBudget.require(
        await _availableBytes(),
        BatchPlan.requiredSpace(reviewed),
      );
      final entitlement = await _freshAdmission(
        requiredFeatures: {AppFeature.batch},
        requests: reviewed.map((plan) => plan.request!),
      );
      final permits = [
        for (var i = 0; i < reviewed.length; i++)
          jobs.captureAdmission(
            reviewed[i].request!,
            sourceBytes: verified[i].bytes,
            sourceSha256: verified[i].sha256,
            paid: true,
            batch: true,
          ),
      ];
      final batchId = 'batch-${DateTime.now().microsecondsSinceEpoch}';
      for (var i = 0; i < reviewed.length; i++) {
        if (_disposed) throw const MediaFailure(MediaError.canceled);
        final plan = reviewed[i];
        final record = await jobs.store.create(
          verified[i].file,
          plan.request!,
          compressionPreset: plan.quality,
          snapshots: JobSnapshots(
            preset: plan.presetSnapshot,
            batch: reviewed.length > 1
                ? BatchSnapshot(
                    id: batchId,
                    position: i,
                    total: reviewed.length,
                  )
                : null,
            capability: CapabilitySnapshot.forProduct(capabilities.encoders),
            entitlement: entitlement,
          ),
        );
        created.add(record);
        jobs.rememberAdmission(record, permits[i]);
      }
      await jobs.initialize();
      await queue.create(batchId, created.map((j) => j.id).toList());
      queueMessage =
          '${created.length} reviewed files are queued. Tap Start to begin.';
    } catch (error) {
      for (final job in created) {
        try {
          await jobs.store.save(
            job.update(state: JobState.canceled, error: MediaError.canceled),
          );
        } catch (_) {
          warnings.add(
            'Some batch admission metadata could not be updated. Jobs were retained and nothing was started.',
          );
        }
      }
      await jobs.initialize();
      if (error is FileSystemException && isDiskFull(error)) {
        throw const MediaFailure(MediaError.insufficientStorage);
      }
      if (error is FormatException ||
          error is InputFailure ||
          error is FileSystemException) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      rethrow;
    } finally {
      _queueOwned = false;
      _changed();
    }
  }

  /// Explicitly bind the same original bytes to a fresh immutable private job.
  /// A different file never replaces an admitted queue member silently.
  Future<void> replaceQueueSource(String oldJobId, SelectedSource reviewed) {
    if (isBusy || _disposed) throw const MediaFailure(MediaError.busy);
    return _queueWork = _replaceQueueSource(oldJobId, reviewed);
  }

  Future<void> _replaceQueueSource(
    String oldJobId,
    SelectedSource reviewed,
  ) async {
    _queueOwned = true;
    queueMessage = null;
    _changed();
    JobRecord? created;
    try {
      await jobs.initialize();
      await queue.initialize();
      final old = jobs.retainedRecords
          .where((j) => j.id == oldJobId)
          .firstOrNull;
      final member = queue.record?.members
          .where((m) => m.jobId == oldJobId)
          .firstOrNull;
      if (old == null ||
          member == null ||
          !({
                QueueMemberState.failed,
                QueueMemberState.interrupted,
                QueueMemberState.canceled,
              }.contains(member.state) ||
              member.state == QueueMemberState.waiting &&
                  retainedInputStatus(old)?.expired == true)) {
        throw const QueueReselectionFailure(
          'This file no longer needs replacement. Reload the queue to see its current state.',
        );
      }
      FeaturePolicy.validateRequest(old.request);
      if (!identical(source, reviewed)) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      final input = await inputs.store.read(reviewed.input.attempt);
      if (input.sha256 != reviewed.input.sha256 ||
          input.bytes != reviewed.input.bytes) {
        throw const MediaFailure(MediaError.inputUnavailable);
      }
      if (input.sha256 != old.sourceSha256 || input.bytes != old.sourceBytes) {
        throw const QueueReselectionFailure(
          'This is a different file. Choose the same original used for this job. To convert another file, start a new conversion.',
        );
      }
      final capabilities = await engine.initialize();
      final media = await engine.probe(input.file.path);
      if (_disposed || !identical(source, reviewed)) {
        throw const MediaFailure(MediaError.canceled);
      }
      final request = old.request;
      checkSourceProfile(
        media,
        bytes: input.bytes,
        audioOnly: request.operation == JobOperation.audio,
      );
      final int required;
      if (request.operation == JobOperation.video) {
        final settings = request.videoSettings!;
        final encoder =
            settings.encoder ??
            (Platform.isAndroid
                ? VideoEncoder.mediaCodec
                : VideoEncoder.videoToolbox);
        final plan = VideoPlan.create(media, settings, encoder);
        if (!capabilities.encoders.contains(encoder.name) ||
            plan.audioBitrate > 0 && !capabilities.encoders.contains('aac')) {
          throw const MediaFailure(MediaError.unsupportedEncoder);
        }
        required = StorageBudget.conversionBytes(
          plan.duration,
          plan.videoBitrate + plan.audioBitrate,
          payloadFactor: StorageBudget.videoPayloadFactor,
        );
      } else {
        if (!media.hasAudio) throw const MediaFailure(MediaError.noAudio);
        request.edits.validateFor(media, audioOnly: true);
        request.audioSettings?.validateFor(media);
        if (!capabilities.encoders.contains(request.audioTarget!.encoder)) {
          throw const MediaFailure(MediaError.unsupportedEncoder);
        }
        required = StorageBudget.conversionBytes(
          request.edits.outputDuration(media.duration),
          request.audioSettings?.estimatedBitrate ??
              (request.audioTarget == AudioTarget.wav ? 1536000 : 128000),
        );
      }
      StorageBudget.require(await _availableBytes(), required);
      final entitlement = await _freshAdmission(
        requiredFeatures: {
          AppFeature.batch,
          if (old.snapshots?.preset != null) AppFeature.savedPresets,
        },
        requests: [old.request],
      );
      final permit = jobs.captureAdmission(
        old.request,
        sourceBytes: input.bytes,
        sourceSha256: input.sha256,
        paid: true,
        batch: true,
      );
      created = await jobs.store.create(
        input.file,
        old.request,
        compressionPreset: old.compressionPreset,
        snapshots: JobSnapshots(
          batch: old.snapshots?.batch,
          preset: old.snapshots?.preset,
          capability: CapabilitySnapshot.forProduct(capabilities.encoders),
          entitlement: entitlement,
        ),
      );
      jobs.rememberAdmission(created, permit);
      await jobs.initialize();
      await queue.replaceMember(oldJobId, created.id);
      queueMessage = 'The original was verified and the replacement is waiting. Tap Continue to run it. The earlier job is retained.';
    } catch (error) {
      if (created != null) {
        var referenced = true;
        try {
          referenced =
              (await queue.store.load())?.members.any(
                (m) => m.jobId == created!.id,
              ) ==
              true;
        } catch (_) {}
        if (!referenced) {
          try {
            await jobs.store.save(
              created.update(
                state: JobState.canceled,
                error: MediaError.canceled,
              ),
            );
          } catch (_) {
            warnings.add(
              'The replacement job was retained because its admission could not be confirmed. No conversion was started.',
            );
          }
        }
      }
      await jobs.initialize();
      if (error is FormatException ||
          error is InputFailure ||
          error is FileSystemException) {
        throw const QueueReselectionFailure(
          'The replacement could not be verified or saved. Your earlier job and files were retained. Choose the original again or retry later.',
        );
      }
      rethrow;
    } finally {
      _queueOwned = false;
      _changed();
    }
  }

  Future<void> startQueue() async {
    // Explicit Start wins over optional preview work, after native drain.
    if (hasPreemptibleThumbnail) await stopLibraryThumbnail();
    if (isBusy || _disposed) return;
    await (_queueWork = _runQueue());
  }

  Future<void> _runQueue() async {
    _queueOwned = true;
    queueMessage = null;
    _changed();
    try {
      await queue.start();
    } catch (error) {
      queueMessage = error is MediaFailure ? error.message : 'The queue stopped safely. Jobs and completed results were retained.';
    } finally {
      _queueOwned = false;
      _changed();
    }
  }

  Future<void> convertVideo(ConversionPlan plan) {
    if (isBusy || _disposed) return Future.value();
    return _conversion = _convertVideo(plan);
  }

  AudioTarget get preferredAudioTarget {
    final previous =
        jobs.retainedRecords
            .where((job) => job.request.operation == JobOperation.audio)
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return previous.firstOrNull?.request.audioTarget ?? AudioTarget.mp3;
  }

  Future<void> convertAudio(AudioConversionPlan plan) {
    if (isBusy || _disposed) return Future.value();
    return _conversion = _convertSource(
      plan.source,
      plan.request,
      presetSnapshot: plan.presetSnapshot,
    );
  }

  Future<void> _convertVideo(ConversionPlan plan) => _convertSource(
    plan.source,
    plan.request,
    compressionPreset: plan.compressionPreset,
    presetSnapshot: plan.presetSnapshot,
  );

  Future<void> _convertSource(
    SelectedSource reviewed,
    JobRequest request, {
    CompressionPreset? compressionPreset,
    PresetSnapshot? presetSnapshot,
  }) => _runConversion(() async {
    FeaturePolicy.validateRequest(request);
    if (presetSnapshot != null) {
      if (jsonEncode(presetSnapshot.request.toJson()) !=
          jsonEncode(request.toJson())) {
        throw const MediaFailure(MediaError.unsupportedProfile);
      }
    }
    if (!identical(reviewed, source)) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    final verified = await inputs.store.read(reviewed.input.attempt);
    if (!identical(reviewed, source) ||
        verified.sha256 != reviewed.input.sha256 ||
        verified.bytes != reviewed.input.bytes) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    if (_conversionCancelRequested) {
      throw const MediaFailure(MediaError.canceled);
    }
    final paid =
        presetSnapshot != null ||
        FeaturePolicy.requestFeatures(request).isNotEmpty;
    final capabilities = paid ? await engine.initialize() : null;
    final entitlement = await _freshAdmission(
      requiredFeatures: {if (presetSnapshot != null) AppFeature.savedPresets},
      requests: [request],
    );
    if (_conversionCancelRequested ||
        _disposed ||
        !identical(reviewed, source)) {
      throw const MediaFailure(MediaError.canceled);
    }
    final permit = paid
        ? jobs.captureAdmission(
            request,
            sourceBytes: verified.bytes,
            sourceSha256: verified.sha256,
            paid: true,
          )
        : null;
    return jobs.createAndRun(
      verified.file,
      request,
      compressionPreset: compressionPreset,
      admission: permit,
      snapshots: !paid
          ? null
          : JobSnapshots(
              preset: presetSnapshot,
              capability: CapabilitySnapshot.forProduct(capabilities!.encoders),
              entitlement: entitlement,
            ),
    );
  });

  void _requireManagementIdle() {
    if (_disposed || isBusy) throw const MediaFailure(MediaError.busy);
  }

  Future<ResultDeletionReview> reviewResultDeletion(String id) async {
    _requireManagementIdle();
    return jobs.reviewResultDeletion(id);
  }

  Future<void> deleteResult(
    ResultDeletionReview review, {
    bool acknowledgeUncertainExports = false,
  }) async {
    _requireManagementIdle();
    await jobs.deleteResult(
      review,
      acknowledgeUncertainExports: acknowledgeUncertainExports,
    );
  }

  Future<void> setHistoryRemoved(String id, bool removed) async {
    _requireManagementIdle();
    await jobs.setHistoryRemoved(id, removed);
  }

  Future<void> finishResultDeletion(String id) async {
    _requireManagementIdle();
    await jobs.finishResultDeletion(id);
  }

  Future<void> restartJob(String id) {
    if (isBusy || _disposed) return Future.value();
    return _conversion = _runConversion(() async {
      final job = jobs.retainedRecords.firstWhere((job) => job.id == id);
      if (!jobs.hasCurrentAdmission(id)) {
        final paidHistory =
            job.snapshots?.entitlement?.evidence != null &&
            job.snapshots?.entitlement?.evidence != EntitlementEvidence.free;
        final required = <AppFeature>{
          if (job.snapshots?.batch != null || paidHistory) AppFeature.batch,
          if (job.snapshots?.preset != null) AppFeature.savedPresets,
        };
        await _freshAdmission(
          requiredFeatures: required,
          requests: [job.request],
        );
        if (_conversionCancelRequested || _disposed) {
          throw const MediaFailure(MediaError.canceled);
        }
        if (required.isNotEmpty ||
            FeaturePolicy.requestFeatures(job.request).isNotEmpty) {
          final permit = jobs.captureAdmission(
            job.request,
            sourceBytes: job.sourceBytes,
            sourceSha256: job.sourceSha256,
            paid: true,
            batch: required.contains(AppFeature.batch),
          );
          jobs.rememberAdmission(job, permit);
        }
      }
      return jobs.run(id);
    }, jobId: id);
  }

  Future<void> _runConversion(
    Future<ConversionResult> Function() run, {
    String? jobId,
  }) async {
    _converting = true;
    _conversionCancelRequested = false;
    conversionMessage = null;
    conversionError = null;
    result = null;
    _jobId = jobId;
    _changed();
    try {
      if (_conversionCancelRequested) {
        throw const MediaFailure(MediaError.canceled);
      }
      result = await run();
      conversionMessage =
          'Conversion complete. The verified result is kept in this app.';
    } catch (error) {
      conversionError = switch (error) {
        MediaFailure() => error.code,
        InputFailure() ||
        FormatException() ||
        FileSystemException() => MediaError.inputUnavailable,
        _ => MediaError.processingFailed,
      };
      conversionMessage = MediaFailure(conversionError!).message;
    } finally {
      _converting = false;
      _changed();
    }
  }

  bool get isCancelingConversion =>
      _converting && (_conversionCancelRequested || jobs.isStopping);

  Future<void> cancelConversion() async {
    if (!_converting) return;
    _conversionCancelRequested = true;
    conversionMessage = 'Stopping safely…';
    _changed();
    try {
      if (jobs.isRunning) await jobs.cancel();
    } catch (_) {
      conversionMessage = 'Waiting for processing to stop safely…';
      _changed();
    }
  }

  void _jobChanged() {
    if (_converting || queue.isRunning) {
      for (final job in jobs.records) {
        if (job.state == JobState.processing ||
            job.state == JobState.validating) {
          _reviewRunning.add(job.id);
        } else if (job.state == JobState.failed ||
            job.state == JobState.canceled ||
            job.state == JobState.interrupted ||
            job.state == JobState.deleted) {
          _reviewRunning.remove(job.id);
        } else if (job.state == JobState.completed &&
            _reviewRunning.remove(job.id)) {
          _reviewCompleted.add(job.id);
          if (_reviewCompleted.length > 64) {
            _reviewCompleted.remove(_reviewCompleted.first);
          }
        }
      }
    }
    if (_converting && _jobId == null && jobs.records.isNotEmpty) {
      _jobId = jobs.records.first.id;
    }
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _drainQueueWork() async {
    await Future<void>.value();
    await _queueWork;
  }

  final Completer<void> _disposalDone = Completer<void>();

  /// Completes after active owners and queued durable metadata writes drain.
  Future<void> get disposalComplete => _disposalDone.future;

  Future<void> _disposeControllers() async {
    try {
      await queue.whenSettled();
      commerce?.dispose();
      queue.dispose();
      inputs.dispose();
      jobs.dispose();
      _disposalDone.complete();
    } catch (error, stack) {
      _disposalDone.completeError(error, stack);
      rethrow;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _thumbnailDeadline?.cancel();
    _thumbnailDeadline = null;
    _retentionTimer?.cancel();
    inputs.removeListener(_changed);
    jobs.removeListener(_jobChanged);
    commerce?.removeListener(_commerceChanged);
    queue.removeListener(_changed);
    _disposed = true;
    if (_thumbnailWork != null) {
      stopLibraryThumbnail().whenComplete(_disposeControllers).ignore();
    } else if (_sampleLease != null) {
      _sampleLease!.close().whenComplete(_disposeControllers).ignore();
    } else if (_retaining) {
      _retentionWork!.whenComplete(_disposeControllers).ignore();
    } else if (_queueOwned || queue.isRunning) {
      queue.setStopAfterCurrent(true).ignore();
      queue.cancelCurrent().ignore();
      _drainQueueWork().whenComplete(_disposeControllers).ignore();
    } else if (_acquiring) {
      cancelAcquisition().ignore();
      // Native callbacks must drain before their controllers are disposed.
      _acquisition!.whenComplete(_disposeControllers).ignore();
    } else if (_converting) {
      cancelConversion().ignore();
      _conversion!.whenComplete(_disposeControllers).ignore();
    } else if (jobs.isRunning) {
      jobs.cancel().ignore();
      jobs.whenIdle().whenComplete(_disposeControllers).ignore();
    } else {
      _disposeControllers().ignore();
    }
    super.dispose();
  }
}
