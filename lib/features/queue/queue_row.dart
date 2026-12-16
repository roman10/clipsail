import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../shared/native_ui_ids.dart';

/// Where a row sits inside its group, so the group's rounded surface and the
/// dividers can be drawn per row (reorderable lists build rows one by one).
class QueueRowPosition {
  const QueueRowPosition(this.index, this.count);
  final int index, count;
  bool get first => index == 0;
  bool get last => index == count - 1;
}

/// A secondary action on a row, offered by long-press and as a custom
/// accessibility action.
class QueueRowAction {
  const QueueRowAction(this.label, this.onSelected, {this.enabled = true});
  final String label;
  final VoidCallback onSelected;
  final bool enabled;
}

/// Rounded tonal group of [QueueRow]s separated by dividers.
class QueueRowGroup extends StatelessWidget {
  const QueueRowGroup({super.key, required this.count, required this.builder});
  final int count;
  final Widget Function(BuildContext context, QueueRowPosition position)
  builder;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < count; i++)
        builder(context, QueueRowPosition(i, count)),
    ],
  );
}

/// One compact queue entry: leading thumbnail, one-line title and subtitle,
/// optional trailing controls. The main area is one tappable, merged semantics
/// node whose label carries the full title; trailing controls stay separate.
class QueueRow extends StatelessWidget {
  const QueueRow({
    super.key,
    required this.position,
    required this.title,
    this.subtitle,
    this.subtitleIsError = false,
    this.leading,
    this.handle,
    this.trailing = const [],
    this.onTap,
    this.actions = const [],
    this.identifier,
  });
  final QueueRowPosition position;
  final String title;
  final String? subtitle;
  final bool subtitleIsError;
  final Widget? leading;

  /// Drag handle shown before the thumbnail (waiting rows).
  final Widget? handle;
  final List<Widget> trailing;
  final VoidCallback? onTap;
  final List<QueueRowAction> actions;

  /// Native UI identifier carried by the merged main node.
  final String? identifier;

  static const minHeight = 58.0;

  Future<void> _showMenu(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null || actions.isEmpty) return;
    final origin = box.localToGlobal(
      Offset(box.size.width - 16, box.size.height / 2),
      ancestor: overlay,
    );
    final selected = await showMenu<QueueRowAction>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(origin.dx, origin.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final action in actions)
          PopupMenuItem<QueueRowAction>(
            value: action,
            enabled: action.enabled,
            child: Text(action.label),
          ),
      ],
    );
    selected?.onSelected();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enabledActions = actions.where((a) => a.enabled).toList();
    final radius = Radius.circular(16);
    // Large text: trailing controls drop below so the title keeps its width.
    final stacked =
        trailing.isNotEmpty && MediaQuery.textScalerOf(context).scale(14) > 20;
    final main = Semantics(
      container: true,
      identifier: identifier,
      button: onTap != null,
      label: [title, ?subtitle].join(', '),
      onTap: onTap,
      onLongPress: enabledActions.isEmpty ? null : () => _showMenu(context),
      customSemanticsActions: {
        for (final action in enabledActions)
          CustomSemanticsAction(label: action.label): action.onSelected,
      },
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        onLongPress: actions.isEmpty ? null : () => _showMenu(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              start: handle == null ? 12 : 0,
              end: 8,
              top: 8,
              bottom: 8,
            ),
            child: Row(
              children: [
                if (leading != null) ...[leading!, const SizedBox(width: 12)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: subtitleIsError
                                ? scheme.error
                                : scheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Material(
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: position.first ? radius : Radius.zero,
          bottom: position.last ? radius : Radius.zero,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!position.first)
            Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
          if (stacked)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ?handle,
                    Expanded(child: main),
                  ],
                ),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: trailing,
                  ),
                ),
              ],
            )
          else
            Row(
              children: [
                ?handle,
                Expanded(child: main),
                ...trailing,
              ],
            ),
        ],
      ),
    );
  }
}

/// The single status banner under a queue header.
class QueueBanner extends StatelessWidget {
  const QueueBanner({super.key, required this.text, this.identifier});
  final String text;
  final String? identifier;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: colors.onSecondaryContainer),
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline,
            size: 18,
            color: colors.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: identifier == null ? label : label.nativeUiId(identifier!),
          ),
        ],
      ),
    );
  }
}
