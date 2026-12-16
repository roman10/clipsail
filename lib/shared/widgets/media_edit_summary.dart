import 'package:flutter/material.dart';

import '../../media/media_edits.dart';
import '../media_edit_labels.dart';
import '../../l10n/app_strings.dart';

class MediaEditSummary extends StatelessWidget {
  const MediaEditSummary({
    super.key,
    required this.edits,
    this.compact = false,
  });
  final MediaEdits edits;

  /// Chips without a heading, for result pages where space is tight.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final labels = mediaEditLabels(edits, AppStrings.of(context));
    if (labels.isEmpty) return const SizedBox.shrink();
    if (compact) {
      final scheme = Theme.of(context).colorScheme;
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final label in labels)
            DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Semantics(
                  container: true,
                  child: Text(
                    label,
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              context.tr('Edits'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          for (final label in labels) Text(label),
        ],
      ),
    );
  }
}
