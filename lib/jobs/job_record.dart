import '../media/media_engine.dart';
import '../platform/file_types.dart';
import 'compression_preset.dart';
import 'job_snapshots.dart';
export 'job_snapshots.dart';

enum JobState {
  ready,
  inspecting,
  processing,
  validating,
  completed,
  canceled,
  failed,
  interrupted,
  deleted,
}

enum ExportState {
  none,
  choosing,
  writing,
  saved,
  handedOff,
  canceled,
  failed,
  interrupted,
}

enum JobOperation { audio, video }

class JobRequest {
  const JobRequest.audio(
    this.audioTarget, {
    MediaEdits edits = const MediaEdits(),
    AudioSettings? settings,
  }) : audioSettings = settings,
       operation = JobOperation.audio,
       videoSettings = null,
       _audioEdits = edits;
  const JobRequest.video(this.videoSettings)
    : audioSettings = null,
      operation = JobOperation.video,
      audioTarget = null,
      _audioEdits = const MediaEdits();
  final MediaEdits _audioEdits;
  final AudioSettings? audioSettings;
  MediaEdits get edits =>
      videoSettings?.edits ?? audioSettings?.edits ?? _audioEdits;
  bool get requiresV2 =>
      !edits.isIdentity ||
      audioSettings != null ||
      audioTarget == AudioTarget.wav ||
      videoSettings?.hasCustomDimensions == true ||
      videoSettings?.advancedControls == true;
  final JobOperation operation;
  final AudioTarget? audioTarget;
  final VideoSettings? videoSettings;
  Map<String, Object?> toJson() => {
    if (audioSettings != null) 'audioSettings': audioSettings!.toJson(),
    if (operation == JobOperation.audio &&
        audioSettings == null &&
        !edits.isIdentity)
      'edits': edits.toJson(),
    'operation': operation.name,
    'audioTarget': audioTarget?.name,
    'videoSettings': videoSettings?.toJson(),
  };
  factory JobRequest.fromJson(Map<String, dynamic> json) {
    if (json.keys.any(
      (key) => !{
        'operation',
        'audioTarget',
        'videoSettings',
        'edits',
        'audioSettings',
      }.contains(key),
    )) {
      throw const FormatException('Unknown job request field');
    }
    switch (json['operation']) {
      case 'audio':
        if (json['videoSettings'] != null) {
          throw const FormatException('Conflicting request');
        }
        final settings = json['audioSettings'] == null
            ? null
            : AudioSettings.fromJson(
                json['audioSettings'] as Map<String, dynamic>,
              );
        if (settings != null &&
            (settings.target.name != json['audioTarget'] ||
                json.containsKey('edits'))) {
          throw const FormatException('Conflicting audio settings');
        }
        final edits = json['edits'] == null
            ? const MediaEdits()
            : MediaEdits.fromJson(json['edits'] as Map<String, dynamic>);
        if (edits.mute ||
            edits.quarterTurns != 0 ||
            edits.flipHorizontal ||
            edits.flipVertical) {
          throw const FormatException('Unsupported audio edits');
        }
        return JobRequest.audio(
          AudioTarget.values.byName(json['audioTarget'] as String),
          edits: edits,
          settings: settings,
        );
      case 'video':
        if (json['audioTarget'] != null ||
            json.containsKey('edits') ||
            json.containsKey('audioSettings')) {
          throw const FormatException('Conflicting request');
        }
        return JobRequest.video(
          VideoSettings.fromJson(json['videoSettings'] as Map<String, dynamic>),
        );
      default:
        throw const FormatException('Unknown job operation');
    }
  }
}

class JobRecord {
  const JobRecord({
    required this.id,
    this.schemaVersion = 1,
    this.snapshots,
    required this.createdAt,
    required this.updatedAt,
    required this.request,
    required this.inputPath,
    required this.sourceBytes,
    required this.sourceSha256,
    this.state = JobState.ready,
    this.compressionPreset,
    this.runCount = 0,
    this.encodeAttempts = 0,
    this.error,
    this.resultPath,
    this.oversizedPath,
    this.oversizedBytes,
    this.resultBytes,
    this.resultSha256,
    this.actual,
    this.encoder,
    this.elapsedMs,
    this.exportState = ExportState.none,
    this.exportAttemptId,
    this.exportDestination,
    this.exportKind,
    this.exportError,
    this.exportBytes,
    this.exportVerified = false,
    this.exportTarget = SaveTarget.files,
    this.exportSystemConfirmed = false,
    this.exportCleanupPending = false,
    this.revision = 0,
    this.historyRemoved = false,
    this.resultDeletionPending = false,
  });
  final JobSnapshots? snapshots;
  final int schemaVersion;
  final bool historyRemoved, resultDeletionPending;
  final String id;
  final DateTime createdAt, updatedAt;
  final JobRequest request;

