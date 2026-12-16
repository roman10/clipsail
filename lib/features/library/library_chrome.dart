import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';

/// What the Library navigation bar may offer, decided by the list below it.
class LibraryChrome {
  const LibraryChrome({
    this.selectResults,
    this.removedCount = 0,
    this.showRemoved,
    this.selecting = false,
    this.selectedCount = 0,
    this.allSelected = false,
    this.cancelSelection,
    this.toggleAll,
  });

  /// Starts selecting results in place. Null while there is nothing to
  /// select or an operation is running.
  final VoidCallback? selectResults;

  /// Entries hidden from the Library. Zero hides the overflow menu.
  final int removedCount;
  final VoidCallback? showRemoved;

  /// The list shows checkboxes and a Save/Share/Delete bar instead of the
  /// row menus; the navigation bar shows the count, Cancel and Select all.
  final bool selecting;
  final int selectedCount;

  /// Every selectable visible result is selected: the toggle clears them.
  final bool allSelected;

  /// Null while a selected-results action runs.
  final VoidCallback? cancelSelection;
  final VoidCallback? toggleAll;
}

/// Material 'Select results' action: same identity as the iOS Select button.
class LibrarySelectAction extends StatelessWidget {
  const LibrarySelectAction({super.key, required this.chrome});
  final LibraryChrome chrome;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('library-select-results'),
    onPressed: chrome.selectResults,
    tooltip: context.tr('Select results'),
    icon: const Icon(Icons.checklist),
  );
}

/// Material app bar while selecting: close, count and Select all.
class LibrarySelectionAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const LibrarySelectionAppBar({super.key, required this.chrome});
  final LibraryChrome chrome;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) => AppBar(
    leading: IconButton(
      key: const ValueKey('library-cancel-selection'),
      onPressed: chrome.cancelSelection,
      tooltip: context.tr('Cancel'),
      icon: const Icon(Icons.close),
    ),
    title: Text(context.tr('{0} selected', [chrome.selectedCount])),
    actions: [
      IconButton(
        key: const ValueKey('library-toggle-all'),
        onPressed: chrome.toggleAll,
        tooltip: chrome.allSelected
            ? context.tr('Deselect all')
            : context.tr('Select all'),
        icon: Icon(chrome.allSelected ? Icons.deselect : Icons.select_all),
      ),
    ],
  );
}

/// Overflow menu that holds Removed entries. Empty when nothing was removed.
class LibraryOverflowMenu extends StatelessWidget {
  const LibraryOverflowMenu({super.key, required this.chrome});
  final LibraryChrome chrome;

  @override
  Widget build(BuildContext context) {
    if (chrome.removedCount <= 0) return const SizedBox.shrink();
    return PopupMenuButton<String>(
      tooltip: context.tr('More options'),
      enabled: chrome.showRemoved != null,
      onSelected: (_) => chrome.showRemoved?.call(),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'removed',
          child: Text(
            context.tr('Removed entries ({0})', [chrome.removedCount]),
          ),
        ),
      ],
    );
  }
}

/// Tonal strip that replaces the old 'Needs attention' chip.
class LibraryAttentionStrip extends StatelessWidget {
  const LibraryAttentionStrip({
    super.key,
    required this.count,
    required this.filtering,
    required this.onReview,
    required this.onShowAll,
  });
  final int count;
  final bool filtering;
  final VoidCallback onReview;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey('library-attention-strip'),
      color: colors.secondaryContainer,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 4),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.error_outline,
                size: 20,
                color: colors.onSecondaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                filtering
                    ? context.tr('Showing items that need attention')
                    : context.tr('{0} need your attention', [count]),
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: colors.onSecondaryContainer),
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: colors.onSecondaryContainer,
                minimumSize: const Size(48, 48),
              ),
              onPressed: filtering ? onShowAll : onReview,
              child: Text(
                filtering ? context.tr('Show all') : context.tr('Review'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Failure and store-warning notices: stay visible, announced when they appear.
class LibraryNoticeBanner extends StatelessWidget {
  const LibraryNoticeBanner({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.error_outline,
                  size: 20,
                  color: colors.onErrorContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  message,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: colors.onErrorContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
