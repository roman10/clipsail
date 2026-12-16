import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../shared/adaptive.dart';
import '../../shared/widgets/page_heading.dart';
import '../../l10n/app_strings.dart';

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
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            Text(value, style: theme.textTheme.bodyMedium),
          ],
        ),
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
    this.pro = false,
    this.identifier,
  });
  final String label, description;
  final IconData icon;
  final VoidCallback? onPressed;

  /// Optional native ID on the row's single merged button node.
  final String? identifier;

  /// A locked Pro action: the plain label with a small PRO badge.
  final bool pro;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MergeSemantics(
      child: Semantics(
        identifier: identifier,
        button: true,
        enabled: onPressed != null,
        child: usesCupertino(context)
            ? CupertinoListTile.notched(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 12),
                title: _title(
                  Text(
                    label,
                    maxLines: 4,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onSurface,
                    ),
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
                title: _title(Text(label, style: theme.textTheme.titleMedium)),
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

  Widget _title(Widget label) => pro
      ? Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [label, const ProBadge()],
        )
      : label;
}

/// Small PRO marker beside a locked action. Screen readers hear "Pro".
class ProBadge extends StatelessWidget {
  const ProBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final text = context.tr('Pro');
    return Semantics(
      label: text,
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.primary,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            child: Text(
              text.toUpperCase(),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A tinted notice with a warning icon for changes that affect the result,
/// such as HDR to SDR or a lower resolution. Each message is its own line.
class SetupNotice extends StatelessWidget {
  const SetupNotice({super.key, required this.messages});
  final List<String> messages;

  @override
  Widget build(BuildContext context) {
    if (messages.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.warning_amber_rounded,
                size: 20,
                color: scheme.onTertiaryContainer,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < messages.length; i++)
                    Padding(
                      padding: EdgeInsets.only(top: i == 0 ? 0 : 6),
                      child: Text(
                        messages[i],
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onTertiaryContainer,
                        ),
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

/// One muted closing line with an info icon.
class SetupFootnote extends StatelessWidget {
  const SetupFootnote(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return MergeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Icon(Icons.info_outline, size: 16, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// What Start produces, as the first row of the Output section:
/// source container/codec → MP4 · H.264, then picture and sound details.
class OutputSummaryRow extends StatelessWidget {
  const OutputSummaryRow({super.key, required this.title, this.detail});

  /// For example "MOV · HEVC → MP4 · H.264".
  final String title;

  /// For example "1920 × 1080 · up to 30 fps · Original sound".
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Icon(Icons.movie_outlined, color: scheme.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  if (detail != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      detail!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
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
          context.tr('Sound'),
          style: theme.textTheme.titleMedium?.copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
        subtitle: Text(
          hasAudio
              ? (value ? context.tr('Original sound') : context.tr('No sound'))
              : context.tr('No audio track'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        trailing: CupertinoSwitch(value: value, onChanged: onChanged),
      ),
    );
  }
}
