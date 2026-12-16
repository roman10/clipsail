import 'package:flutter/material.dart';

import '../../app/conversion_task.dart';
import '../../shared/adaptive.dart';
import '../../shared/native_ui_ids.dart';
import '../../l10n/app_strings.dart';

/// A row in the first-run task list: icon, label, description and chevron.
class TaskTile extends StatelessWidget {
  const TaskTile({super.key, required this.task, required this.onPressed});
  final ConversionTask task;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final lead = task == ConversionTask.values.first;
    return MergeSemantics(
      child: Semantics(
        identifier: NativeUiIds.homeTask(task.name),
        button: true,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 68),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: lead
                            ? colors.primary
                            : colors.secondaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        task.icon,
                        size: 22,
                        color: lead
                            ? colors.onPrimary
                            : colors.onSecondaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(context.tr(task.label), style: text.titleMedium),
                        Text(
                          context.tr(task.description),
                          style: text.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  ExcludeSemantics(
                    child: Icon(
                      Icons.chevron_right,
                      size: usesCupertino(context) ? 20 : 24,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