  /// Relative to the private application workspace; never a guessed provider path.
  final String inputPath;
  final int sourceBytes;
  final String sourceSha256;
  final JobState state;
  final CompressionPreset? compressionPreset;
  final int runCount, encodeAttempts, revision;
  final MediaError? error;
  final String? resultPath, resultSha256, encoder;
  final int? resultBytes, elapsedMs;
  final String? oversizedPath;
  final int? oversizedBytes;
  final MediaInfo? actual;
  final ExportState exportState;
  final String? exportAttemptId, exportDestination;
  final ExportKind? exportKind;
  final FileActionError? exportError;
  final int? exportBytes;
  final bool exportVerified, exportCleanupPending, exportSystemConfirmed;
  final SaveTarget exportTarget;
  bool get isActive => [
    JobState.inspecting,
    JobState.processing,
    JobState.validating,
  ].contains(state);
  bool get canRestart => [
    JobState.interrupted,
    JobState.failed,
    JobState.canceled,
  ].contains(state);
  JobRecord update({
    JobState? state,
    bool? historyRemoved,
    bool? resultDeletionPending,
    bool clearResultReference = false,
    int? runCount,
    int? encodeAttempts,
    MediaError? error,
    bool clearError = false,
    String? resultPath,
    String? oversizedPath,
    int? oversizedBytes,
    bool clearOversized = false,
    int? resultBytes,
    String? resultSha256,
    MediaInfo? actual,
    String? encoder,
    int? elapsedMs,
    ExportState? exportState,
    String? exportAttemptId,
    String? exportDestination,
    ExportKind? exportKind,
    FileActionError? exportError,
    int? exportBytes,
    bool? exportVerified,
    SaveTarget? exportTarget,
    bool? exportSystemConfirmed,
    bool? exportCleanupPending,
    bool clearExportDetails = false,
    bool clearExportAttempt = false,
    bool clearExportError = false,
  }) => JobRecord(
    id: id,
    schemaVersion: schemaVersion,
    snapshots: snapshots,
    createdAt: createdAt,
    updatedAt: DateTime.now().toUtc(),
    request: request,
    compressionPreset: compressionPreset,
    inputPath: inputPath,
    sourceBytes: sourceBytes,
    sourceSha256: sourceSha256,
    state: state ?? this.state,
    historyRemoved: historyRemoved ?? this.historyRemoved,
    resultDeletionPending: resultDeletionPending ?? this.resultDeletionPending,
    runCount: runCount ?? this.runCount,
    encodeAttempts: encodeAttempts ?? this.encodeAttempts,
    error: clearError ? null : error ?? this.error,
    resultPath: clearResultReference ? null : resultPath ?? this.resultPath,
    oversizedPath: clearOversized ? null : oversizedPath ?? this.oversizedPath,
    oversizedBytes: clearOversized
        ? null
        : oversizedBytes ?? this.oversizedBytes,
    resultBytes: resultBytes ?? this.resultBytes,
    resultSha256: clearResultReference
        ? null
        : resultSha256 ?? this.resultSha256,
    actual: actual ?? this.actual,
    encoder: encoder ?? this.encoder,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    exportState: exportState ?? this.exportState,
    exportAttemptId: clearExportAttempt
        ? null
        : exportAttemptId ?? this.exportAttemptId,
    exportDestination: clearExportDetails
        ? null
        : exportDestination ?? this.exportDestination,
    exportKind: clearExportAttempt ? null : exportKind ?? this.exportKind,
    exportTarget: exportTarget ?? this.exportTarget,
    exportSystemConfirmed: clearExportDetails
        ? false
        : exportSystemConfirmed ?? this.exportSystemConfirmed,
    exportError: clearExportDetails || clearExportError
        ? null
        : exportError ?? this.exportError,
    exportBytes: clearExportDetails ? null : exportBytes ?? this.exportBytes,
    exportVerified: clearExportDetails
        ? false
        : exportVerified ?? this.exportVerified,
    exportCleanupPending: clearExportDetails
        ? false
        : exportCleanupPending ?? this.exportCleanupPending,
    revision: revision + 1,
  );
  Map<String, Object?> toJson() => {
    'schemaVersion': !request.requiresV2 && snapshots == null
        ? schemaVersion
        : 2,
    if (snapshots != null) 'snapshots': snapshots!.toJson(),
    if (historyRemoved) 'historyRemoved': true,
    if (resultDeletionPending) 'resultDeletionPending': true,
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'revision': revision,
    'request': request.toJson(),
    if (compressionPreset != null) 'compressionPreset': compressionPreset!.name,
    'inputPath': inputPath,
    'sourceBytes': sourceBytes,
    'sourceSha256': sourceSha256,
    'state': state.name,
    'runCount': runCount,
    'encodeAttempts': encodeAttempts,
    'error': error?.name,
    'resultPath': resultPath,
    if (oversizedPath != null) 'oversizedPath': oversizedPath,
    if (oversizedBytes != null) 'oversizedBytes': oversizedBytes,
    'resultBytes': resultBytes,
    'resultSha256': resultSha256,
    'actual': actual?.toJson(),
    'encoder': encoder,
    'elapsedMs': elapsedMs,
    'exportState': exportState.name,
    'exportAttemptId': exportAttemptId,
    'exportDestination': exportDestination,
    'exportKind': exportKind?.name,
    'exportError': exportError?.name,
    'exportBytes': exportBytes,
    'exportVerified': exportVerified,
    'exportTarget': exportTarget.name,
    'exportSystemConfirmed': exportSystemConfirmed,
    'exportCleanupPending': exportCleanupPending,
  };
  factory JobRecord.fromJson(Map<String, dynamic> j) {
    if (j['schemaVersion'] != 1 && j['schemaVersion'] != 2) {
      throw const FormatException('Unsupported job schema');
    }
    if (j['schemaVersion'] == 2 &&
        j.keys.any(
          (key) => !{
            'schemaVersion',
            'snapshots',
            'historyRemoved',
            'resultDeletionPending',
            'id',
            'createdAt',
            'updatedAt',
            'revision',
            'request',
            'compressionPreset',
            'inputPath',
            'sourceBytes',
            'sourceSha256',
            'resultSha256',
            'state',
            'runCount',
            'encodeAttempts',
            'error',
            'resultPath',
            'oversizedPath',
            'oversizedBytes',
            'resultBytes',
            'actual',
            'encoder',
            'elapsedMs',
            'exportState',
            'exportAttemptId',
            'exportDestination',
            'exportKind',
            'exportError',
            'exportBytes',
            'exportVerified',
            'exportTarget',
            'exportSystemConfirmed',
            'exportCleanupPending',
          }.contains(key),
        )) {
      throw const FormatException('Unknown job schema v2 field');
    }
    final request = JobRequest.fromJson(j['request'] as Map<String, dynamic>);
    if (j['schemaVersion'] == 1 &&
        (request.requiresV2 || j.containsKey('snapshots'))) {
      throw const FormatException('Edits require job schema v2');
    }
    return JobRecord(
      schemaVersion: j['schemaVersion'] as int,
      snapshots: j['snapshots'] == null
          ? null
          : JobSnapshots.fromJson(j['snapshots'] as Map<String, dynamic>),
      id: j['id'] as String,
      createdAt: DateTime.parse(j['createdAt'] as String),
      updatedAt: DateTime.parse(j['updatedAt'] as String),
      revision: j['revision'] as int,
      historyRemoved: j['historyRemoved'] == true,
      resultDeletionPending: j['resultDeletionPending'] == true,
      request: request,
      compressionPreset: j['compressionPreset'] == null
          ? null
          : CompressionPreset.values.byName(j['compressionPreset'] as String),
      inputPath: j['inputPath'] as String,
      sourceBytes: j['sourceBytes'] as int,
      sourceSha256: j['sourceSha256'] as String,
      state: JobState.values.byName(j['state'] as String),
      runCount: j['runCount'] as int,
      encodeAttempts: j['encodeAttempts'] as int,
      error: j['error'] == null
          ? null
          : MediaError.values.byName(j['error'] as String),
      resultPath: j['resultPath'] as String?,
      oversizedPath: j['oversizedPath'] as String?,
      oversizedBytes: j['oversizedBytes'] as int?,
      resultBytes: j['resultBytes'] as int?,
      resultSha256: j['resultSha256'] as String?,
      actual: j['actual'] == null
          ? null
          : MediaInfo.fromProbe(j['actual'] as Map<String, dynamic>),
      encoder: j['encoder'] as String?,
      elapsedMs: j['elapsedMs'] as int?,
      exportState: ExportState.values.byName(j['exportState'] as String),
      exportAttemptId: j['exportAttemptId'] as String?,
      exportDestination: j['exportDestination'] as String?,
      exportKind: j['exportKind'] == null
          ? null
          : ExportKind.values.byName(j['exportKind'] as String),
      exportError: j['exportError'] == null
          ? null
          : FileActionError.values.byName(j['exportError'] as String),
      exportBytes: j['exportBytes'] as int?,
      exportVerified: j['exportVerified'] == true,
      exportTarget: SaveTarget.values.byName(
        j['exportTarget'] as String? ?? 'files',
      ),
      exportSystemConfirmed: j['exportSystemConfirmed'] == true,
      exportCleanupPending: j['exportCleanupPending'] == true,
    );
  }
}
