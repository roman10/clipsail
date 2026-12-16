import '../../app/conversion_task.dart';
import '../../app/feature_policy.dart';
import '../../profiles/saved_preset.dart';
import '../../profiles/preset_resolver.dart';
import '../../inputs/selected_source.dart';
import '../../jobs/job_record.dart';
import '../../jobs/compression_preset.dart';
import '../../media/media_engine.dart';
import '../../storage/storage_budget.dart';
import '../configure/audio_conversion_plan.dart';
import '../configure/conversion_plan.dart';

/// One reviewed member, including a visible reason if the task cannot apply.
class BatchPlan {
  const BatchPlan._({
    required this.source,
    this.request,
    this.estimatedBytes = 0,
    int? estimatedMaxBytes,
    this.blockedReason,
    this.quality,
    this.presetSnapshot,
    this.video,
  }) : estimatedMaxBytes = estimatedMaxBytes ?? estimatedBytes;
  final SelectedSource source;
  final JobRequest? request;
  final CompressionPreset? quality;
  final PresetSnapshot? presetSnapshot;
  final VideoPlan? video;
  final int estimatedBytes;

  /// Upper end of the size range; equal to [estimatedBytes] for audio, whose
  /// encoders honour the requested bitrate.
  final int estimatedMaxBytes;
  final String? blockedReason;
  static int requiredSpace(List<BatchPlan> plans) {
    final estimates = plans.map((p) => p.estimatedBytes);
    final total = estimates.fold(0, (a, b) => a + b);
    final largest = estimates.fold(0, (a, b) => a > b ? a : b);
    return total + largest + 2 * 1024 * 1024 + StorageBudget.reserveBytes;
  }

  bool get isReady => request != null && blockedReason == null;
  factory BatchPlan.fromPreset({
    required SavedPreset preset,
    required FeaturePolicy policy,
    required SelectedSource source,
    required EngineInfo capabilities,
    required VideoEncoder encoder,
  }) {
    final resolution = PresetResolver(policy).resolve(
      preset: preset,
      source: source,
      capabilities: capabilities,
      encoder: encoder,
    );
    if (!resolution.canApply) {
      return BatchPlan._(
        source: source,
        blockedReason: resolution.unsupported.join(' '),
      );
    }
    final request = resolution.request!;
    final bitrate = resolution.video == null
        ? request.audioSettings?.estimatedBitrate ??
              (request.audioTarget == AudioTarget.wav ? 1536000 : 128000)
        : resolution.video!.videoBitrate + resolution.video!.audioBitrate;
    final duration = request.edits.outputDuration(source.media.duration);
    final estimate = (bitrate * duration.inMicroseconds / 8000000 * 1.03)
        .ceil();
    return BatchPlan._(
      source: source,
      request: request,
      quality: preset.quality,
      presetSnapshot: preset.builtIn ? null : resolution.snapshot,
      video: resolution.video,
      estimatedBytes: estimate,
      estimatedMaxBytes: resolution.video == null
          ? estimate
          : (estimate * videoEstimateUpperFactor).ceil(),
    );
  }
  factory BatchPlan.resolve({
    required SelectedSource source,
    required ConversionTask task,
    required EngineInfo capabilities,
    required VideoEncoder encoder,
    MediaEdits edits = const MediaEdits(),
    CompressionPreset quality = CompressionPreset.balanced,
    AudioTarget audioTarget = AudioTarget.mp3,
  }) {
    try {
      if (task == ConversionTask.audio) {
        final plan = AudioConversionPlan.create(
          source: source,
          capabilities: capabilities,
          target: audioTarget,
          edits: edits,
        );
        return BatchPlan._(
          source: source,
          request: plan.request,
          estimatedBytes: plan.estimatedBytes,
        );
      }
      final plan = task == ConversionTask.compress
          ? ConversionPlan.compress(
              source: source,
              capabilities: capabilities,
              encoder: encoder,
              preset: quality,
              edits: edits,
            )
          : ConversionPlan.mp4(
              source: source,
              capabilities: capabilities,
              encoder: encoder,
              edits: edits,
            );
      return BatchPlan._(
        source: source,
        request: plan.request,
        estimatedBytes: plan.estimatedBytes,
        estimatedMaxBytes: plan.estimatedMaxBytes,
        quality: plan.compressionPreset,
        video: plan.video,
      );
    } on MediaFailure catch (failure) {
      return BatchPlan._(source: source, blockedReason: failure.message);
    }
  }
}
