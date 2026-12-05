import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../inputs/selected_source.dart';
import '../../shared/media_labels.dart';

/// The existing size and duration label, plus the picture height for video.
String sourceDetail(SelectedSource source) {
  final summary = mediaSummary(source.media, source.input.bytes);
  final video = source.media.video;
  if (video == null) return summary;
  final edge = math.min(video.displayWidth, video.displayHeight).round();
  return edge > 0 ? '$summary · ${edge}p' : summary;
}

/// The verified file a page is about: name, size, duration and resolution.
class SourceSummaryCard extends StatelessWidget {
  const SourceSummaryCard({
    super.key,
    required this.source,
    this.fallbackName,
    this.compact = false,
  });
  final SelectedSource source;

  /// Shown when the provider gave no usable display name.
  final String? fallbackName;

  /// Setup keeps factual source metadata close to its preview without a second
  /// large card. Other source-review screens retain their existing card.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final video = source.media.video != null;
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            source.input.displayName ??
                fallbackName ??
                (video ? 'Selected video' : 'Selected audio'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall,
          ),
          Text(
            sourceDetail(source),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: SizedBox.square(
                  dimension: 40,
                  child: Icon(
                    video ? Icons.movie_outlined : Icons.audiotrack_outlined,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    source.input.displayName ??
                        fallbackName ??
                        (video ? 'Selected video' : 'Selected audio'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    sourceDetail(source),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
