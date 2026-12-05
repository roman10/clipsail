import 'dart:io';

import 'media_types.dart';
import 'media_edits.dart';
import 'audio_settings.dart';
export 'audio_settings.dart';
export 'media_edits.dart';
import 'video_plan.dart';
export 'media_types.dart';
export 'video_plan.dart';

abstract interface class MediaEngine {
  Future<EngineInfo> initialize();
  Future<MediaInfo> probe(String path);
  Future<ConversionResult> extractAudio({
    required File input,
    required Directory outputDirectory,
    required AudioTarget target,
    MediaEdits edits = const MediaEdits(),
    AudioSettings? settings,
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  });
  Future<ConversionResult> convertVideo({
    required File input,
    required Directory outputDirectory,
    VideoSettings settings,
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  });
  Future<void> cancel();
}

List<String> audioArguments(
  String input,
  String output,
  AudioTarget target, {
  MediaEdits edits = const MediaEdits(),
  AudioSettings? settings,
}) {
  if (settings != null && settings.target != target) {
    throw const MediaFailure(MediaError.unsupportedProfile);
  }
  settings?.validate();
  final selectedEdits = settings?.edits ?? edits;
  return [
    '-hide_banner',
    '-nostdin',
    '-v',
    'error',
    '-n',
    '-i',
    input,
    ...trimArguments(selectedEdits),
    '-map',
    '0:a:0',
    '-vn',
    '-map_metadata',
    '-1',
    '-map_chapters',
    '-1',
    '-c:a',
    target.encoder,
    if (target != AudioTarget.wav) ...[
      '-b:a',
      settings?.bitrate == null ? '128k' : '${settings!.bitrate}',
    ],
    if ((settings?.outputSampleRate ??
            (target == AudioTarget.wav ? 48000 : null))
        case final rate?) ...[
      '-ar',
      '$rate',
    ],
    if ((settings?.outputChannels ?? (target == AudioTarget.wav ? 2 : null))
        case final channels?) ...[
      '-ac',
      '$channels',
    ],
    '-f',
    target.muxer,
    output,
  ];
}

void validateAudioInfo(
  MediaInfo source,
  MediaInfo output,
  AudioTarget target, {
  MediaEdits edits = const MediaEdits(),
  AudioSettings? settings,
}) {
  if (settings != null && settings.target != target) {
    throw const MediaFailure(MediaError.unsupportedProfile);
  }
  settings?.validateFor(source);
  final selectedEdits = settings?.edits ?? edits;
  selectedEdits.validateFor(source, audioOnly: true);
  final audio = output.streams.where((s) => s.type == 'audio').toList();
  final rate =
      settings?.outputSampleRate ?? (target == AudioTarget.wav ? 48000 : null);
  final channels =
      settings?.outputChannels ?? (target == AudioTarget.wav ? 2 : null);
  if (!output.format.split(',').contains(target.extension) ||
      audio.length != 1 ||
      audio.single.codec != target.codec ||
      output.streams.any((s) => s.isVideo) ||
      rate != null && audio.single.sampleRate != rate ||
      channels != null && audio.single.channels != channels ||
      (selectedEdits.outputDuration(source.duration) - output.duration).abs() >
          const Duration(milliseconds: 250)) {
    throw const MediaFailure(MediaError.validationFailed);
  }
}
