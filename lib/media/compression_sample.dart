import 'dart:io';

import 'media_engine.dart';

/// A bounded excerpt of an already resolved full conversion. Never re-resolves
/// adaptive quality against the shorter duration or publishes a durable job.
class CompressionSamplePlan {
  CompressionSamplePlan._(this.fullPlan, this.video, this.sourceStart);
  static const maxPayloadBytes = 16 * 1024 * 1024;
  static const maximumDuration = Duration(seconds: 3);
  final VideoPlan fullPlan, video;
  final Duration sourceStart;
  Duration get duration => video.duration;
  Duration get sourceEnd => sourceStart + duration;
  int get estimatedBytes {
    final rate =
        BigInt.from(video.videoBitrate) + BigInt.from(video.audioBitrate);
    final numerator =
        rate * BigInt.from(duration.inMicroseconds) * BigInt.from(103);
    return ((numerator + BigInt.from(799999999)) ~/ BigInt.from(800000000) +
            BigInt.from(16384))
        .toInt();
  }

  factory CompressionSamplePlan.fromFullPlan(VideoPlan reviewed) {
    final settings = reviewed.settings;
    if (settings.targetBytes != null || settings.retainOversized) {
      throw const MediaFailure(MediaError.targetSizeUnavailable);
    }
    if (reviewed.duration <= Duration.zero ||
        reviewed.width < 2 ||
        reviewed.height < 2 ||
        reviewed.videoBitrate < VideoPlan.minimumVideoBitrate ||
        reviewed.audioBitrate < 0) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    final duration = reviewed.duration < maximumDuration
        ? reviewed.duration
        : maximumDuration;
    final start =
        settings.edits.trimStart +
        Duration(
          microseconds: (reviewed.duration - duration).inMicroseconds ~/ 2,
        );
    final edits = settings.edits;
    final shortened = VideoSettings.fromJson({
      ...settings.toJson(),
      'edits': MediaEdits(
        trimStart: start,
        trimEnd: start + duration,
        quarterTurns: edits.quarterTurns,
        flipHorizontal: edits.flipHorizontal,
        flipVertical: edits.flipVertical,
        mute: edits.mute,
      ).toJson(),
    });
    final result = CompressionSamplePlan._(
      reviewed,
      VideoPlan(
        width: reviewed.width,
        height: reviewed.height,
        frameRate: reviewed.frameRate,
        videoBitrate: reviewed.videoBitrate,
        audioBitrate: reviewed.audioBitrate,
        encoder: reviewed.encoder,
        settings: shortened,
        duration: duration,
        toneMapFilters: reviewed.toneMapFilters,
        dropsFramesFirst: reviewed.dropsFramesFirst,
      ),
      start,
    );
    if (result.estimatedBytes > maxPayloadBytes) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    return result;
  }

  /// Re-admission checks the full request, not a newly resolved short preset.
  void validateSource(MediaInfo source) {
    final current = VideoPlan.create(
      source,
      fullPlan.settings,
      fullPlan.encoder,
    );
    if (current.width != fullPlan.width ||
        current.height != fullPlan.height ||
        current.frameRate != fullPlan.frameRate ||
        current.videoBitrate != fullPlan.videoBitrate ||
        current.audioBitrate != fullPlan.audioBitrate ||
        current.duration != fullPlan.duration) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
  }
}

abstract interface class CompressionSampleEngine {
  Future<CompressionSampleOutput> generateCompressionSample({
    required File input,
    required Directory ownedDirectory,
    required CompressionSamplePlan plan,
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  });
}

class CompressionSampleOutput {
  const CompressionSampleOutput({
    required this.file,
    required this.media,
    required this.bytes,
    required this.sha256,
  });
  final File file;
  final MediaInfo media;
  final int bytes;
  final String sha256;
}
