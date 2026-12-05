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
import 'library_controls.dart';

/// Library tab (mocks D1, D2, D7). With no saved jobs, or while they load or
/// fail to load, it shows the first-run entry points. Otherwise it lists the
/// saved jobs with search, filters and sort, and offers Add media.
class LibraryPage extends StatelessWidget {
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
  final bool active;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session ?? const AlwaysStoppedAnimation(0),
    builder: (context, _) {
      final cupertino = usesCupertino(context);
      final saved = session != null && session!.jobs.retainedRecords.isNotEmpty;
      return Scaffold(
        appBar: saved && cupertino
            ? null
            : AppBar(
                title: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppMark(size: 28),
                    SizedBox(width: 12),
                    Flexible(
                      child: Text('Library', overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
                actions: [
                  if (onHelp != null)
                    IconButton(
                      onPressed: onHelp,
                      tooltip: 'Help',
                      icon: const Icon(Icons.help_outline),
                    ),
                ],
              ),
        body: SafeArea(
          top: !(saved && cupertino),
          child: saved
              ? RecentPage(
                  session: session,
                  thumbnailsActive: active,
                  sliverHeaderBuilder: cupertino
                      ? (context, selectResults) =>
                            CupertinoSliverNavigationBar(
                              backgroundColor: Theme.of(context)
                                  .colorScheme
                                  .surface,
                              largeTitle: const Text('Library'),
                              leading: Semantics(
                                key: const ValueKey('library-select-results'),
                                label: 'Select results',
                                onTap: selectResults,
                                button: true,
                                enabled: selectResults != null,
                                excludeSemantics: true,
                                child: CupertinoButton(
                                  padding: EdgeInsets.zero,
                                  onPressed: selectResults,
                                  child: const Text('Select'),
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    onPressed: () async {
                                      await session?.stopLibraryThumbnail();
                                      if (context.mounted) {
                                        await chooseMedia(context, onAddMedia);
                                      }
                                    },
                                    tooltip: 'Add media',
                                    icon: const Icon(Icons.add),
                                  ),
                                  if (onHelp != null)
                                    IconButton(
                                      onPressed: onHelp,
                                      tooltip: 'Help',
                                      icon: const Icon(Icons.help_outline),
                                    ),
                                ],
                              ),
                            )
                      : null,
                  failed: failed,
                  onReload: onReload,
                  onOpen: onOpen,
                  onOpenQueue: onOpenQueue,
                  // Keeps the last row clear of the floating button.
                  bottomPadding: cupertino ? 32 : 96,
                )
              : HomePage(
                  onSelectTask: onSelectTask,
                  onAddMedia: onAddMedia,
                  failed: failed,
                  loading: session == null && !failed,
                  onReload: onReload,
                ),
        ),
        floatingActionButton: saved && !cupertino
            ? FloatingActionButton.extended(
                onPressed: () async {
                  await session?.stopLibraryThumbnail();
                  if (context.mounted) await chooseMedia(context, onAddMedia);
                },
                icon: const Icon(Icons.add),
                label: const Text('Add media'),
              )
            : null,
      ).nativeUiId(NativeUiIds.libraryRoute, mergeDescendants: false);
    },
  );
}
