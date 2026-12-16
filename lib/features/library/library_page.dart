import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';

import '../../app/conversion_task.dart';
import '../../app/converter_session.dart';
import '../../inputs/input_types.dart';
import '../../shared/adaptive.dart';
import '../../shared/native_ui_ids.dart';
import '../../shared/widgets/app_mark.dart';
import '../home/home_page.dart';
import '../recent/recent_page.dart';
import 'library_chrome.dart';
import 'library_controls.dart';
import 'library_states.dart';
import '../../l10n/app_strings.dart';
import '../import/inbound_media_listener.dart' show inboundBannerVisible;

/// Library tab (mocks D1, D2, D7). With nothing saved it shows the first-run
/// entry points; while saved jobs load it shows a skeleton, and after a failed
/// load an error state, never onboarding. Otherwise it lists the saved jobs
/// with search, filters and sort, and offers Add media.
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    this.session,
    this.failed = false,
    required this.onReload,
    required this.onOpen,
    this.onOpenQueue,
    required this.onSelectTask,
    required this.onAddMedia,
    this.onHelp,
    this.onOpenImportedCopies,
    this.active = true,
  });
  final ConverterSession? session;
  final bool failed;
  final VoidCallback onReload;
  final ValueChanged<String?> onOpen;
  final VoidCallback? onOpenQueue;
  final ValueChanged<ConversionTask> onSelectTask;

  /// Opens the import flow. Null lets the user choose Photos or Files.
  final ValueChanged<InputKind?> onAddMedia;
  final VoidCallback? onHelp;

  /// Opens the existing imported-copies list. Offered in Add media only while
  /// the session holds imported copies.
  final VoidCallback? onOpenImportedCopies;
  final bool active;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  /// The list is selecting results: Add media steps aside for its bar.
  bool _selecting = false;

  ConverterSession? get session => widget.session;
  bool get failed => widget.failed;
  VoidCallback get onReload => widget.onReload;
  ValueChanged<String?> get onOpen => widget.onOpen;
  VoidCallback? get onOpenQueue => widget.onOpenQueue;
  ValueChanged<ConversionTask> get onSelectTask => widget.onSelectTask;
  ValueChanged<InputKind?> get onAddMedia => widget.onAddMedia;
  VoidCallback? get onHelp => widget.onHelp;
  bool get active => widget.active;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session ?? const AlwaysStoppedAnimation(0),
    builder: (context, _) {
      final cupertino = usesCupertino(context);
      final loaded = session != null;
      final saved = loaded && session!.jobs.retainedRecords.isNotEmpty;
      // The list (and its selection) is gone without saved jobs.
      if (!saved) _selecting = false;
      final importedCopies =
          session != null && session!.importedCopies.isNotEmpty
          ? widget.onOpenImportedCopies
          : null;
      Future<void> addMedia() async {
        await session?.stopLibraryThumbnail();
        if (context.mounted) {
          await chooseMedia(
            context,
            onAddMedia,
            onImportedCopies: importedCopies,
          );
        }
      }

      Widget help() => IconButton(
        onPressed: onHelp,
        tooltip: context.tr('Help'),
        icon: const Icon(Icons.help_outline),
      );
      // Onboarding is only for a Library that loaded and holds nothing. While
      // loading or after a failed load the user's results may still exist.
      final Widget body = saved
          ? RecentPage(
              session: session,
              thumbnailsActive: active,
              onSelectingChanged: (value) => setState(() => _selecting = value),
              appBarBuilder: cupertino
                  ? null
                  : (context, chrome) => chrome.selecting
                        ? LibrarySelectionAppBar(chrome: chrome)
                        : AppBar(
                            title: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const AppMark(size: 28),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    context.tr('Library'),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            actions: [
                              LibrarySelectAction(chrome: chrome),
                              if (onHelp != null) help(),
                              LibraryOverflowMenu(chrome: chrome),
                            ],
                          ),
              sliverHeaderBuilder: cupertino
                  ? (context, chrome) => chrome.selecting
                        ? CupertinoSliverNavigationBar(
                            backgroundColor: Theme.of(context)
                                .colorScheme
                                .surface,
                            largeTitle: Text(
                              context.tr('{0} selected', [
                                chrome.selectedCount,
                              ]),
                            ),
                            leading: CupertinoButton(
                              key: const ValueKey('library-cancel-selection'),
                              padding: EdgeInsets.zero,
                              onPressed: chrome.cancelSelection,
                              child: Text(context.tr('Cancel')),
                            ),
                            trailing: CupertinoButton(
                              key: const ValueKey('library-toggle-all'),
                              padding: EdgeInsets.zero,
                              onPressed: chrome.toggleAll,
                              child: Text(
                                chrome.allSelected
                                    ? context.tr('Deselect all')
                                    : context.tr('Select all'),
                              ),
                            ),
                          )
                        : CupertinoSliverNavigationBar(
                            backgroundColor: Theme.of(context)
                                .colorScheme
                                .surface,
                            largeTitle: Text(context.tr('Library')),
                            leading: Semantics(
                              key: const ValueKey('library-select-results'),
                              label: context.tr('Select results'),
                              onTap: chrome.selectResults,
                              button: true,
                              enabled: chrome.selectResults != null,
                              excludeSemantics: true,
                              child: CupertinoButton(
                                padding: EdgeInsets.zero,
                                onPressed: chrome.selectResults,
                                child: Text(context.tr('Select')),
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  onPressed: addMedia,
                                  tooltip: context.tr('Add media'),
                                  icon: const Icon(Icons.add),
                                ),
                                if (onHelp != null) help(),
                                LibraryOverflowMenu(chrome: chrome),
                              ],
                            ),
                          )
                  : null,
              failed: failed,
              onReload: onReload,
              onOpen: onOpen,
              onOpenQueue: onOpenQueue,
              // Keeps the last row clear of the floating button.
              bottomPadding: cupertino || _selecting ? 32 : 96,
            )
          : !loaded
          ? (failed
                ? LibraryLoadFailedView(
                    onReload: onReload,
                    onConvertSomethingNew: () =>
                        chooseMedia(context, onAddMedia),
                  )
                : const LibraryLoadingView())
          : HomePage(onSelectTask: onSelectTask, onAddMedia: onAddMedia);
      return Scaffold(
        appBar: saved
            ? null
            : AppBar(
                title: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AppMark(size: 28),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        context.tr('Library'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                actions: [if (onHelp != null) help()],
              ),
        body: saved
            ? ValueListenableBuilder<bool>(
                valueListenable: inboundBannerVisible,
                builder: (context, banner, child) => banner
                    ? MediaQuery.removePadding(
                        context: context,
                        removeTop: true,
                        child: child!,
                      )
                    : child!,
                child: SafeArea(top: false, child: body),
              )
            : SafeArea(child: body),
        floatingActionButton: saved && !cupertino && !_selecting
            ? FloatingActionButton.extended(
                onPressed: addMedia,
                icon: const Icon(Icons.add),
                label: Text(context.tr('Add media')),
              )
            : null,
      ).nativeUiId(NativeUiIds.libraryRoute, mergeDescendants: false);
    },
  );
}
