import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../inputs/input_types.dart';
import '../../shared/adaptive.dart';
import '../../shared/native_ui_ids.dart';
import 'library_model.dart';
import '../../l10n/app_strings.dart';

/// Search field: a pill-shaped Material field on Android, Cupertino field on iOS.
class LibrarySearch extends StatelessWidget {
  const LibrarySearch({
    super.key,
    required this.controller,
    required this.onChanged,
  });
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (usesCupertino(context)) {
      // Not CupertinoSearchTextField: its icons come from CupertinoIcons (the
      // app ships no cupertino_icons font) and its clear button is unlabeled.
      return CupertinoTextField(
        controller: controller,
        onChanged: onChanged,
        placeholder: context.tr('Search'),
        textInputAction: TextInputAction.search,
        padding: const EdgeInsetsDirectional.symmetric(vertical: 14),
        prefix: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 8),
          child: ExcludeSemantics(
            child: Icon(Icons.search, size: 20, color: colors.onSurfaceVariant),
          ),
        ),
        suffix: IconButton(
          tooltip: context.tr('Clear search'),
          icon: const Icon(Icons.cancel, size: 20),
          color: colors.onSurfaceVariant,
          onPressed: () {
            controller.clear();
            onChanged('');
          },
        ),
        suffixMode: OverlayVisibilityMode.editing,
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
        ),
        cursorColor: colors.primary,
        style: TextStyle(color: colors.onSurface, fontSize: 17),
        placeholderStyle: TextStyle(
          color: colors.onSurfaceVariant,
          fontSize: 17,
        ),
      );
    }
    // A plain TextField: SearchBar wraps its field in an unlabeled tappable
    // node that fails the labeled tap target guideline.
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: context.tr('Search'),
        filled: true,
        fillColor: colors.surfaceContainerHigh,
        prefixIcon: const Icon(Icons.search),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: context.tr('Clear search'),
                icon: const Icon(Icons.close),
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
              ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

/// Single-select media-type filter. Android shows a wrapping row of chips and
/// appends [trailing] (sort and layout) after it. iOS shows a
/// segmented control with [trailing] beneath it. 'Needs attention' is not a
/// chip: see LibraryAttentionStrip.
class LibraryFilters extends StatelessWidget {
  const LibraryFilters({
    super.key,
    required this.filter,
    required this.onChanged,
    this.trailing = const [],
  });
  final LibraryFilter filter;
  final ValueChanged<LibraryFilter> onChanged;
  final List<Widget> trailing;

  static const kinds = [
    LibraryFilter.all,
    LibraryFilter.video,
    LibraryFilter.audio,
  ];

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (!usesCupertino(context)) {
      // Chips wrap to a second line instead of scrolling, so no label is ever
      // clipped beside the trailing icon buttons at large text scales.
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 0,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final value in kinds)
                  ChoiceChip(
                    label: Text(context.tr(value.label)),
                    selected: filter == value,
                    showCheckmark: true,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                    onSelected: (_) => onChanged(value),
                  ),
              ],
            ),
          ),
          ...trailing,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CupertinoSlidingSegmentedControl<LibraryFilter>(
          groupValue: kinds.contains(filter) ? filter : null,
          backgroundColor: colors.surfaceContainerHigh,
          thumbColor: colors.primary,
          onValueChanged: (value) {
            if (value != null) onChanged(value);
          },
          children: {
            for (final value in kinds)
              value: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  context.tr(value.label),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: filter == value
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: filter == value
                        ? colors.onPrimary
                        : colors.onSurface,
                  ),
                ),
              ),
          },
        ),
        if (trailing.isNotEmpty)
          Row(mainAxisAlignment: MainAxisAlignment.end, children: trailing),
      ],
    );
  }
}

/// Icon-only sort trigger (the current order is in its semantics): a popup
/// menu on Android and an action sheet on iOS.
class LibrarySortMenu extends StatelessWidget {
  const LibrarySortMenu({
    super.key,
    required this.sort,
    required this.onChanged,
  });
  final LibrarySort sort;
  final ValueChanged<LibrarySort> onChanged;

