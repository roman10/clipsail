import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../inputs/selected_source.dart';
import '../../shared/media_labels.dart';
import '../../shared/native_ui_ids.dart';
import '../../l10n/app_strings.dart';

/// The existing size and duration label, plus the picture height for video.
String sourceDetail(
  SelectedSource source, [
  NumberStyle numbers = NumberStyle.english,
]) {
  final summary = mediaSummary(source.media, source.input.bytes, numbers);
  final video = source.media.video;
  if (video == null) return summary;
  final edge = math.min(video.displayWidth, video.displayHeight).round();
  return edge > 0 ? '$summary · ${edge}p' : summary;
}

/// Display only: a zero-width space after `-`, `_` and `.` lets a long name
/// without spaces wrap at those characters instead of mid-word.
String breakableName(String name) =>
    name.replaceAllMapped(RegExp(r'[-_.](?=.)'), (m) => '${m[0]}\u200B');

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
      // One element of its own: loose text would join the whole page's label.
      return MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              source.input.displayName ??
                  fallbackName ??
                  (video
                      ? context.tr('Selected video')
                      : context.tr('Selected audio')),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall,
            ),
            Text(
              sourceDetail(source, context.numbers),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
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
                        (video
                            ? context.tr('Selected video')
                            : context.tr('Selected audio')),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    sourceDetail(source, context.numbers),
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

/// The picked file at the top of the Add media page: a compact tile with a
/// duration badge, the name, metadata lines and an optional Replace action.
/// There is no first-frame facility for a not-yet-started staged input
/// (thumbnails are bound to saved jobs), so the tile is a placeholder that
/// never reads the file.
class SourceHeroCard extends StatelessWidget {
  const SourceHeroCard({
    super.key,
    required this.source,
    this.fallbackName,
    this.onReplace,
  });
  final SelectedSource source;
  final String? fallbackName;

  /// Null hides the Replace button.
  final VoidCallback? onReplace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final video = source.media.video;
    final name =
        source.input.displayName ??
        fallbackName ??
        (video != null
            ? context.tr('Selected video')
            : context.tr('Selected audio'));
    final technical = [
      if (video != null && video.codec != 'unknown') video.codec.toUpperCase(),
      if (video?.frameRate case final fps? when fps > 0) '${fps.round()} fps',
    ];
    // Without a first frame, a full-width 16:9 placeholder pushes every
    // action below the fold on a phone, so the tile stays compact.
    final tile = ExcludeSemantics(
      child: SizedBox.square(
        dimension: 88,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Stack(
            children: [
              Center(
                child: Icon(
                  video != null
                      ? Icons.movie_outlined
                      : Icons.audiotrack_outlined,
                  size: 36,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              Positioned(
                right: 6,
                bottom: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.inverseSurface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    child: Text(
                      mediaDuration(source.media.duration),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onInverseSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final replace = onReplace == null
        ? null
        : OutlinedButton.icon(
            onPressed: onReplace,
            icon: const Icon(Icons.swap_horiz, size: 18),
            label: Text(context.tr('Replace')),
          ).nativeUiId(NativeUiIds.sourceReplace);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                tile,
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        label: name,
                        excludeSemantics: true,
                        child: Text(
                          breakableName(name),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(sourceDetail(source, context.numbers), style: muted),
                      if (technical.isNotEmpty)
                        Text(technical.join(' · '), style: muted),
                    ],
                  ),
                ),
              ],
            ),
            if (replace != null) ...[
              const SizedBox(height: 8),
              Align(alignment: AlignmentDirectional.centerEnd, child: replace),
            ],
          ],
        ),
      ),
    );
  }
}

/// A small "Original untouched" confirmation. Screen readers hear the full
/// original sentence.
class OriginalUntouchedChip extends StatelessWidget {
  const OriginalUntouchedChip({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        label: context.tr(
          'Imported copy verified. Your original stays unchanged.',
        ),
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.verified_user_outlined,
                  size: 18,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    context.tr('Original untouched'),
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
