import '../../media/media_engine.dart';
import '../../media/launch_limits.dart';

/// Product launch profiles. Native local-file/demuxer checks still apply.
///
/// [audioOnly] jobs ignore video stream constraints (see [LaunchLimits.check]).
void checkSourceProfile(
  MediaInfo media, {
  required int bytes,
  bool audioOnly = false,
}) {
  LaunchLimits.check(media, bytes: bytes, audioOnly: audioOnly);
  final audio = media.streams.where((s) => s.type == 'audio').firstOrNull;
  if (audio != null &&
      !LaunchLimits.supportedAudioCodecs.contains(audio.codec)) {
    throw MediaFailure(
      MediaError.unsupportedProfile,
      'This file\u2019s audio uses the ${audio.codec} codec. ClipSail supports AAC, MP3, WAV/PCM, FLAC, Vorbis and Opus audio.',
    );
  }
}
