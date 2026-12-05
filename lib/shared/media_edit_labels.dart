import '../media/media_edits.dart';

/// Millisecond precision for reviewed trim points, including clips under a second.
String editTime(Duration value) {
  final milliseconds = value.inMilliseconds;
  final seconds = (milliseconds ~/ 1000) % 60;
  final minutes = milliseconds ~/ 60000;
  final fraction = (milliseconds % 1000).toString().padLeft(3, '0');
  return '$minutes:${seconds.toString().padLeft(2, '0')}.$fraction';
}

/// Describe only the durable edit request. Never derive edits from the current
/// selection or from the encoded result's dimensions/audio streams.
List<String> mediaEditLabels(MediaEdits edits) => [
  if (edits.trimStart != Duration.zero || edits.trimEnd != null)
    'Trim: ${editTime(edits.trimStart)} to ${edits.trimEnd == null ? 'end' : editTime(edits.trimEnd!)}',
  if (edits.quarterTurns != 0)
    'Rotation: ${edits.quarterTurns * 90}° clockwise',
  if (edits.flipHorizontal) 'Flipped horizontally',
  if (edits.flipVertical) 'Flipped vertically',
  if (edits.mute) 'No sound',
];
