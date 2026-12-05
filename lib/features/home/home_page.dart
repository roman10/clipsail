import 'package:flutter/material.dart';

import '../../app/conversion_task.dart';
import '../../inputs/input_types.dart';
import '../../shared/widgets/page_heading.dart';
import 'task_tile.dart';

/// First run: add media, or start from what the user needs. Also shown while
/// saved jobs load or when they could not be loaded; the tasks stay usable
/// because the import screen loads the session itself.
class HomePage extends StatelessWidget {
  const HomePage({
    super.key,
    required this.onSelectTask,
    this.onAddMedia,
    this.failed = false,
    this.loading = false,
    this.onReload,
  });
  final ValueChanged<ConversionTask> onSelectTask;

  /// Null hides the Add media and Browse files buttons.
  final ValueChanged<InputKind?>? onAddMedia;
  final bool failed, loading;
  final VoidCallback? onReload;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // One Column inside the list: the page is short, and a single child keeps
    // every task in the tree even when the failure notice pushes them below
    // the fold.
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
                if (loading)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 16),
                    child: LinearProgressIndicator(
                      semanticsLabel: 'Loading saved jobs',
                    ),
                  ),
                if (failed)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Saved jobs could not be loaded. Your files were retained.',
                        ),
                        if (onReload != null)
                          TextButton(
                            onPressed: onReload,
                            child: const Text('Reload saved jobs'),
                          ),
                      ],
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainer,
                    borderRadius: BorderRadius.circular(28),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: ExcludeSemantics(
                          child: Container(
                            width: 64,
                            height: 64,
                            decoration: BoxDecoration(
                              color: colors.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.videocam_outlined,
                              size: 30,
                              color: colors.onPrimary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Semantics(
                        container: true,
                        header: true,
                        child: Text(
                          'Add your first video',
                          style: text.headlineSmall,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Pick a video or audio file up to 500 MB and 10 minutes. Then choose what to make.',
                        textAlign: TextAlign.center,
                        style: text.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (onAddMedia != null) ...[
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          onPressed: () => onAddMedia!(InputKind.photos),
                          icon: const Icon(Icons.add),
                          label: const Text('Photos & videos'),
                        ),
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: () => onAddMedia!(InputKind.files),
                          icon: const Icon(Icons.folder_open_outlined),
                          label: const Text('Browse files'),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                PageHeading(
                  'Or start with what you need',
                  style: text.titleSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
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
                        'Processed on this phone. Nothing is uploaded.',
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
