import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../shared/adaptive.dart';
import '../../shared/widgets/page_heading.dart';

/// Factual output rows and existing Setup actions, in one inset group on iOS.
/// Android uses the same rows inside an outlined surface. Rows grow with text.
class SetupSection extends StatelessWidget {
  const SetupSection({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = usesCupertino(context)
        ? CupertinoListSection.insetGrouped(
            margin: EdgeInsets.zero,
            backgroundColor: Colors.transparent,
            decoration: BoxDecoration(color: scheme.surfaceContainerLow),
            hasLeading: false,
            children: children,
          )
        : Material(
            color: scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: scheme.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var index = 0; index < children.length; index++) ...[
                  if (index > 0)
                    const Divider(height: 1, indent: 16, endIndent: 16),
                  children[index],
                ],
              ],
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageHeading(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        content,
      ],
    );
  }
}

class SetupValueRow extends StatelessWidget {
  const SetupValueRow({super.key, required this.label, required this.value});
  final String label, value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class SetupActionRow extends StatelessWidget {
  const SetupActionRow({
    super.key,
    required this.label,
    required this.description,
    required this.icon,
    required this.onPressed,
  });
  final String label, description;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        child: usesCupertino(context)
            ? CupertinoListTile.notched(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 12),
                title: Text(
                  label,
                  maxLines: 4,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      description,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                trailing: ExcludeSemantics(
                  child: Icon(
                    Icons.chevron_right,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                onTap: onPressed,
              )
            : ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                leading: ExcludeSemantics(
                  child: Icon(icon, color: scheme.primary),
                ),
                title: Text(label, style: theme.textTheme.titleMedium),
                subtitle: Text(
                  description,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                trailing: ExcludeSemantics(
                  child: Icon(
                    Icons.chevron_right,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                onTap: onPressed,
              ),
      ),
    );
  }
}

/// iOS Setup's sound setting. No-audio sources are visibly unavailable.
class SetupSoundRow extends StatelessWidget {
  const SetupSoundRow({
    super.key,
    required this.value,
    required this.hasAudio,
    required this.onChanged,
  });
  final bool value, hasAudio;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MergeSemantics(
      child: CupertinoListTile.notched(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 12),
        title: Text(
          'Sound',
          style: theme.textTheme.titleMedium?.copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
        subtitle: Text(
          hasAudio ? (value ? 'Original sound' : 'No sound') : 'No audio track',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        trailing: CupertinoSwitch(value: value, onChanged: onChanged),
      ),
    );
  }
}
