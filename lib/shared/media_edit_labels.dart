import '../l10n/app_strings.dart';
import '../media/media_edits.dart';

/// Millisecond precision for reviewed trim points, including clips under a second.
String editTime(Duration value, [NumberStyle numbers = NumberStyle.english]) {
  final milliseconds = value.inMilliseconds;
  final seconds = (milliseconds ~/ 1000) % 60;
  final minutes = milliseconds ~/ 60000;
  final fraction = (milliseconds % 1000).toString().padLeft(3, '0');
  return '$minutes:${seconds.toString().padLeft(2, '0')}'
      '${numbers.decimalSeparator}$fraction';
}

/// Whole seconds for summaries such as the trim strip (m:ss or h:mm:ss).
/// Exact values stay in the precise trim dialog.
String shortTime(Duration value) {
  final total = value.isNegative ? 0 : value.inSeconds;
  final seconds = (total % 60).toString().padLeft(2, '0');
  final minutes = (total ~/ 60) % 60;
  final hours = total ~/ 3600;
  return hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:$seconds'
      : '$minutes:$seconds';
}

/// Describe only the durable edit request. Never derive edits from the current
/// selection or from the encoded result's dimensions/audio streams.
List<String> mediaEditLabels(
  MediaEdits edits, [
  AppStrings strings = const AppStrings({}),
]) => [
  if (edits.trimStart != Duration.zero || edits.trimEnd != null)
    strings.message('Trim: {0} to {1}', [
      editTime(edits.trimStart, strings.numbers),
      edits.trimEnd == null
          ? strings.message('end')
          : editTime(edits.trimEnd!, strings.numbers),
    ]),
  if (edits.quarterTurns != 0)
    strings.message('Rotation: {0}° clockwise', [edits.quarterTurns * 90]),
  if (edits.flipHorizontal) strings.message('Flipped horizontally'),
  if (edits.flipVertical) strings.message('Flipped vertically'),
  if (edits.mute) strings.message('No sound'),
];
