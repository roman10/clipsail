import 'dart:math' as math;

import 'hdr_tone_map.dart';
import 'launch_limits.dart';
import 'media_types.dart';
import 'media_edits.dart';

enum VideoEncoder {
  mediaCodec('h264_mediacodec'),
  videoToolbox('h264_videotoolbox');

  const VideoEncoder(this.name);
  final String name;
}

class VideoSettings {
  const VideoSettings({
    this.edits = const MediaEdits(),
    this.targetWidth,
    this.targetHeight,
    this.preserveAspectRatio = true,
    this.advancedControls = false,
    this.maxLongEdge = 1920,
    this.maxShortEdge = 1080,
    this.frameRate = 30,
    this.videoBitrate = 2000000,
    this.audioBitrate = 128000,
    this.targetBytes,
    this.retainOversized = false,
    this.encoder,
    this.softwareEncoder = false,
    this.androidCodecName,
  });
  final MediaEdits edits;
  final int? targetWidth, targetHeight;
  final bool preserveAspectRatio;
  final bool advancedControls;
  bool get hasCustomDimensions =>
      targetWidth != null || targetHeight != null || !preserveAspectRatio;
  final int maxLongEdge, maxShortEdge, frameRate, videoBitrate, audioBitrate;
  final int? targetBytes;
  final bool retainOversized;
  final VideoEncoder? encoder;

  /// Reserved explicit benchmark request. Rejected until a software-only path
  /// is qualified; pinned iOS VideoToolbox ignores its require_sw option.
  final bool softwareEncoder;
  final String? androidCodecName;
  Map<String, Object?> toJson() => {
    if (!edits.isIdentity) 'edits': edits.toJson(),
    if (advancedControls) 'advancedControls': true,
    if (targetWidth != null) 'targetWidth': targetWidth,
    if (targetHeight != null) 'targetHeight': targetHeight,
    if (hasCustomDimensions) 'preserveAspectRatio': preserveAspectRatio,
    'maxLongEdge': maxLongEdge,
    'maxShortEdge': maxShortEdge,
    'frameRate': frameRate,
    'videoBitrate': videoBitrate,
    'audioBitrate': audioBitrate,
    'targetBytes': targetBytes,
    if (retainOversized) 'retainOversized': true,
    'encoder': encoder?.name,
    'softwareEncoder': softwareEncoder,
    'androidCodecName': androidCodecName,
  };
  factory VideoSettings.fromJson(Map<String, dynamic> json) {
    if ((json.containsKey('advancedControls') ||
            json.containsKey('edits') ||
            json.containsKey('targetWidth') ||
            json.containsKey('targetHeight') ||
            json.containsKey('preserveAspectRatio')) &&
        json.keys.any(
          (key) => !{
            'edits',
            'advancedControls',
            'targetWidth',
            'targetHeight',
            'preserveAspectRatio',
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
          }.contains(key),
        )) {
      throw const FormatException('Unknown edited video setting');
    }
    if (json.containsKey('preserveAspectRatio') &&
        json['preserveAspectRatio'] is! bool) {
      throw const FormatException('Invalid aspect ratio control');
    }
    if (json.containsKey('advancedControls') &&
        json['advancedControls'] is! bool) {
      throw const FormatException('Invalid advanced control flag');
    }
    if (json['encoder'] != null &&
        !VideoEncoder.values.any((e) => e.name == json['encoder'])) {
      throw const FormatException('Unknown video encoder');
    }
    return VideoSettings(
      advancedControls: json['advancedControls'] == true,
      targetWidth: json['targetWidth'] as int?,
      targetHeight: json['targetHeight'] as int?,
      preserveAspectRatio: json['preserveAspectRatio'] as bool? ?? true,
      edits: json['edits'] == null
          ? const MediaEdits()
          : MediaEdits.fromJson(json['edits'] as Map<String, dynamic>),
      maxLongEdge: json['maxLongEdge'] as int,
      maxShortEdge: json['maxShortEdge'] as int,
      frameRate: json['frameRate'] as int,
      videoBitrate: json['videoBitrate'] as int,
      audioBitrate: json['audioBitrate'] as int,
      targetBytes: json['targetBytes'] as int?,
      retainOversized: json['retainOversized'] == true,
      encoder: VideoEncoder.values
          .where((e) => e.name == json['encoder'])
          .firstOrNull,
      softwareEncoder: json['softwareEncoder'] == true,
      androidCodecName: json['androidCodecName'] as String?,
    );
  }
}

class VideoPlan {
  const VideoPlan({
    required this.width,
    required this.height,
    required this.frameRate,
    required this.videoBitrate,
    required this.audioBitrate,
    required this.encoder,
    required this.settings,
    required this.duration,
    this.toneMapFilters = const [],
    this.dropsFramesFirst = false,
  });
  final int width, height, frameRate, videoBitrate, audioBitrate;

