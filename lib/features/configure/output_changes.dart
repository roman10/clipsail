import 'package:flutter/material.dart';

import '../../media/media_engine.dart';

/// Explains changes made by the actual reviewed plan, including preset plans.
/// Source playback remains a preview of the imported file, not of this output.
List<String> outputChangeLabels(
  MediaStreamInfo source,
  VideoPlan output, {
  bool sourcePreview = false,
}) {
  final labels = <String>[];
  if (output.toneMapsHdr) {
    labels.add(
      'HDR will be converted to SDR. Highlights and colors may look different.${sourcePreview ? ' The source preview shows the original file.' : ''}',
    );
  }
  final turns = output.settings.edits.quarterTurns;
  final width = turns.isOdd ? source.displayHeight : source.displayWidth;
  final height = turns.isOdd ? source.displayWidth : source.displayHeight;
  if (output.width < width || output.height < height) {
    labels.add(
      'Resolution reduced from ${width.round()} × ${height.round()} to ${output.width} × ${output.height}.',
    );
  }
  final fps = source.frameRate;
  if (fps != null && fps.isFinite && fps > output.frameRate) {
    final sourceRate = fps == fps.roundToDouble()
        ? '${fps.round()}'
        : fps.toStringAsFixed(2);
    labels.add(
      'Frame rate reduced from $sourceRate to ${output.frameRate} fps.',
    );
  }
  return labels;
}

class OutputChanges extends StatelessWidget {
  const OutputChanges({
    super.key,
    required this.source,
    required this.output,
    this.sourcePreview = false,
  });
  final MediaStreamInfo source;
  final VideoPlan output;
  final bool sourcePreview;

  @override
  Widget build(BuildContext context) {
    final labels = outputChangeLabels(
      source,
      output,
      sourcePreview: sourcePreview,
    );
    if (labels.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final label in labels)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(label),
            ),
        ],
      ),
    );
  }
}
