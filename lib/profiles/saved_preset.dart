import '../jobs/job_record.dart';
import '../jobs/compression_preset.dart';
import '../l10n/app_strings.dart';
import '../media/media_engine.dart';

/// Requested settings only: no input identity, resolved device encoder or access.
class SavedPreset {
  SavedPreset._({
    required this.id,
    required this.name,
    required this.version,
    required this.request,
    this.quality,
    this.builtIn = false,
  });
  final String id, name;
  final int version;
  final JobRequest request;
  final CompressionPreset? quality;
  final bool builtIn;

  /// Built-in names are app text and are translated; saved names are user data.
  String displayName(AppStrings strings) =>
      builtIn ? strings.composed(name) : name;

  factory SavedPreset.fromReviewed({
    required String id,
    required String name,
    required JobRequest request,
    int version = 1,
    CompressionPreset? quality,
  }) {
    final settings = request.videoSettings;
    final normalized = settings == null
        ? request
        : quality != null
        ? JobRequest.video(VideoSettings(edits: settings.edits))
        : JobRequest.video(
            VideoSettings(
              edits: settings.edits,
              targetWidth: settings.targetWidth,
              targetHeight: settings.targetHeight,
              preserveAspectRatio: settings.preserveAspectRatio,
              advancedControls: settings.advancedControls,
              maxLongEdge: settings.maxLongEdge,
              maxShortEdge: settings.maxShortEdge,
              frameRate: settings.frameRate,
              videoBitrate: settings.videoBitrate,
              audioBitrate: settings.audioBitrate,
            ),
          );
    if (settings?.targetBytes != null ||
        settings?.retainOversized == true ||
        settings?.softwareEncoder == true ||
        settings?.androidCodecName != null ||
        quality != null &&
            (settings?.hasCustomDimensions == true ||
                settings?.advancedControls == true)) {
      throw const FormatException('Unsupported preset settings');
    }
    return SavedPreset.fromJson({
      'schemaVersion': 1,
      'id': id,
      'name': name.trim(),
      'version': version,
      'request': normalized.toJson(),
      'quality': quality?.name,
    });
  }

  Map<String, Object?> toJson() => {
    'schemaVersion': 1,
    'id': id,
    'name': name,
    'version': version,
    'request': request.toJson(),
    'quality': quality?.name,
  };

