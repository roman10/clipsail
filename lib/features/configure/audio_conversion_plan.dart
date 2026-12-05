import '../../inputs/selected_source.dart';
import '../../jobs/job_record.dart';
import '../../media/media_engine.dart';
import 'source_profile.dart';

/// The exact audio choice reviewed for one verified private input.
class AudioConversionPlan {
  const AudioConversionPlan._(
    this.source,
    this.target,
    this.edits,
    this.presetSnapshot,
    this.settings,
  );
  final SelectedSource source;
  final AudioTarget target;
  final AudioSettings? settings;
  final MediaEdits edits;
  final PresetSnapshot? presetSnapshot;
  JobRequest get request =>
      JobRequest.audio(target, edits: edits, settings: settings);
  static const bitrate = 128000;

  factory AudioConversionPlan.create({
    required SelectedSource source,
    required EngineInfo capabilities,
    required AudioTarget target,
    MediaEdits edits = const MediaEdits(),
    PresetSnapshot? presetSnapshot,
    AudioSettings? settings,
  }) {
    checkSourceProfile(
      source.media,
      bytes: source.input.bytes,
      audioOnly: true,
    );
    if (!source.media.hasAudio) throw const MediaFailure(MediaError.noAudio);
    if (source.media.duration <= Duration.zero) {
      throw const MediaFailure(MediaError.invalidMedia);
    }
    if (!capabilities.encoders.contains(target.encoder)) {
      throw const MediaFailure(MediaError.unsupportedEncoder);
    }
    if (settings != null && settings.target != target) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    final resolvedSettings =
        settings ??
        (target == AudioTarget.wav
            ? AudioSettings(target: target, edits: edits)
            : null);
    resolvedSettings?.validateFor(source.media);
    final selectedEdits = resolvedSettings?.edits ?? edits;
    selectedEdits.validateFor(source.media, audioOnly: true);
    return AudioConversionPlan._(
      source,
      target,
      selectedEdits,
      presetSnapshot,
      resolvedSettings,
    );
  }

  int get estimatedBytes =>
      ((settings?.estimatedBitrate ?? bitrate) *
              edits.outputDuration(source.media.duration).inMicroseconds /
              8000000 *
              1.03)
          .ceil();
  bool matches(SelectedSource? selection) => identical(source, selection);
}
