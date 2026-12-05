import 'package:flutter/material.dart';

import '../../shared/adaptive.dart';
import '../../shared/widgets/confirm_dialog.dart';
import '../../shared/widgets/page_heading.dart';
import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../jobs/result_deletion_store.dart';
import '../../media/media_types.dart';
import '../../shared/media_labels.dart';
import '../library/active_job_banner.dart';
import '../library/library_controls.dart';
import '../library/library_model.dart';
import '../library/library_row.dart';
import '../library/library_thumbnail_controller.dart';
import '../processing/job_labels.dart';
import '../results/batch_results_page.dart';

/// The saved-job list inside the Library: search, filter, sort, the running
/// job and per-job management. [LibraryPage] adds the app bar and Add media.
class RecentPage extends StatefulWidget {
  const RecentPage({
    super.key,
    this.session,
    this.failed = false,
    required this.onReload,
    required this.onOpen,
    this.onOpenQueue,
    this.bottomPadding = 32,
    this.sliverHeaderBuilder,
    this.thumbnailsActive = true,
  });
  final ConverterSession? session;
  final bool failed;
  final VoidCallback onReload;
  final ValueChanged<String?> onOpen;
  final VoidCallback? onOpenQueue;

  /// Room below the last row, for a floating action button.
  final double bottomPadding;
  final bool thumbnailsActive;

  /// Adaptive Library navigation shares this scroll view. Selection still uses
  /// the existing receipt-reviewed selected-results page and operation guards.
  final Widget Function(BuildContext, VoidCallback?)? sliverHeaderBuilder;
  @override
  State<RecentPage> createState() => _RecentPageState();
}