  /// Builtin HDR-to-SDR filters for an HDR source; empty for SDR sources.
  final List<String> toneMapFilters;
  bool get toneMapsHdr => toneMapFilters.isNotEmpty;

  /// The source runs faster than [frameRate], so `fps` goes first and the
  /// resize/tone-map work only touches frames that are kept. Slower sources
  /// keep `fps` last: duplicating frames before resizing would repeat work.
  final bool dropsFramesFirst;
  final VideoEncoder encoder;
  final VideoSettings settings;
  final Duration duration;
  static const minimumVideoBitrate = 64000;
  int get containerReserve => reserveFor(settings.targetBytes ?? 0);
  int get audioBytes =>
      (audioBitrate * duration.inMicroseconds / 8000000).ceil();
  static int reserveFor(int bytes) => math.max(16384, (bytes * .03).ceil());
  factory VideoPlan.create(
    MediaInfo source,
    VideoSettings settings,
    VideoEncoder encoder,
  ) {
    if (settings.softwareEncoder) {
      throw const MediaFailure(MediaError.unsupportedEncoder);
    }
    if (source.isProtected) throw const MediaFailure(MediaError.protectedMedia);
    if (source.hasUnsupportedDolbyVision) {
      throw const MediaFailure(MediaError.unsupportedHdr);
    }
    final video = source.video;
    if (video == null) throw const MediaFailure(MediaError.noVideo);
    if ((video.width ?? 0) <= 0 ||
        (video.height ?? 0) <= 0 ||
        !video.displayWidth.isFinite ||
        !video.displayHeight.isFinite ||
        video.displayWidth <= 0 ||
        video.displayHeight <= 0 ||
        video.rotation % 90 != 0) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    if (source.duration <= Duration.zero) {
      throw const MediaFailure(MediaError.invalidMedia);
    }
    if (settings.retainOversized && settings.targetBytes == null ||
        settings.maxLongEdge < 2 ||
        settings.maxShortEdge < 2 ||
        settings.maxLongEdge > LaunchLimits.maxOutputLongEdge ||
        settings.maxShortEdge > LaunchLimits.maxOutputShortEdge ||
        settings.frameRate < 1 ||
        settings.frameRate > LaunchLimits.maxOutputFrameRate ||
        settings.videoBitrate < minimumVideoBitrate ||
        settings.audioBitrate < 32000 ||
        settings.audioBitrate > 320000) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    settings.edits.validateFor(source);
    final duration = settings.edits.outputDuration(source.duration);
    final displayWidth = settings.edits.quarterTurns.isOdd
        ? video.displayHeight
        : video.displayWidth;
    final displayHeight = settings.edits.quarterTurns.isOdd
        ? video.displayWidth
        : video.displayHeight;
    final long = math.max(displayWidth, displayHeight);
    final short = math.min(displayWidth, displayHeight);
    var scale = math.min(
      1.0,
      math.min(settings.maxLongEdge / long, settings.maxShortEdge / short),
    );
    final targetWidth = settings.targetWidth,
        targetHeight = settings.targetHeight;
    if (targetWidth != null &&
            (targetWidth < 2 || targetWidth > 1920 || targetWidth.isOdd) ||
        targetHeight != null &&
            (targetHeight < 2 || targetHeight > 1920 || targetHeight.isOdd) ||
        targetWidth != null &&
            targetHeight != null &&
            math.min(targetWidth, targetHeight) > 1080) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    late final int width, height;
    if (settings.preserveAspectRatio) {
      if (targetWidth != null) {
        scale = math.min(scale, targetWidth / displayWidth);
      }
      if (targetHeight != null) {
        scale = math.min(scale, targetHeight / displayHeight);
      }
      width = math.max(2, (displayWidth * scale / 2).floor() * 2);
      height = math.max(2, (displayHeight * scale / 2).floor() * 2);
    } else {
      if (targetWidth == null ||
          targetHeight == null ||
          targetWidth > displayWidth ||
          targetHeight > displayHeight ||
          math.max(targetWidth, targetHeight) > settings.maxLongEdge ||
          math.min(targetWidth, targetHeight) > settings.maxShortEdge) {
        throw const MediaFailure(MediaError.unsupportedProfile);
      }
      width = targetWidth;
      height = targetHeight;
    }
    final audio = source.hasAudio && !settings.edits.mute
        ? settings.audioBitrate
        : 0;
    var bitrate = settings.videoBitrate;
    final target = settings.targetBytes;
    if (target != null) {
      final available =
          target -
          reserveFor(target) -
          (audio * duration.inMicroseconds / 8000000).ceil();
      bitrate = math.min(
        settings.videoBitrate,
        (available / duration.inMicroseconds * 8000000).floor(),
      );
      if (available <= 0 || bitrate < minimumVideoBitrate) {
        throw const MediaFailure(MediaError.targetTooSmall);
      }
    }
    return VideoPlan(
      width: width,
      height: height,
      frameRate: settings.frameRate,
      videoBitrate: bitrate,
      audioBitrate: audio,
      encoder: encoder,
      settings: settings,
      duration: duration,
      toneMapFilters: HdrToneMap.filters(video),
      dropsFramesFirst:
          math.max(video.frameRate ?? 0, video.nominalFrameRate ?? 0) >
          settings.frameRate + .1,
    );
  }
  int correctionBitrate(int actualBytes, int previousBitrate) {
    final target = settings.targetBytes!;
    final fixed = containerReserve + audioBytes;
    final corrected =
        (previousBitrate *
                (target - fixed) /
                math.max(1, actualBytes - fixed) *
                .9)
            .floor();
    if (corrected < minimumVideoBitrate) {
      throw const MediaFailure(MediaError.targetUnreachable);
    }
    return math.min(corrected, (previousBitrate * .95).floor());
  }
}

