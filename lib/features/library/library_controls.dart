import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../inputs/input_types.dart';
import '../../shared/adaptive.dart';
import 'library_model.dart';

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
        placeholder: 'Search',
        textInputAction: TextInputAction.search,
        padding: const EdgeInsetsDirectional.symmetric(vertical: 14),
        prefix: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 8),
          child: ExcludeSemantics(
            child: Icon(Icons.search, size: 20, color: colors.onSurfaceVariant),
          ),
        ),
        suffix: IconButton(
          tooltip: 'Clear search',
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
        hintText: 'Search',
        filled: true,
        fillColor: colors.surfaceContainerHigh,
        prefixIcon: const Icon(Icons.search),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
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

/// Single-select filter. Android shows chips. iOS shows a segmented control
/// for the media types and a separate button for work that needs attention.
class LibraryFilters extends StatelessWidget {
  const LibraryFilters({
    super.key,
    required this.filter,
    required this.attention,
    required this.onChanged,
  });
  final LibraryFilter filter;
  final int attention;
  final ValueChanged<LibraryFilter> onChanged;

  String _label(LibraryFilter value) => value == LibraryFilter.attention
      ? 'Needs attention${attention > 0 ? ' · $attention' : ''}'
      : value.label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (!usesCupertino(context)) {
      return Wrap(
        spacing: 8,
        children: [
          for (final value in LibraryFilter.values)
            ChoiceChip(
              label: Text(_label(value)),
              selected: filter == value,
              showCheckmark: true,
              onSelected: (_) => onChanged(value),
            ),
        ],
      );
    }
    const kinds = [LibraryFilter.all, LibraryFilter.video, LibraryFilter.audio];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CupertinoSlidingSegmentedControl<LibraryFilter>(
          groupValue: kinds.contains(filter) ? filter : null,
          backgroundColor: colors.surfaceContainerHigh,
          thumbColor: colors.primaryContainer,
          onValueChanged: (value) {
            if (value != null) onChanged(value);
          },
          children: {
            for (final value in kinds)
              value: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  value.label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: filter == value
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: filter == value
                        ? colors.onPrimaryContainer
                        : colors.onSurface,
                  ),
                ),
              ),
          },
        ),
        if (attention > 0 || filter == LibraryFilter.attention)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: filter == LibraryFilter.attention
                ? CupertinoButton.filled(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    onPressed: () => onChanged(LibraryFilter.all),
                    child: Text(_label(LibraryFilter.attention)),
                  )
                : CupertinoButton.tinted(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    onPressed: () => onChanged(LibraryFilter.attention),
                    child: Text(_label(LibraryFilter.attention)),
                  ),
          ),
      ],
    );
  }
}

/// Sort trigger with a text label for the current order: a popup menu on
/// Android and an action sheet on iOS.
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
        title: const Text('Sort by'),
        actions: [
          for (final value in LibrarySort.values)
            CupertinoActionSheetAction(
              isDefaultAction: value == sort,
              onPressed: () => Navigator.pop(context, value),
              child: Text(value.label),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ),
    );
    if (choice != null) onChanged(choice);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (usesCupertino(context)) {
      return CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        onPressed: () => _sheet(context),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(sort.label, style: const TextStyle(fontSize: 15)),
            ),
            const SizedBox(width: 4),
            const ExcludeSemantics(child: Icon(Icons.unfold_more, size: 18)),
          ],
        ),
      );
    }
    return PopupMenuButton<LibrarySort>(
      tooltip: 'Sort by',
      initialValue: sort,
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final value in LibrarySort.values)
          CheckedPopupMenuItem(
            value: value,
            checked: value == sort,
            child: Text(value.label),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Icon(Icons.swap_vert, size: 18, color: colors.onSurface),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  sort.label,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks where new media comes from: a bottom sheet on Android and an action
/// sheet on iOS. Resolves after the sheet closes with the chosen picker.
Future<void> chooseMedia(
  BuildContext context,
  ValueChanged<InputKind?> onAddMedia,
) async {
  final InputKind? kind;
  if (usesCupertino(context)) {
    kind = await showCupertinoModalPopup<InputKind>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, InputKind.photos),
            child: const Text('Photos & videos'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context, InputKind.files),
            child: const Text('Files'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ),
    );
  } else {
    kind = await showModalBottomSheet<InputKind>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Photos & videos'),
                onTap: () => Navigator.pop(context, InputKind.photos),
              ),
              ListTile(
                leading: const Icon(Icons.folder_open_outlined),
                title: const Text('Files'),
                onTap: () => Navigator.pop(context, InputKind.files),
              ),
            ],
          ),
        ),
      ),
    );
  }
  if (kind != null) onAddMedia(kind);
}

/// Labeled view choices preserve the current search/filter/selection context.
class LibraryLayoutToggle extends StatelessWidget {
  const LibraryLayoutToggle({
    super.key,
    required this.layout,
    required this.onChanged,
  });
  final LibraryLayout layout;
  final ValueChanged<LibraryLayout> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final choice in LibraryLayout.values)
        IconButton(
          tooltip: choice == LibraryLayout.list ? 'List view' : 'Grid view',
          isSelected: choice == layout,
          onPressed: () => onChanged(choice),
          icon: Icon(
            choice == LibraryLayout.list
                ? Icons.view_list_outlined
                : Icons.grid_view_outlined,
          ),
          selectedIcon: Icon(
            choice == LibraryLayout.list ? Icons.view_list : Icons.grid_view,
          ),
        ),
    ],
  );
}