class _RecentPageState extends State<RecentPage> with WidgetsBindingObserver {
  LibraryThumbnailController? _thumbnails;
  bool _foreground =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bindThumbnails();
  }

  void _bindThumbnails() {
    _thumbnails?.dispose();
    _thumbnails = widget.session == null
        ? null
        : (LibraryThumbnailController(widget.session!)
            ..addListener(_thumbnailChanged));
  }

  void _thumbnailChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(RecentPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session != oldWidget.session) _bindThumbnails();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _thumbnails?.stop().ignore();
    if (mounted) setState(() {});
  }

  final _viewportKey = GlobalKey();
  final _thumbnailRows = <String, GlobalKey>{};
  List<JobRecord> _thumbnailJobs = const [];
  bool _thumbnailFramePending = false, _previewsVisible = false;

  void _scheduleThumbnailWindow() {
    if (_thumbnailFramePending) return;
    _thumbnailFramePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _thumbnailFramePending = false;
      if (!mounted) return;
      final viewport = _viewportKey.currentContext?.findRenderObject();
      final enabled =
          _previewsVisible &&
          _layout == LibraryLayout.grid &&
          !_removed &&
          !_busy;
      final visible = <JobRecord>[];
      if (enabled &&
          viewport is RenderBox &&
          viewport.attached &&
          viewport.hasSize) {
        final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
        final window = bounds.inflate(bounds.height * .25);
        for (final job in _thumbnailJobs) {
          final row = _thumbnailRows[job.id]?.currentContext
              ?.findRenderObject();
          if (row is RenderBox &&
              row.attached &&
              row.hasSize &&
              window.overlaps(row.localToGlobal(Offset.zero) & row.size)) {
            visible.add(job);
          }
        }
      }
      _thumbnails?.update(visible, enabled: enabled);
    });
  }

  bool _removed = false, _busy = false;
  String? _message;
  final _search = TextEditingController();
  String _query = '';
  LibraryFilter _filter = LibraryFilter.all;
  LibrarySort _sort = LibrarySort.newest;
  LibraryLayout _layout = LibraryLayout.list;
  final _aliases = <String, String>{};
  final _seenNames = <String>{};
  String _nameKey(ConverterSession session, JobRecord job) =>
      '${session.resultNames.generation}:${job.id}:${job.resultSha256}';
  void _primeNames(ConverterSession session) {
    for (final job in session.jobs.retainedRecords) {
      final digest = job.resultSha256;
      final key = _nameKey(session, job);
      if (digest == null || !_seenNames.add(key)) continue;
      session.resultNames.read(job.id, digest).then((alias) {
        if (mounted && alias != null) {
          setState(() => _aliases[key] = alias.name);
        }
      }, onError: (Object _) {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _thumbnails?.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<bool?> _confirm(
    String title,
    String text, {
    required String keep,
    required String confirm,
  }) => showConfirmDialog(
    context,
    title: title,
    message: text,
    keepLabel: keep,
    confirmLabel: confirm,
  );

  bool get _actionsVisible =>
      mounted &&
      widget.thumbnailsActive &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<void> _manage(Future<void> Function() action) async {
    if (!_actionsVisible || _busy) return;
    await _thumbnails?.stop();
    if (!_actionsVisible || _busy || widget.session!.isBusy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(
          () => _message = switch (error) {
            ResultManagementFailure() => error.message,
            MediaFailure() => error.message,
            _ => 'This action could not finish safely. Reload Library to check its current state. Remaining files were retained.',
          },
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(JobRecord job) => _manage(() async {
    final confirmed = await _confirm(
      'Remove entry from Library?',
      'This keeps its app-owned files and private ownership bookkeeping. You can restore the entry or delete its result under Removed entries. Originals and external copies stay unchanged.',
      keep: 'Keep entry',
      confirm: 'Remove entry',
    );
    if (confirmed != true || !_actionsVisible) return;
    await widget.session!.setHistoryRemoved(job.id, true);
    if (mounted) {
      setState(
        () => _message = 'Entry removed from Library. Its files were kept.',
      );
    }
  });

  Future<void> _delete(JobRecord job) => _manage(() async {
    final session = widget.session!;
    final review = await session.reviewResultDeletion(job.id);
    if (!_actionsVisible) return;
    final confirmed = await _confirm(
      'Delete app-owned result?',
      'Remove ${mediaSize(review.bytes)} of reviewed outputs and receipts for this job? Its history entry stays, but this job will no longer open or restart. Its staged input, your originals, other results and all external copies stay unchanged.'
          '${review.uncertainExports ? '\n\nAn earlier external save is uncertain. Check its destination before continuing. Deletion requires another acknowledgement.' : ''}',
      keep: 'Keep result',
      confirm: review.uncertainExports ? 'Continue' : 'Delete app result',
    );
    if (confirmed != true || !_actionsVisible) return;
    var acknowledge = false;
    if (review.uncertainExports) {
      acknowledge =
          await _confirm(
            'Delete despite uncertain save?',
            'An external copy may already exist. Deleting the app result does not resolve or change that save and can prevent a later app-based check. The staged input and save journals stay retained.',
            keep: 'Keep result',
            confirm: 'Delete app result anyway',
          ) ==
          true;
      if (!acknowledge || !_actionsVisible) return;
    }
    await session.deleteResult(
      review,
      acknowledgeUncertainExports: acknowledge,
    );
    final current = session.jobs.retainedRecords
        .where((r) => r.id == job.id)
        .firstOrNull;
    if (mounted) {
      setState(
        () => _message = current?.resultDeletionPending == true
            ? 'Deletion is committed. Some private cleanup is pending; remaining files were retained.'
            : 'App-owned result deleted. Originals and external copies are unchanged.',
      );
    }
  });

  Future<void> _action(String choice, JobRecord job) => switch (choice) {
    'remove' => _remove(job),
    'delete' => _delete(job),
    'restore' => _manage(() async {
      await widget.session!.setHistoryRemoved(job.id, false);
      if (mounted) setState(() => _message = 'Entry restored to Library.');
    }),
    'finish' => _manage(() async {
      await widget.session!.finishResultDeletion(job.id);
      if (mounted) {
        setState(() => _message = 'Previously authorized deletion checked.');
      }
    }),
    _ => Future.value(),
  };

  void _clearFilters() {
    _search.clear();
    setState(() {
      _query = '';
      _filter = LibraryFilter.all;
    });
  }

  /// Android lists separate tonal tiles; iOS groups rows in one inset section.
  List<Widget> _rows(BuildContext context, List<Widget> rows) {
    final colors = Theme.of(context).colorScheme;
    if (_layout == LibraryLayout.grid) {
      return [
        LayoutBuilder(
          builder: (context, constraints) {
            final columns =
                constraints.maxWidth >= 320 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 18.2
                ? 2
                : 1;
            final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final row in rows)
                  SizedBox(
                    width: width,
                    child: Material(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                      clipBehavior: Clip.antiAlias,
                      child: row,
                    ),
                  ),
              ],
            );
          },
        ),
      ];
    }
    if (usesCupertino(context)) {
      return [
        Material(
          color: colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 76),
                rows[i],
              ],
            ],
          ),
        ),
      ];
    }
    return [
      for (final row in rows)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: row,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    Widget page(List<Widget> children, {VoidCallback? selectResults}) {
      final header = widget.sliverHeaderBuilder?.call(context, selectResults);
      final padding = EdgeInsets.fromLTRB(16, 8, 16, widget.bottomPadding);
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          key: _viewportKey,
          constraints: const BoxConstraints(maxWidth: 600),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.depth == 0 &&
                  notification.metrics.axis == Axis.vertical) {
                _scheduleThumbnailWindow();
              }
              return false;
            },
            child: header == null
                ? ListView(padding: padding, children: children)
                : CustomScrollView(
                    slivers: [
                      header,
                      SliverPadding(
                        padding: padding,
                        sliver: SliverList.list(children: children),
                      ),
                    ],
                  ),
          ),
        ),
      );
    }

    if (session == null) {
      return page([
        PageHeading('Library', style: textTheme.headlineMedium),
        const SizedBox(height: 24),
        if (widget.failed) ...[
          const Text(
            'Saved jobs could not be loaded. Your files were retained.',
          ),
          TextButton(
            onPressed: widget.onReload,
            child: const Text('Reload saved jobs'),
          ),
        ] else
          const LinearProgressIndicator(semanticsLabel: 'Loading saved jobs'),
      ]);
    }
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        _primeNames(session);
        String nameOf(JobRecord job) {
          final inputName = session.jobDisplayName(job);
          return _aliases[_nameKey(session, job)] ??
              (inputName == null
                  ? jobLabel(job)
                  : libraryDefaultName(job, inputName));
        }

        final inView = session.jobs.retainedRecords
            .where((r) => r.historyRemoved == _removed)
            .toList();
        final needle = _query.trim().toLowerCase();
        final jobs =
            inView
                .where(
                  (job) =>
                      matchesFilter(job, _filter) &&
                      (needle.isEmpty ||
                          nameOf(job).toLowerCase().contains(needle) ||
                          jobLabel(job).toLowerCase().contains(needle)),
                )
                .toList()
              ..sort(comparatorFor(_sort, nameOf));
        final hidden = session.jobs.retainedRecords
            .where((r) => r.historyRemoved)
            .length;
        final disabled =
            _busy || (session.isBusy && !session.isGeneratingThumbnail);
        final bytes = jobs.fold<int>(
          0,
          (sum, job) => sum + (librarySize(job) ?? 0),
        );
        final summary = jobs.length == inView.length
            ? '${itemCount(jobs.length)}${bytes > 0 ? ' · ${libraryTotal(bytes)} in ClipSail' : ''}'
            : '${jobs.length} of ${itemCount(inView.length)}${bytes > 0 ? ' · ${libraryTotal(bytes)}' : ''}';
        final previewsVisible =
            widget.thumbnailsActive &&
            _foreground &&
            (ModalRoute.of(context)?.isCurrent ?? true);
        _previewsVisible = previewsVisible;
        _thumbnailJobs = jobs;
        final rowIds = jobs.map((job) => job.id).toSet();
        _thumbnailRows.removeWhere((id, _) => !rowIds.contains(id));
        _scheduleThumbnailWindow();
        final rows = [
          for (final job in jobs)
            LibraryRow(
              key: _thumbnailRows.putIfAbsent(job.id, GlobalKey.new),
              job: job,
              grid: _layout == LibraryLayout.grid,
              thumbnail: previewsVisible ? _thumbnails?.image(job) : null,
              name: nameOf(job),
              retention: session.retainedInputStatus(job),
              disabled: disabled,
              onOpen: () async {
                if (!_actionsVisible) return;
                await _thumbnails?.stop();
                if (_actionsVisible) widget.onOpen(job.id);
              },
              onAction: (choice) => _action(choice, job),
            ),
        ];
        final selectable =
            !_removed && inView.any((job) => job.state == JobState.completed);
        Future<void> selectResults() async {
          if (!_actionsVisible || _busy) return;
          await _thumbnails?.stop();
          if (!context.mounted || !_actionsVisible || _busy || session.isBusy) {
            return;
          }
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => BatchResultsPage(session: session),
            ),
          );
        }

        return page([
          if (widget.sliverHeaderBuilder == null && selectable)
            OutlinedButton.icon(
              onPressed: disabled ? null : selectResults,
              icon: const Icon(Icons.checklist),
              label: const Text('Select results'),
            ),
          if (_removed) ...[
            PageHeading('Removed entries', style: textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text(
              'These entries are hidden from Library. Their retained files can still be managed here.',
            ),
            TextButton(
              onPressed: disabled
                  ? null
                  : () => setState(() {
                      _removed = false;
                      _message = null;
                    }),
              child: const Text('Back to Library'),
            ),
          ],
          if (inView.isNotEmpty) ...[
            LibrarySearch(
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: 8),
            LibraryFilters(
              filter: _filter,
              attention: inView.where(needsAttention).length,
              onChanged: (value) => setState(() => _filter = value),
            ),
          ],
          if (_busy && session.isBusy)
            const LinearProgressIndicator(
              semanticsLabel: 'Updating recent files',
            ),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(liveRegion: true, child: Text(_message!)),
            ),
          for (final warning in session.jobs.store.warnings.toSet())
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(warning),
            ),
          if (inView.isNotEmpty)
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    container: true,
                    child: Text(
                      summary,
                      style: textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                Semantics(
                  container: true,
                  child: LibrarySortMenu(
                    sort: _sort,
                    onChanged: (value) => setState(() => _sort = value),
                  ),
                ),
              ],
            ),
          if (inView.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: LibraryLayoutToggle(
                layout: _layout,
                onChanged: (layout) => setState(() => _layout = layout),
              ),
            ),
          if (session.pendingWorkCount > 0) ...[
            ActiveJobBanner(
              session: session,
              onOpen: session.isConverting
                  ? () => widget.onOpen(null)
                  : widget.onOpenQueue,
            ),
            const SizedBox(height: 12),
          ],
          if (inView.isEmpty) ...[
            const SizedBox(height: 24),
            const ExcludeSemantics(child: Icon(Icons.history, size: 40)),
            const SizedBox(height: 16),
            Text(
              _removed ? 'No removed entries' : 'No conversions yet',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'Completed results and jobs that need your attention appear here.',
              textAlign: TextAlign.center,
            ),
          ] else if (jobs.isEmpty) ...[
            const SizedBox(height: 24),
            const ExcludeSemantics(child: Icon(Icons.search_off, size: 40)),
            const SizedBox(height: 16),
            const Text('No matching items', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Center(
              child: FilledButton.tonal(
                onPressed: _clearFilters,
                child: const Text('Clear filters'),
              ),
            ),
          ] else
            ..._rows(context, rows),
          if (!_removed) ...[
            const SizedBox(height: 16),
            Text(
              'Results stay in this app until you delete them. Saving creates a separate external copy.',
              style: textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            if (hidden > 0)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: disabled
                      ? null
                      : () => setState(() {
                          _removed = true;
                          _message = null;
                        }),
                  child: Text('Removed entries ($hidden)'),
                ),
              ),
          ],
        ], selectResults: selectable && !disabled ? selectResults : null);
      },
    );
  }
}