List<String> videoArguments(
  String input,
  String output,
  VideoPlan plan, {
  int? bitrate,
}) => [
  '-hide_banner',
  '-nostdin',
  '-v',
  'error',
  '-n',
  '-threads',
  '4',
  '-i',
  input,
  ...trimArguments(plan.settings.edits),
  '-map',
  '0:v:0',
  if (plan.audioBitrate > 0) ...['-map', '0:a:0'],
  '-sn',
  '-dn',
  '-map_metadata',
  '-1',
  '-map_chapters',
  '-1',
  '-vf',
  [
    if (plan.dropsFramesFirst) 'fps=${plan.frameRate}',
    if (plan.settings.edits.quarterTurns == 1) 'transpose=clock',
    if (plan.settings.edits.quarterTurns == 2) ...['hflip', 'vflip'],
    if (plan.settings.edits.quarterTurns == 3) 'transpose=cclock',
    if (plan.settings.edits.flipHorizontal) 'hflip',
    if (plan.settings.edits.flipVertical) 'vflip',
    'scale=${plan.width}:${plan.height}:flags=lanczos',
    ...plan.toneMapFilters,
    'setsar=1',
    if (!plan.dropsFramesFirst) 'fps=${plan.frameRate}',
    'format=nv12',
  ].join(','),
  '-c:v',
  plan.encoder.name,
  '-b:v',
  '${bitrate ?? plan.videoBitrate}',
  '-g',
  '${plan.frameRate * 2}',
  '-bf',
  '0',
  if (plan.toneMapsHdr) ...HdrToneMap.outputColorArguments,
  if (plan.encoder == VideoEncoder.mediaCodec) ...[
    // Synchronous NDK avoids legacy asynchronous codec callback failures.
    // The source patch lets us skip dummy-frame probing without clearing
    // global-header metadata/cropping; headers come from real packets.
    '-bsf:v',
    'extract_extradata',
    '-ndk_codec',
    '1',
    '-ndk_async',
    '0',
    '-header_probe',
    '0',
    '-bitrate_mode',
    'vbr',
    if (plan.settings.androidCodecName != null) ...[
      '-codec_name',
      plan.settings.androidCodecName!,
    ],
  ],
  if (plan.encoder == VideoEncoder.videoToolbox) ...['-allow_sw', '1'],
  if (plan.audioBitrate > 0) ...[
    '-c:a',
    'aac',
    '-b:a',
    '${plan.audioBitrate}',
  ] else
    '-an',
  '-metadata:s:v:0',
  'rotate=0',
  '-movflags',
  '+faststart',
  '-f',
  'mp4',
  output,
];

void validateVideoInfo(MediaInfo source, MediaInfo output, VideoPlan plan) {
  final video = output.video;
  if (!output.format.split(',').contains('mp4') ||
      video == null ||
      video.codec != 'h264' ||
      video.width != plan.width ||
      video.height != plan.height ||
      video.rotation % 360 != 0 ||
      (video.sampleAspectRatio - 1).abs() > .001 ||
      output.isHdr ||
      plan.toneMapsHdr && !_isSdrBt709(video) ||
      output.hasAudio != (plan.audioBitrate > 0) ||
      output.streams.any((s) => s.type == 'audio' && s.codec != 'aac') ||
      video.frameRate == null ||
      (video.frameRate! - plan.frameRate).abs() > .1 ||
      (plan.duration - output.duration).abs() >
          const Duration(milliseconds: 250)) {
    throw const MediaFailure(MediaError.validationFailed);
  }
}

/// Tone-mapped output must be 8-bit and must not carry wide-gamut or HDR
/// tags. Missing tags are tolerated: some platform encoders omit VUI color
/// signaling even when the muxer requests BT.709.
bool _isSdrBt709(MediaStreamInfo video) =>
    {null, 'bt709', 'unknown'}.contains(video.colorTransfer) &&
    {null, 'bt709', 'unknown'}.contains(video.colorPrimaries) &&
    {'yuv420p', 'yuvj420p'}.contains(video.pixelFormat);