  Future<void> _sheet(BuildContext context) async {
    final choice = await showCupertinoModalPopup<LibrarySort>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(context.tr('Sort by')),
        actions: [
          for (final value in LibrarySort.values)
            CupertinoActionSheetAction(
              isDefaultAction: value == sort,
              onPressed: () => Navigator.pop(context, value),
              child: Text(context.tr(value.label)),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Cancel')),
        ),
      ),
    );
    if (choice != null) onChanged(choice);
  }

  @override
  Widget build(BuildContext context) {
    final current = context.tr(sort.label);
    if (usesCupertino(context)) {
      return MergeSemantics(
        child: Semantics(
          value: current,
          child: IconButton(
            tooltip: context.tr('Sort by'),
            onPressed: () => _sheet(context),
            icon: const Icon(Icons.swap_vert),
          ),
        ),
      );
    }
    return MergeSemantics(
      child: Semantics(
        value: current,
        child: PopupMenuButton<LibrarySort>(
          tooltip: context.tr('Sort by'),
          icon: const Icon(Icons.swap_vert),
          initialValue: sort,
          onSelected: onChanged,
          itemBuilder: (_) => [
            for (final value in LibrarySort.values)
              CheckedPopupMenuItem(
                value: value,
                checked: value == sort,
                child: Text(context.tr(value.label)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Asks where new media comes from: a bottom sheet on Android and an action
/// sheet on iOS. Resolves after the sheet closes with the chosen picker.
///
/// [onImportedCopies], when given, adds an entry that opens the existing
/// imported-copies list. Callers pass it only when copies exist.
Future<void> chooseMedia(
  BuildContext context,
  ValueChanged<InputKind?> onAddMedia, {
  VoidCallback? onImportedCopies,
}) async {
  final Object? kind;
  if (usesCupertino(context)) {
    kind = await showCupertinoModalPopup<Object>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, InputKind.photos),
            child: Text(context.tr('Photos & videos')),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, InputKind.files),
            child: Text(context.tr('Files')),
          ),
          if (onImportedCopies != null)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(context, _importedCopiesChoice),
              child: Text(context.tr('Imported copies')),
            ).nativeUiId(NativeUiIds.addMediaImportedCopies),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Cancel')),
        ),
      ),
    );
  } else {
    kind = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: Text(context.tr('Photos & videos')),
                onTap: () => Navigator.pop(context, InputKind.photos),
              ),
              ListTile(
                leading: const Icon(Icons.folder_open_outlined),
                title: Text(context.tr('Files')),
                onTap: () => Navigator.pop(context, InputKind.files),
              ),
              if (onImportedCopies != null)
                ListTile(
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text(context.tr('Imported copies')),
                  onTap: () => Navigator.pop(context, _importedCopiesChoice),
                ).nativeUiId(NativeUiIds.addMediaImportedCopies),
            ],
          ),
        ),
      ),
    );
  }
  if (kind == _importedCopiesChoice) {
    onImportedCopies?.call();
  } else if (kind is InputKind) {
    onAddMedia(kind);
  }
}

const Object _importedCopiesChoice = 'imported-copies';

/// One button that offers the other layout. Changing layout keeps the
/// search, filter and selection context and never opens or probes media.
class LibraryLayoutToggle extends StatelessWidget {
  const LibraryLayoutToggle({
    super.key,
    required this.layout,
    required this.onChanged,
  });
  final LibraryLayout layout;
  final ValueChanged<LibraryLayout> onChanged;

  @override
  Widget build(BuildContext context) {
    final toGrid = layout == LibraryLayout.list;
    return IconButton(
      tooltip: toGrid ? context.tr('Grid view') : context.tr('List view'),
      onPressed: () =>
          onChanged(toGrid ? LibraryLayout.grid : LibraryLayout.list),
      icon: Icon(toGrid ? Icons.grid_view_outlined : Icons.view_list_outlined),
    );
  }
}
