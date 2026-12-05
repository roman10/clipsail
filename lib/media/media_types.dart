import 'dart:io';

import 'media_info.dart';
export 'media_info.dart';

enum AudioTarget {
  mp3('mp3', 'mp3', 'libmp3lame', 'mp3'),
  m4a('m4a', 'ipod', 'aac', 'aac'),
  wav('wav', 'wav', 'pcm_s16le', 'pcm_s16le');

  const AudioTarget(this.extension, this.muxer, this.encoder, this.codec);
  final String extension, muxer, encoder, codec;
}

enum MediaStage { inspecting, planning, processing, correction, validating }

enum MediaError {
  inputTooLarge,
  durationTooLong,
  inputUnavailable,
  unsupportedInput,
  invalidMedia,
  noAudio,
  noVideo,
  unsupportedEncoder,
  encoderUnavailable,
  unsupportedHdr,
  protectedMedia,
  unsupportedProfile,
  targetSizeUnavailable,
  targetTooSmall,
  targetUnreachable,
  insufficientStorage,
  storageUnavailable,
  busy,
  canceled,
  processingFailed,
  validationFailed,
  lifecycleUnavailable,
  interrupted,
}

class MediaFailure implements Exception {
  const MediaFailure(this.code, [this.detail]);
  final MediaError code;

  /// Specific, user-facing reason for this occurrence. Not persisted; job
  /// records store only [code].
  final String? detail;
  String get message => detail ?? _defaultMessage;
  String get _defaultMessage => switch (code) {
    MediaError.inputTooLarge =>
      'Choose a file no larger than 500 MB (500,000,000 bytes).',
    MediaError.durationTooLong => 'Choose media no longer than 10 minutes.',
    MediaError.inputUnavailable => 'The selected file is no longer available.',
    MediaError.unsupportedInput => 'Choose a self-contained local media file. Network streams and playlists are not supported.',
    MediaError.invalidMedia =>
      'This file could not be read as supported media.',
    MediaError.noAudio => 'This file has no audio track.',
    MediaError.noVideo => 'This file has no video track.',
    MediaError.unsupportedEncoder =>
      'The required encoder is missing from this build.',
    MediaError.encoderUnavailable =>
      'This device could not start the requested video encoder.',
    MediaError.unsupportedHdr => 'This video uses a Dolby Vision format without a standard HDR base layer (for example, profile 5), which ClipSail cannot convert. Choose another video; you can still extract its audio.',
    MediaError.protectedMedia =>
      'Protected or encrypted media cannot be converted.',
    MediaError.unsupportedProfile =>
      'ClipSail cannot convert this file\u2019s format or settings. Choose a different file or setting.',
    MediaError.targetSizeUnavailable => 'Custom target sizes are not available in this release. Choose a quality level to create a new job. Earlier results are kept.',
    MediaError.targetTooSmall =>
      'The requested size is too small for the duration and audio settings.',
    MediaError.targetUnreachable => 'This video could not meet the size limit.',
    MediaError.insufficientStorage =>
      'There is not enough space to safely complete this operation.',
    MediaError.storageUnavailable =>
      'Available storage could not be checked. Try again before converting.',
    MediaError.busy => 'Wait for the current operation to finish.',
    MediaError.canceled => 'Conversion canceled. Incomplete output removed.',
    MediaError.processingFailed => 'Something went wrong while converting. Try again, or choose a different file.',
    MediaError.validationFailed => 'The converted file failed a quality check and was discarded. Try again.',
    MediaError.lifecycleUnavailable =>
      'Processing could not start. Keep the app open and try again.',
    MediaError.interrupted =>
      'Processing stopped. Restart this conversion from saved jobs.',
  };
  @override
  String toString() => message;
}

class EngineInfo {
  const EngineInfo({
    required this.ffmpegVersion,
    required this.wrapperVersion,
    required this.encoders,
    required this.externalLibraries,
    this.localOnlyBuild = false,
    this.inputProtocols = const {},
  });
  final String ffmpegVersion, wrapperVersion;

  /// Compiled components, not a claim of device hardware availability.
  final Set<String> encoders;
  final List<String> externalLibraries;
  final bool localOnlyBuild;
  final Set<String> inputProtocols;
}

class ConversionResult {
  const ConversionResult({
    required this.file,
    required this.media,
    required this.bytes,
    this.attempts = 1,
    this.encoder = '',
    this.elapsed = Duration.zero,
  });
  final File file;
  final MediaInfo media;
  final int bytes, attempts;
  final String encoder;
  final Duration elapsed;
}
