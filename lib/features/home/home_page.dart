import 'package:flutter/material.dart';

import '../../app/conversion_task.dart';
import '../../inputs/input_types.dart';
import '../../shared/widgets/page_heading.dart';
import 'task_tile.dart';
import '../../l10n/app_strings.dart';

/// First run: leads with the three outcomes (each opens that task's source page);
/// plain Add media stays a secondary path. Shown only once
/// the Library loaded and holds nothing; loading and load failures have their
/// own states because saved results may still exist.
class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.onSelectTask, this.onAddMedia});
  final ValueChanged<ConversionTask> onSelectTask;

  /// Null hides the Add media and Browse files buttons.
  final ValueChanged<InputKind?>? onAddMedia;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // One Column inside the list: the page is short, and a single child keeps
    // every task in the tree.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PageHeading(
                  context.tr('What do you want to make?'),
                  style: text.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(
                  context.tr(
                    'Pick one, then choose a file. Up to 500 MB and 10 minutes.',
                  ),
                  style: text.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Material(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (final task in ConversionTask.values) ...[
                        if (task != ConversionTask.values.first)
                          const Divider(height: 1, indent: 72),
                        TaskTile(
                          task: task,
                          onPressed: () => onSelectTask(task),
                        ),
                      ],
                    ],
                  ),
                ),
                if (onAddMedia != null) ...[
                  const SizedBox(height: 24),
                  Text(
                    context.tr('Or add media first'),
                    style: text.titleSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => onAddMedia!(InputKind.photos),
                        icon: const Icon(Icons.add),
                        label: Text(context.tr('Photos & videos')),
                      ),
                      TextButton.icon(
                        onPressed: () => onAddMedia!(InputKind.files),
                        icon: const Icon(Icons.folder_open_outlined),
                        label: Text(context.tr('Browse files')),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 24),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExcludeSemantics(
                      child: Icon(
                        Icons.verified_user_outlined,
                        size: 18,
                        color: colors.primary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        context.tr(
                          'Processed on this device. Nothing is uploaded.',
                        ),
                        style: text.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
