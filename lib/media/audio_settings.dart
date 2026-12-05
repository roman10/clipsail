import 'media_edits.dart';
import 'media_types.dart';

/// Requested audio controls. Null rate/channels allow the encoder to select a
/// compatible value; WAV explicitly defaults to 48 kHz stereo PCM16.
class AudioSettings {
  const AudioSettings({
    required this.target,
    this.bitrate,
    this.sampleRate,
    this.channels,
    this.edits = const MediaEdits(),
  });
  final AudioTarget target;
  final int? bitrate, sampleRate, channels;
  final MediaEdits edits;
  static const bitrates = {
    64000,
    96000,
    128000,
    160000,
    192000,
    256000,
    320000,
  };
  static const sampleRates = {16000, 22050, 24000, 32000, 44100, 48000};
  int? get outputSampleRate =>
      sampleRate ?? (target == AudioTarget.wav ? 48000 : null);
  int? get outputChannels => channels ?? (target == AudioTarget.wav ? 2 : null);
  int get estimatedBitrate => target == AudioTarget.wav
      ? outputSampleRate! * outputChannels! * 16
      : bitrate ?? 128000;
  void validate() {
    if (edits.mute ||
        edits.quarterTurns != 0 ||
        edits.flipHorizontal ||
        edits.flipVertical ||
        sampleRate != null && !sampleRates.contains(sampleRate) ||
        channels != null && !{1, 2}.contains(channels) ||
        target == AudioTarget.wav && bitrate != null ||
        target != AudioTarget.wav &&
            bitrate != null &&
            !bitrates.contains(bitrate) ||
        target == AudioTarget.mp3 &&
            sampleRate != null &&
            sampleRate! <= 24000 &&
            (bitrate ?? 128000) > 160000) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    if (target == AudioTarget.m4a &&
        sampleRate != null &&
        channels != null &&
        (bitrate ?? 128000) > sampleRate! * channels! * 6) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
  }

  void validateFor(MediaInfo source) {
    validate();
    final audio = source.streams
        .where((stream) => stream.type == 'audio')
        .firstOrNull;
    final rate = outputSampleRate ?? audio?.sampleRate;
    final count = outputChannels ?? audio?.channels;
    if (target == AudioTarget.m4a &&
        rate != null &&
        count != null &&
        (bitrate ?? 128000) > rate * count * 6) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    if (target == AudioTarget.mp3 &&
        bitrate != null &&
        rate != null &&
        rate <= 24000 &&
        bitrate! > 160000) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    edits.validateFor(source, audioOnly: true);
  }

  Map<String, Object?> toJson() => {
    'version': 1,
    'target': target.name,
    'bitrate': bitrate,
    'sampleRate': sampleRate,
    'channels': channels,
    'edits': edits.toJson(),
  };
  factory AudioSettings.fromJson(Map<String, dynamic> json) {
    const keys = {
      'version',
      'target',
      'bitrate',
      'sampleRate',
      'channels',
      'edits',
    };
    if (json.length != keys.length ||
        !keys.every(json.containsKey) ||
        json['version'] != 1 ||
        json['target'] is! String ||
        !AudioTarget.values.any((t) => t.name == json['target']) ||
        json['bitrate'] != null && json['bitrate'] is! int ||
        json['sampleRate'] != null && json['sampleRate'] is! int ||
        json['channels'] != null && json['channels'] is! int) {
      throw const FormatException('Invalid audio settings');
    }
    final settings = AudioSettings(
      target: AudioTarget.values.byName(json['target'] as String),
      bitrate: json['bitrate'] as int?,
      sampleRate: json['sampleRate'] as int?,
      channels: json['channels'] as int?,
      edits: MediaEdits.fromJson(json['edits'] as Map<String, dynamic>),
    );
    try {
      settings.validate();
    } on MediaFailure {
      throw const FormatException('Unsupported audio settings');
    }
    return settings;
  }
}
