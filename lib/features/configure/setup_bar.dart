import 'package:flutter/material.dart';

import '../../shared/media_labels.dart';
import '../../shared/native_ui_ids.dart';

/// The size line under a setup page. States the saving only when the estimate
/// is clearly below the original; otherwise the plain estimate.
String estimateSummary({required int estimated, required int original}) {
  final percent = original > 0 ? ((1 - estimated / original) * 100).round() : 0;
  return percent >= 1
      ? '≈ ${mediaSize(estimated)} · about ${percent.clamp(1, 99)}% smaller · estimate'
      : 'Estimated size: ${mediaSize(estimated)}';
}

/// Sticky bottom bar of a setup page: the estimate above one Start button
/// named for the action. It wraps rather than clips at large text sizes.
class SetupBar extends StatelessWidget {
  const SetupBar({
    super.key,
    required this.label,
    required this.onPressed,
    this.summary,
    this.actionIdentifier,
  });
  final String label;
  final VoidCallback? onPressed;
  final String? summary;

  /// Optional ID belongs to the Start leaf, never its estimate/summary group.
  final String? actionIdentifier;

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
                  if (summary != null) ...[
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
