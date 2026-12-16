import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../shared/media_labels.dart';
import '../../shared/native_ui_ids.dart';

/// The size line under a setup page. States the saving only when the estimate
/// is clearly below the original; otherwise the plain estimate.
String estimateSummary({
  required int estimated,
  required int original,
  NumberStyle numbers = NumberStyle.english,
}) {
  final percent = _savingPercent(estimated: estimated, original: original);
  return percent >= 1
      ? '≈ ${mediaSize(estimated, numbers)} · about ${numbers.percent(percent.clamp(1, 99))} smaller · estimate'
      : 'Estimated size: ${mediaSize(estimated, numbers)}';
}

int _savingPercent({required int estimated, required int original}) =>
    original > 0 ? ((1 - estimated / original) * 100).round() : 0;

/// A visibly larger estimate. Colors the meter and explains why.
bool _grows({required int estimated, required int original}) =>
    original > 0 &&
    _savingPercent(estimated: estimated, original: original) < 0;

/// Secondary line of the before → after bar: the saving, or that the result is
/// larger than the original, otherwise only that the figure is an estimate.
///
/// With [estimatedMax] (the upper end of the range) the saving is a range
/// ("20–48% smaller"), or "Up to 48% smaller" when the upper end is no
/// smaller than the original.
String estimateDetail(
  BuildContext context, {
  required int estimated,
  required int original,
  int? estimatedMax,
}) {
  final percent = _savingPercent(estimated: estimated, original: original);
  if (percent >= 1 && estimatedMax != null && estimatedMax > estimated) {
    final worst = _savingPercent(estimated: estimatedMax, original: original);
    final best = percent.clamp(1, 99);
    if (worst < 1) return context.tr('Up to {0}% smaller · estimate', [best]);
    if (worst < best) {
      return context.tr('{0}% smaller · estimate', [
        '${worst.clamp(1, 99)}–$best',
      ]);
    }
  }
  return percent >= 1
      ? context.tr('{0}% smaller · estimate', [percent.clamp(1, 99)])
      : _grows(estimated: estimated, original: original)
      ? context.tr('Larger than original · estimate')
      : context.tr('Estimate');
}

/// Sticky bottom bar of a setup page: the estimate above one Start button
/// named for the action. It wraps rather than clips at large text sizes.
///
/// With [estimatedBytes] the bar shows the original size → the estimate as
/// the largest figure, a secondary [detail] line (by default the saving) and a
/// thin meter of estimate/original. Otherwise it shows the plain [summary].
///
/// While Start is disabled for a reason the person should know,
/// [disabledReason] adds one short muted line under the button.
class SetupBar extends StatelessWidget {
  const SetupBar({
    super.key,
    required this.label,
    required this.onPressed,
    this.summary,
    this.actionIdentifier,
    this.originalBytes,
    this.estimatedBytes,
    this.estimatedMaxBytes,
    this.detail,
    this.disabledReason,
    this.disabledReasonIdentifier,
  });
  final String label;
  final VoidCallback? onPressed;
  final String? summary;

  /// Optional ID belongs to the Start leaf, never its estimate/summary group.
  final String? actionIdentifier;

  /// Source size, shown before the estimate and used for the meter.
  final int? originalBytes;

  /// Estimated output size. Takes precedence over [summary].
  final int? estimatedBytes;

  /// Upper end of the estimate. When larger than [estimatedBytes] the bar
  /// shows the range, e.g. "≈ 1.7–4.4 MB".
  final int? estimatedMaxBytes;

  /// Replaces the default secondary line under the estimate.
  final String? detail;

  /// Why Start is unavailable. Shown only while [onPressed] is null, and only
  /// once that has lasted [disabledReasonDelay]; it is a separate live-region
  /// node, never part of the Start button's label.
  final String? disabledReason;

  /// Optional ID of the [disabledReason] line.
  final String? disabledReasonIdentifier;

