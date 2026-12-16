import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../shared/adaptive.dart';
import '../../shared/widgets/page_heading.dart';
import 'setup_section.dart' show ProBadge;

/// How rows behave: choose one value and keep it, or open a destination.
enum ChoiceStyle { select, action }

/// A short marker after a row's title: a tonal "Recommended" label or the
/// filled PRO badge used for locked actions.
enum ChoiceBadge { recommended, pro }

class ChoiceItem<T> {
  const ChoiceItem({
    required this.value,
    required this.title,
    this.description,
    this.detail,
    this.icon,
    this.unavailable,
    this.badge,
  });
  final T value;
  final String title;
  final String? description;

  /// Shown inline after the title and read with it ("Recommended", "Pro").
  final ChoiceBadge? badge;

  /// A short trailing value such as an estimated size.
  final String? detail;
  final IconData? icon;

  /// Why this row cannot be chosen. It replaces the description and disables
  /// the row without hiding it.
  final String? unavailable;
}

/// A short list of choices: radio-style cards on Android, an inset grouped
/// list with check marks (or chevrons) on iOS. Every row is one merged
/// semantics node, selected or not, so screen readers hear title, description
/// and detail together.
class ChoiceList<T> extends StatelessWidget {
  const ChoiceList({
    super.key,
    required this.items,
    required this.onChanged,
    this.header,
    this.identifierFor,
    this.selected,
    this.style = ChoiceStyle.select,
  });
  final String? Function(T value)? identifierFor;
  final String? header;
  final List<ChoiceItem<T>> items;
  final T? selected;

  /// Null disables every row, for example while a conversion is starting.
  final ValueChanged<T>? onChanged;
  final ChoiceStyle style;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (header != null) ...[
        PageHeading(header!, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
      ],
      if (usesCupertino(context))
        _insetGrouped(context)
      else
        for (final item in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _card(context, item),
          ),
    ],
  );

  bool _enabled(ChoiceItem<T> item) =>
      onChanged != null && item.unavailable == null;
  bool _selected(ChoiceItem<T> item) =>
      style == ChoiceStyle.select && item.value == selected;

  /// Rows with a trailing value move it under the description at large text
  /// sizes, where a side-by-side layout would squeeze the title.
  bool _stacked(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(10) > 13;

  Widget _merged(ChoiceItem<T> item, Widget child) => MergeSemantics(
    key: ValueKey<T>(item.value),
    child: Semantics(
      identifier: identifierFor?.call(item.value),
      button: true,
      enabled: _enabled(item),
      selected: style == ChoiceStyle.select ? _selected(item) : null,
      inMutuallyExclusiveGroup: style == ChoiceStyle.select ? true : null,
      child: child,
    ),
  );

  /// The title with its badge. The badge wraps under a long title at large
  /// text sizes or narrow widths instead of squeezing it.
  Widget _title(ChoiceItem<T> item, Widget title, {required bool selected}) =>
      switch (item.badge) {
        null => title,
        final badge => Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            title,
            switch (badge) {
              ChoiceBadge.pro => const ProBadge(),
              ChoiceBadge.recommended => _RecommendedBadge(
                onSelectedCard: selected,
              ),
            },
          ],
        ),
      };

  Widget _card(BuildContext context, ChoiceItem<T> item) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = _selected(item);
    final enabled = _enabled(item);
    final stacked = _stacked(context);
    final foreground = selected
        ? scheme.onSecondaryContainer
        : scheme.onSurface;
    final muted = selected
        ? scheme.onSecondaryContainer
        : scheme.onSurfaceVariant;
    final description = item.unavailable ?? item.description;
    final leading = style == ChoiceStyle.select
        ? Icon(
            selected
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked,
            color: selected ? scheme.onSecondaryContainer : scheme.primary,
          )
        : item.icon == null
        ? null
        : Icon(item.icon, color: enabled ? scheme.primary : muted);
    final detail = item.detail == null
        ? null
        : Text(
            item.detail!,
            style: theme.textTheme.titleSmall?.copyWith(color: foreground),
          );
    return _merged(
      item,
      Material(
        color: selected
            ? scheme.secondaryContainer
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? () => onChanged!(item.value) : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  if (leading != null) ...[
                    ExcludeSemantics(child: leading),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _title(
                          item,
                          Text(
                            item.title,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: foreground,
                            ),
                          ),
                          selected: selected,
                        ),
                        if (description != null)
                          Text(
                            description,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: muted,
                            ),
                          ),
                        if (stacked && detail != null) detail,
                      ],
                    ),
                  ),
                  if (!stacked && detail != null) ...[
                    const SizedBox(width: 12),
                    detail,
                  ],
                  if (style == ChoiceStyle.action && enabled) ...[
                    const SizedBox(width: 8),
                    ExcludeSemantics(
                      child: Icon(Icons.chevron_right, color: muted),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _insetGrouped(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final stacked = _stacked(context);
    return CupertinoListSection.insetGrouped(
      margin: EdgeInsets.zero,
      backgroundColor: Colors.transparent,
      decoration: BoxDecoration(color: scheme.surfaceContainerLow),
      hasLeading: style == ChoiceStyle.action,
      children: [
        for (final item in items)
          _merged(item, _row(context, item, theme, stacked)),
      ],
    );
  }

  // Text styles are explicit: the Cupertino defaults use a secondary label
  // grey that does not reach 4.5:1 on a light grouped surface.
  Widget _row(
    BuildContext context,
    ChoiceItem<T> item,
    ThemeData theme,
    bool stacked,
  ) {
    final scheme = theme.colorScheme;
    final enabled = _enabled(item);
    final description = item.unavailable ?? item.description;
    final detailStyle = theme.textTheme.titleSmall?.copyWith(
      color: scheme.onSurface,
    );
    return CupertinoListTile.notched(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 14, 12),
      leadingToTitle: 12,
      leading: item.icon == null
          ? null
          : ExcludeSemantics(
              child: Icon(
                item.icon,
                color: enabled ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
      title: _title(
        item,
        Text(
          item.title,
          maxLines: 4,
          style: theme.textTheme.titleMedium?.copyWith(
            color: scheme.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
        selected: false,
      ),
      subtitle: description == null && !(stacked && item.detail != null)
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (description != null)
                  Text(
                    description,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (stacked && item.detail != null)
                  Text(item.detail!, maxLines: 2, style: detailStyle),
              ],
            ),
      additionalInfo: !stacked && item.detail != null
          ? Text(item.detail!, style: detailStyle)
          : null,
      trailing: style == ChoiceStyle.select
          ? ExcludeSemantics(
              child: SizedBox(
                width: 24,
                child: _selected(item)
                    ? Icon(Icons.check, color: scheme.primary)
                    : null,
              ),
            )
          : enabled
          ? ExcludeSemantics(
              child: Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
            )
          : null,
      onTap: enabled ? () => onChanged!(item.value) : null,
    );
  }
}

/// Tonal "Recommended" label. On a selected card, whose fill is already the
/// secondary container, it switches to the surface so its shape stays
/// visible. Both pairs keep text contrast at or above 4.5:1.
class _RecommendedBadge extends StatelessWidget {
  const _RecommendedBadge({required this.onSelectedCard});
  final bool onSelectedCard;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: onSelectedCard ? scheme.surface : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: Text(
          context.tr('Recommended'),
          style: theme.textTheme.labelSmall?.copyWith(
            color: onSelectedCard
                ? scheme.primary
                : scheme.onSecondaryContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
