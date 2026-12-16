import 'package:flutter/material.dart';

import '../../media/media_engine.dart';
import '../../l10n/app_strings.dart';
import 'setup_section.dart';

String _identity(String source, [List<Object?> values = const []]) =>
    values.isEmpty ? source : AppStrings(const {}).message(source, values);

/// Explains changes made by the actual reviewed plan, including preset plans.
/// Source playback remains a preview of the imported file, not of this output.
List<String> outputChangeLabels(
  MediaStreamInfo source,
  VideoPlan output, {
  bool sourcePreview = false,
  String Function(String source, [List<Object?> values]) tr = _identity,
  NumberStyle numbers = NumberStyle.english,
}) {
  final labels = <String>[];
  if (output.toneMapsHdr) {
    labels.add(
      '${tr('HDR will be converted to SDR. Highlights and colors may look different.')}${sourcePreview ? ' ${tr('The source preview shows the original file.')}' : ''}',
    );
  }
  final turns = output.settings.edits.quarterTurns;
  final width = turns.isOdd ? source.displayHeight : source.displayWidth;
  final height = turns.isOdd ? source.displayWidth : source.displayHeight;
  if (output.width < width || output.height < height) {
    labels.add(
      tr('Resolution reduced from {0} × {1} to {2} × {3}.', [
        width.round(),
        height.round(),
        output.width,
        output.height,
      ]),
    );
  }
  final fps = source.frameRate;
  if (fps != null && fps.isFinite && fps > output.frameRate) {
    final sourceRate = fps == fps.roundToDouble()
        ? '${fps.round()}'
        : numbers.fixed(fps, 2);
    labels.add(
      tr('Frame rate reduced from {0} to {1} fps.', [
        sourceRate,
        output.frameRate,
      ]),
    );
  }
  return labels;
}

/// Quality-affecting changes as one tinted notice with a warning icon.
/// [leading] adds other result warnings, such as an already compact source.
class OutputChanges extends StatelessWidget {
  const OutputChanges({
    super.key,
    required this.source,
    required this.output,
    this.sourcePreview = false,
    this.leading = const [],
  });
  final MediaStreamInfo source;
  final VideoPlan output;
  final bool sourcePreview;
  final List<String> leading;

  @override
  Widget build(BuildContext context) {
    final labels = [
      ...leading,
      ...outputChangeLabels(
        source,
        output,
        sourcePreview: sourcePreview,
        tr: context.tr,
        numbers: context.numbers,
      ),
    ];
    if (labels.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: SetupNotice(messages: labels),
    );
  }
}