  /// Shorter waits, such as a quick filmstrip, never flash the line.
  static const disabledReasonDelay = Duration(milliseconds: 500);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (estimatedBytes case final estimated?) ...[
                    _estimate(context, estimated),
                    const SizedBox(height: 8),
                  ] else if (summary != null) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(summary!, style: theme.textTheme.titleSmall),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (actionIdentifier case final identifier?)
                    FilledButton(
                      onPressed: onPressed,
                      child: Text(label),
                    ).nativeUiId(identifier)
                  else
                    FilledButton(onPressed: onPressed, child: Text(label)),
                  if (onPressed == null && disabledReason != null)
                    _DisabledReason(
                      disabledReason!,
                      identifier: disabledReasonIdentifier,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _estimate(BuildContext context, int estimated) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final original = originalBytes ?? 0;
    final known = original > 0;
    final secondary =
        detail ??
        (known
            ? estimateDetail(
                context,
                estimated: estimated,
                original: original,
                estimatedMax: estimatedMaxBytes,
              )
            : context.tr('Estimate'));
    final max = estimatedMaxBytes ?? estimated;
    final figure = mediaSizeRange(estimated, max, context.numbers);
    final after = '≈ $figure';
    final spoken = known
        ? '${context.tr('{0} to about {1}', [mediaSize(original, context.numbers), figure])}. $secondary'
        : '$after. $secondary';
    return Semantics(
      liveRegion: true,
      container: true,
      label: spoken,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 8,
              children: [
                if (known)
                  Text(
                    '${mediaSize(original, context.numbers)} →',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                Text(
                  after,
                  // A range is longer, so it is set a step smaller to stay on
                  // one line at large text sizes.
                  style:
                      (max > estimated
                              ? theme.textTheme.titleMedium
                              : theme.textTheme.titleLarge)
                          ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            Text(
              secondary,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (known) ...[
              const SizedBox(height: 6),
              // A plain bar, not a progress indicator: nothing is loading.
              ClipRRect(
                key: const ValueKey('setup-estimate-meter'),
                borderRadius: BorderRadius.circular(2),
                child: SizedBox(
                  height: 4,
                  child: ColoredBox(
                    color: scheme.surfaceContainerHighest,
                    // Expand so each fill gets the bar's full height; a loose
                    // Stack lets a childless ColoredBox collapse to zero.
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // The uncertain stretch up to the range's upper end.
                        if (max > estimated)
                          FractionallySizedBox(
                            alignment: AlignmentDirectional.centerStart,
                            widthFactor: (max / original).clamp(0.0, 1.0),
                            child: ColoredBox(
                              color: scheme.primary.withValues(alpha: 0.3),
                            ),
                          ),
                        FractionallySizedBox(
                          alignment: AlignmentDirectional.centerStart,
                          widthFactor: (estimated / original).clamp(0.0, 1.0),
                          child: ColoredBox(
                            color:
                                _grows(estimated: estimated, original: original)
                                ? scheme.error
                                : scheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DisabledReason extends StatefulWidget {
  const _DisabledReason(this.text, {this.identifier});
  final String text;
  final String? identifier;

  @override
  State<_DisabledReason> createState() => _DisabledReasonState();
}

class _DisabledReasonState extends State<_DisabledReason> {
  Timer? _delay;
  bool _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_shown) return;
    // A route opened from Setup (Pro plans, a sample) can hold the owner
    // itself. Count only the time this page is the one being looked at.
    if (ModalRoute.isCurrentOf(context) ?? true) {
      _delay ??= Timer(
        SetupBar.disabledReasonDelay,
        () => setState(() => _shown = true),
      );
    } else {
      _delay?.cancel();
      _delay = null;
    }
  }

  @override
  void dispose() {
    _delay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_shown) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        key: const ValueKey('setup-start-reason'),
        container: true,
        liveRegion: true,
        identifier: widget.identifier,
        child: Text(
          widget.text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