  factory SavedPreset.fromJson(Map<String, dynamic> json) {
    const keys = {
      'schemaVersion',
      'id',
      'name',
      'version',
      'request',
      'quality',
    };
    if (json['schemaVersion'] != 1 ||
        json.keys.toSet().difference(keys).isNotEmpty ||
        !keys.every(json.containsKey)) {
      throw const FormatException('Unsupported preset schema');
    }
    final id = json['id'], name = json['name'], version = json['version'];
    if (id is! String ||
        !RegExp(r'^preset-[a-zA-Z0-9_-]{1,80}$').hasMatch(id) ||
        name is! String ||
        name.trim() != name ||
        name.isEmpty ||
        name.length > 100 ||
        name.runes.any((c) => c < 32 || c == 127) ||
        version is! int ||
        version < 1) {
      throw const FormatException('Invalid preset identity');
    }
    final raw = json['request'] as Map<String, dynamic>;
    if (raw.keys.toSet().difference({
      'operation',
      'audioTarget',
      'videoSettings',
      'edits',
      'audioSettings',
    }).isNotEmpty) {
      throw const FormatException('Unexpected preset request field');
    }
    final rawSettings = raw['videoSettings'] as Map<String, dynamic>?;
    const videoKeys = {
      'edits',
      'targetWidth',
      'targetHeight',
      'preserveAspectRatio',
      'advancedControls',
      'maxLongEdge',
      'maxShortEdge',
      'frameRate',
      'videoBitrate',
      'audioBitrate',
      'targetBytes',
      'retainOversized',
      'encoder',
      'softwareEncoder',
      'androidCodecName',
    };
    if (rawSettings != null &&
        rawSettings.keys.toSet().difference(videoKeys).isNotEmpty) {
      throw const FormatException('Unexpected preset video setting');
    }
    if (!raw.keys.toSet().containsAll({
      'operation',
      'audioTarget',
      'videoSettings',
    })) {
      throw const FormatException('Incomplete preset request');
    }
    if (rawSettings != null) {
      for (final key in [
        'maxLongEdge',
        'maxShortEdge',
        'frameRate',
        'videoBitrate',
        'audioBitrate',
      ]) {
        if (rawSettings[key] is! int) {
          throw const FormatException('Invalid preset numeric setting');
        }
      }
      if ((rawSettings['advancedControls'] != null &&
              rawSettings['advancedControls'] is! bool) ||
          (rawSettings['preserveAspectRatio'] != null &&
              rawSettings['preserveAspectRatio'] is! bool) ||
          (rawSettings['targetWidth'] != null &&
              rawSettings['targetWidth'] is! int) ||
          (rawSettings['targetHeight'] != null &&
              rawSettings['targetHeight'] is! int) ||
          rawSettings['softwareEncoder'] != false ||
          (rawSettings.containsKey('retainOversized') &&
              rawSettings['retainOversized'] is! bool)) {
        throw const FormatException('Invalid preset encoding flags');
      }
    }
    final request = JobRequest.fromJson(raw);
    final settings = request.videoSettings;
    if (settings != null &&
        (settings.encoder != null ||
            rawSettings!['encoder'] != null ||
            settings.targetBytes != null ||
            settings.retainOversized ||
            settings.softwareEncoder ||
            settings.androidCodecName != null ||
            settings.maxLongEdge < 2 ||
            settings.maxLongEdge > 8192 ||
            settings.maxShortEdge < 2 ||
            settings.maxShortEdge > settings.maxLongEdge ||
            settings.frameRate < 1 ||
            settings.frameRate > 240 ||
            settings.videoBitrate < 64000 ||
            settings.videoBitrate > 100000000 ||
            settings.audioBitrate < 8000 ||
            settings.audioBitrate > 1536000)) {
      throw const FormatException('Invalid requested preset settings');
    }
    if (settings != null &&
        ((settings.targetWidth != null &&
                (settings.targetWidth! < 2 ||
                    settings.targetWidth! > 8192 ||
                    settings.targetWidth!.isOdd)) ||
            (settings.targetHeight != null &&
                (settings.targetHeight! < 2 ||
                    settings.targetHeight! > 8192 ||
                    settings.targetHeight!.isOdd)) ||
            !settings.preserveAspectRatio &&
                (settings.targetWidth == null ||
                    settings.targetHeight == null))) {
      throw const FormatException('Invalid preset dimensions');
    }
    final quality = json['quality'] == null
        ? null
        : CompressionPreset.values.byName(json['quality'] as String);
    if (quality != null && request.operation != JobOperation.video) {
      throw const FormatException('Audio preset cannot contain video quality');
    }
    if (quality != null &&
        settings != null &&
        (settings.hasCustomDimensions ||
            settings.advancedControls ||
            settings.maxLongEdge != 1920 ||
            settings.maxShortEdge != 1080 ||
            settings.frameRate != 30 ||
            settings.videoBitrate != 2000000 ||
            settings.audioBitrate != 128000)) {
      throw const FormatException(
        'Quality presets store an adaptive quality choice, not resolved source settings',
      );
    }
    return SavedPreset._(
      id: id,
      name: name,
      version: version,
      request: request,
      quality: quality,
    );
  }

  PresetSnapshot snapshot(JobRequest resolved) =>
      PresetSnapshot(id: id, version: version, name: name, request: resolved);

  static final builtIns = List<SavedPreset>.unmodifiable([
    SavedPreset._(
      id: 'builtin-video',
      name: 'Convert to MP4',
      version: 1,
      request: const JobRequest.video(VideoSettings()),
      builtIn: true,
    ),
    for (final quality in CompressionPreset.values)
      SavedPreset._(
        id: 'builtin-${quality.name}',
        name: 'Compress · ${quality.label}',
        version: 1,
        request: const JobRequest.video(VideoSettings()),
        quality: quality,
        builtIn: true,
      ),
    for (final target in [AudioTarget.mp3, AudioTarget.m4a])
      SavedPreset._(
        id: 'builtin-${target.name}',
        name: 'Audio · ${target.extension.toUpperCase()}',
        version: 1,
        request: JobRequest.audio(target),
        builtIn: true,
      ),
  ]);
}
