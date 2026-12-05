import 'media_types.dart';

/// Immutable edits in the source's displayed orientation and timeline.
/// Rotation is clockwise, then horizontal/vertical flips are applied.
class MediaEdits {
  const MediaEdits({
    this.trimStart = Duration.zero,
    this.trimEnd,
    this.quarterTurns = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.mute = false,
  });
  final Duration trimStart;
  final Duration? trimEnd;
  final int quarterTurns;
  final bool flipHorizontal, flipVertical, mute;
  bool get isIdentity =>
      trimStart == Duration.zero &&
      trimEnd == null &&
      quarterTurns == 0 &&
      !flipHorizontal &&
      !flipVertical &&
      !mute;

  Duration outputDuration(Duration sourceDuration) {
    final end = trimEnd ?? sourceDuration;
    if (sourceDuration <= Duration.zero ||
        trimStart < Duration.zero ||
        end > sourceDuration ||
        end <= trimStart ||
        quarterTurns < 0 ||
        quarterTurns > 3) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
    return end - trimStart;
  }

  void validateFor(MediaInfo source, {bool audioOnly = false}) {
    outputDuration(source.duration);
    if (audioOnly &&
        (quarterTurns != 0 || flipHorizontal || flipVertical || mute)) {
      throw const MediaFailure(MediaError.unsupportedProfile);
    }
  }

  @override
  bool operator ==(Object other) =>
      other is MediaEdits &&
      trimStart == other.trimStart &&
      trimEnd == other.trimEnd &&
      quarterTurns == other.quarterTurns &&
      flipHorizontal == other.flipHorizontal &&
      flipVertical == other.flipVertical &&
      mute == other.mute;
  @override
  int get hashCode => Object.hash(
    trimStart,
    trimEnd,
    quarterTurns,
    flipHorizontal,
    flipVertical,
    mute,
  );

  Map<String, Object?> toJson() => {
    'version': 1,
    'trimStartUs': trimStart.inMicroseconds,
    'trimEndUs': trimEnd?.inMicroseconds,
    'quarterTurns': quarterTurns,
    'flipHorizontal': flipHorizontal,
    'flipVertical': flipVertical,
    'mute': mute,
  };

  factory MediaEdits.fromJson(Map<String, dynamic> json) {
    const keys = {
      'version',
      'trimStartUs',
      'trimEndUs',
      'quarterTurns',
      'flipHorizontal',
      'flipVertical',
      'mute',
    };
    if (json.keys.toSet().difference(keys).isNotEmpty ||
        !keys.every(json.containsKey) ||
        json['version'] != 1 ||
        json['trimStartUs'] is! int ||
        (json['trimEndUs'] != null && json['trimEndUs'] is! int) ||
        json['quarterTurns'] is! int ||
        json['flipHorizontal'] is! bool ||
        json['flipVertical'] is! bool ||
        json['mute'] is! bool) {
      throw const FormatException('Invalid media edit specification');
    }
    final start = json['trimStartUs'] as int;
    final end = json['trimEndUs'] as int?;
    final turns = json['quarterTurns'] as int;
    if (start < 0 || end != null && end <= start || turns < 0 || turns > 3) {
      throw const FormatException('Invalid media edit range');
    }
    return MediaEdits(
      trimStart: Duration(microseconds: start),
      trimEnd: end == null ? null : Duration(microseconds: end),
      quarterTurns: turns,
      flipHorizontal: json['flipHorizontal'] as bool,
      flipVertical: json['flipVertical'] as bool,
      mute: json['mute'] as bool,
    );
  }
}

/// Decimal seconds without locale or floating-point rounding.
String mediaTimestamp(Duration value) =>
    '${value.inMicroseconds ~/ 1000000}.${(value.inMicroseconds % 1000000).toString().padLeft(6, '0')}';

/// Output-side seek decodes preceding frames and re-encodes the selected range.
List<String> trimArguments(MediaEdits edits) => [
  if (edits.trimStart > Duration.zero) ...[
    '-ss',
    mediaTimestamp(edits.trimStart),
  ],
  if (edits.trimEnd != null) ...[
    '-t',
    mediaTimestamp(edits.trimEnd! - edits.trimStart),
  ],
];
