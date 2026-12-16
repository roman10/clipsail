import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../shared/media_labels.dart';
import '../queue/card_surface.dart';

String _plain(String source, [List<Object?> values = const []]) =>
    source.replaceAllMapped(
      RegExp(r'\{(\d+)\}'),
      (m) => values[int.parse(m[1]!)].toString(),
    );

/// Full precise description of a size change, e.g. "78.4% smaller · saved 7.8
/// MB". Used by the savings panel's semantics label; pass the context's `tr`
/// to translate it (the English source strings are the catalog keys).
String sizeDifference(
  int source,
  int output, [
  String Function(String source, [List<Object?> values]) tr = _plain,
  NumberStyle numbers = NumberStyle.english,
]) {
  if (source <= 0) return tr('Original size unavailable');
  if (source == output) return tr('Same size as your original');
  final difference = (output - source).abs() / source * 100;
  final slight = difference < .1;
  final amount = numbers.percent(difference.toStringAsFixed(1));
  if (output < source) {
    final saved = mediaSize(source - output, numbers);
    return slight
        ? tr('Slightly smaller · saved {0}', [saved])
        : tr('{0} smaller · saved {1}', [amount, saved]);
  }
  final was = mediaSize(source, numbers);
  return slight
      ? tr('Slightly larger · was {0}', [was])
      : tr('{0} larger · was {1}', [amount, was]);
}

/// The headline of the result: how much smaller (or larger) the file became,
/// with both sizes drawn on one shared scale.
class ResultSavings extends StatelessWidget {
  const ResultSavings({
    super.key,
    required this.before,
    required this.after,
    this.note,
    this.limitBytes,
    this.extractedFromVideo = false,
  });
  final int before, after;

  /// The result is the audio of a video source. Comparing sizes would read as
  /// compression, so the panel shows the audio file's size and where it came
  /// from, with no smaller/saved claim and no bars.
  final bool extractedFromVideo;
  final String? note;

  /// A size limit drawn on both bars, so an over-limit result reads at a glance.
  final int? limitBytes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    if (extractedFromVideo && before > 0) return _extracted(context, muted);
    final limit = limitBytes;
    final scale = [before, after, ?limit].reduce((a, b) => a > b ? a : b);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 900);
    final known = before > 0;
    final smaller = after < before;
    final same = after == before;
    final percent = known ? (after - before).abs() / before * 100 : 0.0;
    final rounded = percent.round();
    final headline = !known
        ? context.tr('Original size unavailable')
        : same
        ? context.tr('Same size')
        : rounded < 1
        ? '<1${context.numbers.spaceBeforePercent ? '\u00A0' : ''}%'
        : context.numbers.percent(rounded);
    final suffix = !known || same
        ? null
        : smaller
        ? context.tr('smaller')
        : context.tr('larger');
    return CardSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              container: true,
              label:
                  '${sizeDifference(before, after, context.tr, context.numbers)}. '
                  '${context.tr('Original')} ${mediaSize(before, context.numbers)}, '
                  '${context.tr('Result')} ${mediaSize(after, context.numbers)}.'
                  '${limit == null ? '' : ' ${context.tr('{0} limit', [mediaSize(limit, context.numbers)])}.'}',
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TweenAnimationBuilder<double>(
                          tween: Tween(
                            begin: reduceMotion ? rounded.toDouble() : 0,
                            end: rounded.toDouble(),
                          ),
                          duration: duration,
                          curve: Curves.easeOutCubic,
                          builder: (context, value, _) => Text(
                            known && !same && rounded >= 1
                                ? context.numbers.percent(value.round())
                                : headline,
                            style: theme.textTheme.displaySmall?.copyWith(
                              color: smaller || same
                                  ? scheme.primary
                                  : scheme.onSurface,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (suffix != null)
                          Text(suffix, style: theme.textTheme.titleLarge),
                        if (known && smaller)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              child: Text(
                                context.tr('Saved {0}', [
                                  mediaSize(before - after, context.numbers),
                                ]),
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: scheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _SizeBar(
                      key: const Key('result-before'),
                      label: context.tr('Original'),
                      bytes: before,
                      fraction: scale <= 0 ? 0 : before / scale,
                      limit: limit == null || scale <= 0 ? null : limit / scale,
                      duration: duration,
                      muted: true,
                    ),
                    const SizedBox(height: 12),
                    _SizeBar(
                      key: const Key('result-after'),
                      label: context.tr('Result'),
                      bytes: after,
                      fraction: scale <= 0 ? 0 : after / scale,
                      limit: limit == null || scale <= 0 ? null : limit / scale,
                      duration: duration,
                    ),
                    if (limit != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        '│ ${context.tr('{0} limit', [mediaSize(limit, context.numbers)])}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: ClipSailColors.of(context).caution,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (note != null) ...[
              const SizedBox(height: 12),
              Semantics(container: true, child: Text(note!, style: muted)),
            ],
          ],
        ),
      ),
    );
  }
}

extension on ResultSavings {
  Widget _extracted(BuildContext context, TextStyle? muted) {
    final theme = Theme.of(context);
    final from = context.tr('From a {0} video', [
      mediaSize(before, context.numbers),
    ]);
    return CardSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              container: true,
              label: context.tr('{0} audio file. Extracted from a {1} video.', [
                mediaSize(after, context.numbers),
                mediaSize(before, context.numbers),
              ]),
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          mediaSize(after, context.numbers),
                          style: theme.textTheme.displaySmall?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          context.tr('audio file'),
                          style: theme.textTheme.titleLarge,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(from, style: muted),
                  ],
                ),
              ),
            ),
            if (note != null) ...[
              const SizedBox(height: 12),
              Semantics(container: true, child: Text(note!, style: muted)),
            ],
          ],
        ),
      ),
    );
  }
}

class _SizeBar extends StatelessWidget {
  const _SizeBar({
    super.key,
    required this.label,
    required this.bytes,
    required this.fraction,
    required this.duration,
    this.limit,
    this.muted = false,
  });
  final String label;
  final int bytes;
  final double fraction;
  final double? limit;
  final Duration duration;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final target = fraction.clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Text(
              mediaSize(bytes, context.numbers),
              style: theme.textTheme.titleMedium,
            ),
          ],
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 12,
          child: Stack(
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 2,
                bottom: 2,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: ColoredBox(
                          color: scheme.surfaceContainerHighest,
                        ),
                      ),
                      Positioned.fill(
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(
                            begin: duration == Duration.zero ? target : 0,
                            end: target,
                          ),
                          duration: duration,
                          curve: Curves.easeOutCubic,
                          builder: (context, value, _) => FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: value,
                            child: ColoredBox(
                              color: muted
                                  ? scheme.onSurfaceVariant
                                  : scheme.primary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (limit != null)
                Positioned.fill(
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: limit!.clamp(0.0, 1.0),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: SizedBox(
                        width: 2,
                        child: ColoredBox(
                          color: ClipSailColors.of(context).caution,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
