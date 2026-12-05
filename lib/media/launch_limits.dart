import 'dart:math' as math;

import 'media_types.dart';

/// Candidate launch bounds. Physical boundary/sustained qualification remains
/// required; enforcing these bounds does not certify device support.
abstract final class LaunchLimits {
  static const maxInputBytes = 500000000;
  static const maxDuration = Duration(minutes: 10);

  /// INPUT bounds for video jobs (modern phone recordings up to DCI 4K at 60
  /// fps). Output stays capped by the `output*` constants below.
  static const maxInputLongEdge = 4096;
  static const maxInputShortEdge = 2160;
  static const maxInputFrameRate = 60.0;

  /// OUTPUT bounds enforced by `VideoPlan`; inputs above them are scaled and
  /// frame-rate-converted down.
  static const maxOutputLongEdge = 1920;
  static const maxOutputShortEdge = 1080;
  static const maxOutputFrameRate = 30;

  static void checkBytes(int bytes) {
    if (bytes <= 0) throw const MediaFailure(MediaError.invalidMedia);
    if (bytes > maxInputBytes) {
      throw MediaFailure(
        MediaError.inputTooLarge,
        'Choose a file no larger than 500 MB (500,000,000 bytes). This file is ${(bytes / 1000000).ceil()} MB.',
      );
    }
  }

  static String _formatDuration(Duration d) {
    final minutes = d.inMinutes, seconds = d.inSeconds % 60;
    return minutes == 0 ? '$seconds s' : '$minutes min $seconds s';
  }

  static String _fps(double value) => value == value.roundToDouble()
      ? '${value.round()}'
      : value.toStringAsFixed(2);

  /// 8-bit and 10-bit 4:2:0 sources; output is always 8-bit 4:2:0.
  static const supportedPixelFormats = {
    'yuv420p',
    'yuvj420p',
    'yuv420p10le',
    'p010le',
  };

  static const supportedVideoCodecs = {
    'h264',
    'hevc',
    'vp8',
    'vp9',
    'mpeg4',
    'mjpeg',
  };

  static const supportedAudioCodecs = {
    'aac',
    'mp3',
    'flac',
    'vorbis',
    'opus',
    'pcm_s16le',
    'pcm_s24le',
    'pcm_s32le',
    'pcm_f32le',
    'pcm_f64le',
  };

  // Common camera AVI files use full-range, 8-bit MJPEG 4:2:2 or 4:4:4.
  // The existing scale/output pipeline converts them to 8-bit 4:2:0.
  static bool supportsPixels(MediaStreamInfo video) =>
      supportedPixelFormats.contains(video.pixelFormat) ||
      video.codec == 'mjpeg' &&
          const {
            'yuvj422p',
            'yuvj444p',
            'yuv422p',
            'yuv444p',
          }.contains(video.pixelFormat);

  /// [audioOnly] jobs map just the audio stream (`-map 0:a:0 -vn`), so video
  /// stream constraints (codec, pixel format, size, rate, rotation, Dolby
  /// Vision layering) do not apply. Bytes, duration and protected-media checks
  /// always do. HDR (PQ/HLG) video is accepted and tone mapped to SDR.
  static void check(
    MediaInfo media, {
    required int bytes,
    bool audioOnly = false,
  }) {
    checkBytes(bytes);
    if (media.isProtected) throw const MediaFailure(MediaError.protectedMedia);
    if (!audioOnly && media.hasUnsupportedDolbyVision) {
      throw const MediaFailure(MediaError.unsupportedHdr);
    }
    if (media.duration <= Duration.zero) {
      throw const MediaFailure(MediaError.invalidMedia);
    }
    if (media.duration > maxDuration) {
      throw MediaFailure(
        MediaError.durationTooLong,
        'Choose media no longer than 10 minutes. This media is ${_formatDuration(media.duration)} long; trim it first or choose a shorter file.',
      );
    }
    if (audioOnly) return;
    for (final video in media.streams.where((s) => s.isVideo)) {
      final width = video.width ?? 0, height = video.height ?? 0;
      final fps = video.frameRate;
      final nominal = video.nominalFrameRate;
      const audioHint = ' You can still extract its audio.';
      if (!supportedVideoCodecs.contains(video.codec)) {
        throw MediaFailure(
          MediaError.unsupportedProfile,
          'This video uses the ${video.codec} codec. ClipSail converts H.264, HEVC, VP8, VP9, MPEG-4 and MJPEG video.$audioHint',
        );
      }
      if (!supportsPixels(video)) {
        throw MediaFailure(
          MediaError.unsupportedProfile,
          'This video uses the ${video.pixelFormat ?? 'unknown'} pixel format. ClipSail converts 8-bit or 10-bit 4:2:0 video, plus 8-bit MJPEG 4:2:2 or 4:4:4.$audioHint',
        );
      }
      if (width <= 0 ||
          height <= 0 ||
          !video.sampleAspectRatio.isFinite ||
          video.sampleAspectRatio <= 0 ||
          video.rotation % 90 != 0) {
        throw const MediaFailure(
          MediaError.unsupportedProfile,
          'This video has unusual dimensions or rotation that ClipSail cannot convert. You can still extract its audio.',
        );
      }
      if (math.max(width, height) > maxInputLongEdge ||
          math.min(width, height) > maxInputShortEdge ||
          math.max(video.displayWidth, video.displayHeight) >
              maxInputLongEdge ||
          math.min(video.displayWidth, video.displayHeight) >
              maxInputShortEdge) {
        throw MediaFailure(
          MediaError.unsupportedProfile,
          'This video is ${video.displayWidth.round()}×${video.displayHeight.round()}. ClipSail accepts video up to 4096×2160 (4K) and converts it to at most 1080p.$audioHint',
        );
      }
      if (fps == null || !fps.isFinite || fps <= 0) {
        throw const MediaFailure(
          MediaError.unsupportedProfile,
          'This video has an unknown or variable frame rate that ClipSail cannot convert. You can still extract its audio.',
        );
      }
      final worst = nominal != null && nominal.isFinite && nominal > fps
          ? nominal
          : fps;
      if (worst > maxInputFrameRate ||
          nominal != null && (!nominal.isFinite || nominal <= 0)) {
        throw MediaFailure(
          MediaError.unsupportedProfile,
          'This video is ${_fps(worst)} fps. ClipSail accepts video up to 60 fps and converts it to at most 30 fps.$audioHint',
        );
      }
    }
  }
}
