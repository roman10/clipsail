import 'dart:math' as math;

import '../../inputs/selected_source.dart';
import '../../jobs/compression_preset.dart';
import '../../media/media_engine.dart';

/// Source-adaptive launch presets, not output-size guarantees. Native encoders
/// may miss a nominal bitrate; only the committed result establishes actual size.
abstract final class CompressionPolicy {
  static VideoSettings settings(
    SelectedSource source,
    CompressionPreset preset,
    VideoEncoder encoder,
  ) {
    if (source.media.duration <= Duration.zero || source.input.bytes <= 0) {
      throw const MediaFailure(MediaError.invalidMedia);
    }
    final (
      long,
      short,
      ceiling,
      audio,
      fraction,
      bitsPerPixel,
    ) = switch (preset) {
      CompressionPreset.smaller => (854, 480, 600000, 96000, .45, .05),
      CompressionPreset.balanced => (1280, 720, 1500000, 128000, .65, .08),
      CompressionPreset.higherQuality => (
        1920,
        1080,
        3000000,
        128000,
        .85,
        .12,
      ),
    };
    final sourceFps = source.media.video?.frameRate;
    final fps = sourceFps != null && sourceFps.isFinite && sourceFps > 0
        ? sourceFps.round().clamp(1, 30)
        : 30;
    VideoSettings withBitrate(int bitrate) => VideoSettings(
      maxLongEdge: long,
      maxShortEdge: short,
      frameRate: fps,
      videoBitrate: bitrate,
      audioBitrate: audio,
      encoder: encoder,
    );
    final dimensions = VideoPlan.create(
      source.media,
      withBitrate(ceiling),
      encoder,
    );
    final pixelRate =
        (dimensions.width * dimensions.height * fps * bitsPerPixel).floor();
    final inputRate =
        source.input.bytes * 8000000 / source.media.duration.inMicroseconds;
    final sourceBudget = (inputRate * fraction - dimensions.audioBitrate)
        .floor();
    return withBitrate(
      math.max(
        VideoPlan.minimumVideoBitrate,
        math.min(ceiling, math.min(pixelRate, sourceBudget)),
      ),
    );
  }
}
