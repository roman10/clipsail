import '../../inputs/selected_source.dart';
import '../../jobs/job_record.dart';
import '../../jobs/compression_preset.dart';
import 'compression_policy.dart';
import 'source_profile.dart';
import '../../media/media_engine.dart';

/// Largest retained ratio of actual output size to the requested-bitrate
/// estimate (2.62: 1080p MP4 of a detailed camera clip on MediaCodec), rounded
/// up. Simple clips land near 1.0, so the real size is inside [1, factor].
const videoEstimateUpperFactor = 2.65;

/// The exact request reviewed by the user, bound to a verified import.
/// Device/runtime qualification is separate from compiled encoder availability.
class ConversionPlan {
  const ConversionPlan._({
    required this.source,
    required this.request,
    required this.video,
    this.compressionPreset,
    this.presetSnapshot,
  });
  final SelectedSource source;
  final JobRequest request;
  final VideoPlan video;
  final CompressionPreset? compressionPreset;
  final PresetSnapshot? presetSnapshot;

  factory ConversionPlan.mp4({
    required SelectedSource source,
    required EngineInfo capabilities,
    required VideoEncoder encoder,
    MediaEdits edits = const MediaEdits(),
  }) {
    final media = source.media;
    checkSourceProfile(media, bytes: source.input.bytes);
    if (media.video == null) throw const MediaFailure(MediaError.noVideo);
    if (!capabilities.encoders.contains(encoder.name) ||
        media.hasAudio &&
            !edits.mute &&
            !capabilities.encoders.contains('aac')) {
      throw const MediaFailure(MediaError.unsupportedEncoder);
    }
    final settings = VideoSettings(encoder: encoder, edits: edits);
    return ConversionPlan._(
      source: source,
      request: JobRequest.video(settings),
      video: VideoPlan.create(media, settings, encoder),
    );
  }

  factory ConversionPlan.compress({
    required SelectedSource source,
    required EngineInfo capabilities,
    required VideoEncoder encoder,
    MediaEdits edits = const MediaEdits(),
    required CompressionPreset preset,
  }) {
    // Share input/capability admission with normal MP4 conversion.
    ConversionPlan.mp4(
      source: source,
      capabilities: capabilities,
      encoder: encoder,
      edits: edits,
    );
    final settings = VideoSettings.fromJson({
      ...CompressionPolicy.settings(source, preset, encoder).toJson(),
      if (!edits.isIdentity) 'edits': edits.toJson(),
    });
    return ConversionPlan._(
      source: source,
      request: JobRequest.video(settings),
      video: VideoPlan.create(source.media, settings, encoder),
      compressionPreset: preset,
    );
  }

  factory ConversionPlan.fromRequest({
    required SelectedSource source,
    required EngineInfo capabilities,
    required VideoEncoder encoder,
    required JobRequest request,
    CompressionPreset? compressionPreset,
    PresetSnapshot? presetSnapshot,
  }) {
    final settings = request.videoSettings;
    if (request.operation != JobOperation.video ||
        settings == null ||
        settings.encoder != encoder) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    if (settings.targetBytes != null || settings.retainOversized) {
      throw const MediaFailure(MediaError.targetSizeUnavailable);
    }
    if (settings.androidCodecName != null) {
      throw const MediaFailure(MediaError.unsupportedEncoder);
    }
    ConversionPlan.mp4(
      source: source,
      capabilities: capabilities,
      encoder: encoder,
      edits: settings.edits,
    );
    return ConversionPlan._(
      source: source,
      request: request,
      video: VideoPlan.create(source.media, settings, encoder),
      compressionPreset: compressionPreset,
      presetSnapshot: presetSnapshot,
    );
  }

  factory ConversionPlan.targetSize({
    required SelectedSource source,
    required EngineInfo capabilities,
    required VideoEncoder encoder,
    MediaEdits edits = const MediaEdits(),
    required String megabytes,
  }) {
    throw const MediaFailure(MediaError.targetSizeUnavailable);
  }

  int get estimatedBytes =>
      ((video.videoBitrate + video.audioBitrate) *
              video.duration.inMicroseconds /
              8000000 *
              1.03)
          .ceil();

  /// Upper end of the size range. Hardware encoders treat the bitrate as a
  /// soft target, so detailed footage can exceed [estimatedBytes] by
  /// [videoEstimateUpperFactor]; see the 9 December 2026 phase-2 note.
  int get estimatedMaxBytes =>
      (estimatedBytes * videoEstimateUpperFactor).ceil();

  bool matches(SelectedSource? selection) =>
      selection != null && identical(source, selection);
}
