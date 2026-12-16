import 'package:flutter/material.dart';

import '../../shared/adaptive.dart';
import '../../shared/widgets/confirm_dialog.dart';
import '../../shared/widgets/page_heading.dart';
import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../../jobs/result_deletion_store.dart';
import '../../media/media_types.dart';
import '../../platform/file_types.dart';
import '../../results/batch_result_actions.dart';
import '../../results/batch_result_deletion.dart';
import '../../shared/media_labels.dart';
import '../library/active_job_banner.dart';
import '../library/library_controls.dart';
import '../library/library_model.dart';
import '../library/library_chrome.dart';
import '../library/library_row.dart';
import '../library/library_states.dart';
import '../library/library_view_prefs.dart';
import '../library/library_thumbnail_controller.dart';
import '../processing/job_labels.dart';
import '../results/batch_result_dialogs.dart';
import '../results/result_controller.dart';
import '../../l10n/app_strings.dart';
import '../../shared/route_visibility.dart';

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
    this.appBarBuilder,
    this.viewPrefs,
    this.onAddMedia,
    this.onSelectingChanged,
  });
  final ConverterSession? session;
  final bool failed;
  final VoidCallback onReload;
  final ValueChanged<String?> onOpen;
  final VoidCallback? onOpenQueue;

  /// Room below the last row, for a floating action button.
  final double bottomPadding;
  final bool thumbnailsActive;

  /// Adaptive Library navigation shares this scroll view. Its Select action
  /// switches the list itself into selection mode.
  final Widget Function(BuildContext, LibraryChrome)? sliverHeaderBuilder;

  /// Material navigation bar whose actions depend on the list state.
  final PreferredSizeWidget Function(BuildContext, LibraryChrome)?
  appBarBuilder;

  /// Where the sort, layout and filter are remembered. Null opens the app's
  /// default file lazily; failures fall back to defaults silently.
  final LibraryViewPreferenceStore? viewPrefs;

  /// Opens the import flow from the load-failure state.
  final VoidCallback? onAddMedia;

  /// Told when selection mode starts or ends, e.g. to hide Add media.
  final ValueChanged<bool>? onSelectingChanged;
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
    _loadViewPrefs();
  }

  LibraryViewPreferenceStore? _prefsStore;
  bool _prefsTouched = false;

  Future<void> _loadViewPrefs() async {
    final store = _prefsStore =
        widget.viewPrefs ?? await LibraryViewPreferenceStore.open();
    if (store == null) return;
    // A choice made while this was loading wins over the stored one.
    if (_prefsTouched) {
      _saveViewPrefs();
      return;
    }
    final saved = await store.read();
    if (!mounted || _prefsTouched) return;
    setState(() {
      _sort = saved.sort;
      _layout = saved.layout;
      _filter = saved.filter;
    });
  }

  void _changeView({
    LibrarySort? sort,
    LibraryLayout? layout,
    LibraryFilter? filter,
  }) {
    setState(() {
      _prefsTouched = true;
      _sort = sort ?? _sort;
      _layout = layout ?? _layout;
      _filter = filter ?? _filter;
    });
    _saveViewPrefs();
  }

  Future<void> _prefsWrite = Future.value();

  /// Writes are chained so two quick changes never race on the same file.
  void _saveViewPrefs() {
    final store = _prefsStore;
    if (store == null) return;
    final prefs = LibraryViewPrefs(
      sort: _sort,
      layout: _layout,
      filter: _filter,
    );
    _prefsWrite = _prefsWrite.then((_) => store.write(prefs));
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

  @override
  void didHaveMemoryPressure() {
    _thumbnails?.stop().ignore();
    if (mounted) setState(() {});
  }

  final _viewportKey = GlobalKey();
  final _thumbnailRows = <String, GlobalKey>{};
  List<JobRecord> _thumbnailJobs = const [];
  bool _thumbnailFramePending = false, _previewWork = false;

  void _scheduleThumbnailWindow() {
    if (_thumbnailFramePending) return;
    _thumbnailFramePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _thumbnailFramePending = false;
      if (!mounted) return;
      final viewport = _viewportKey.currentContext?.findRenderObject();
      final enabled = _previewWork && !_removed && !_busy;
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
  String? _error;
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
    await _thumbnails?.pause();
    if (!_actionsVisible || _busy || widget.session!.isBusy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = switch (error) {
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

  void _notify(
    String message, {
    List<Object?> values = const [],
    VoidCallback? undo,
  }) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(context.tr(message, values)),
          action: undo == null
              ? null
              : SnackBarAction(label: context.tr('Undo'), onPressed: undo),
        ),
      );
  }

  /// Removal only hides the entry, so it needs no confirmation: Undo is
  /// offered instead. Files stay until the result is deleted.
  Future<void> _setRemoved(
    JobRecord job,
    bool removed, {
    bool undoing = false,
  }) => _manage(() async {
    await widget.session!.setHistoryRemoved(job.id, removed);
    if (undoing) return;
    _notify(
      removed ? 'Removed from Library' : 'Restored to Library',
      undo: () {
        if (mounted) _setRemoved(job, !removed, undoing: true);
      },
    );
  });

  Future<void> _remove(JobRecord job) => _setRemoved(job, true);

  Future<void> _delete(JobRecord job) => _manage(() async {
    final session = widget.session!;
    final strings = AppStrings.of(context);
    final review = await session.reviewResultDeletion(job.id);
    if (!_actionsVisible) return;
    final warning = review.uncertainExports
        ? strings.message(
            'An earlier external save is uncertain. Check its destination before continuing. Deletion requires another acknowledgement.',
          )
        : null;
    final confirmed = await _confirm(
      strings.message('Delete app-owned result?'),
      strings.message(
        'Remove {0} of reviewed outputs and receipts for this job? Its history entry stays, but this job will no longer open or restart. Its staged input, your originals, other results and all external copies stay unchanged.{1}',
        [
          mediaSize(review.bytes, strings.numbers),
          warning == null ? '' : '\n\n$warning',
        ],
      ),
      keep: strings.message('Keep result'),
      confirm: review.uncertainExports
          ? strings.message('Continue')
          : strings.message('Delete app result'),
    );
    if (confirmed != true || !_actionsVisible) return;
    var acknowledge = false;
    if (review.uncertainExports) {
      acknowledge =
          await _confirm(
            strings.message('Delete despite uncertain save?'),
            strings.message(
              'An external copy may already exist. Deleting the app result does not resolve or change that save and can prevent a later app-based check. The staged input and save journals stay retained.',
            ),
            keep: strings.message('Keep result'),
            confirm: strings.message('Delete app result anyway'),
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
    _notify(
      current?.resultDeletionPending == true
          ? 'Deletion is committed. Some private cleanup is pending; remaining files were retained.'
          : 'App-owned result deleted. Originals and external copies are unchanged.',
    );
  });

  /// Quick Share reuses the Results page controller, so the same verification,
  /// operation ownership and export bookkeeping apply as on the result page.
  Future<void> _share(JobRecord job) => _manage(() async {
    final session = widget.session!;
    final controller = ResultController(session, job.id);
    try {
      await controller.load();
      if (!_actionsVisible) return;
      final current = controller.job;
      if (controller.artifact == null || current == null) {
        _notify(
          controller.error ??
              'This result could not be verified. Its files were retained.',
        );
        return;
      }
      if (!canShareResult(current)) {
        _notify(shareBlockedMessage(current));
        return;
      }
      await controller.share();
      _notify(
        controller.actionMessage ??
            'The file action did not finish. Your result is still in the app.',
      );
    } finally {
      controller.dispose();
    }
  });

  Future<void> _action(String choice, JobRecord job) => switch (choice) {
    'remove' => _remove(job),
    'delete' => _delete(job),
    'restore' => _setRemoved(job, false),
    'finish' => _manage(() async {
      await widget.session!.finishResultDeletion(job.id);
      _notify('Previously authorized deletion checked.');
    }),
    _ => Future.value(),
  };

  bool _selecting = false;
  final _selected = <String>{};

  /// Running export, kept so the selection bar can offer Stop.
  BatchResultActions? _exporting;

  static bool _selectable(JobRecord job) =>
      job.state == JobState.completed &&
      !job.resultDeletionPending &&
      !job.historyRemoved;

  void _setSelecting(bool value) {
    if (_selecting == value || _exporting != null) return;
    if (value && !_actionsVisible) return;
    setState(() {
      _selecting = value;
      _selected.clear();
    });
    widget.onSelectingChanged?.call(value);
  }

  /// Re-verifies the selected results right before acting on them.
  Future<List<ReviewedResultSelection>?> _reviewSelected() async {
    final reviewed = await reviewCompletedResults(
      widget.session!,
      jobIds: Set.of(_selected),
    );
    if (reviewed == null) {
      _notify(
        'Finish the current operation before selecting completed results.',
      );
      return null;
    }
    if (reviewed.any((row) => row.selection == null) && mounted) {
      setState(
        () =>
            _error = 'This result could not be verified. Review it separately.',
      );
    }
    return [
      for (final row in reviewed)
        if (row.selection != null) row.selection!,
    ];
  }

  Future<void> _exportSelected({bool share = false}) => _manage(() async {
    final selections = await _reviewSelected();
    if (selections == null || selections.isEmpty || !_actionsVisible) return;
    final actions = BatchResultActions(widget.session!)
      ..addListener(_thumbnailChanged);
    setState(() => _exporting = actions);
    try {
      final outcomes = await actions.run(
        selections,
        share: share,
        confirmUncertain: (_) async =>
            mounted && await confirmUncertainResultExport(context),
      );
      if (!mounted) return;
      setState(() {
        for (final outcome in outcomes) {
          if (outcome.state == BatchResultState.saved ||
              outcome.state == BatchResultState.handedOff) {
            _selected.remove(outcome.jobId);
          }
        }
        _error = outcomes
            .where((row) => row.state == BatchResultState.failed)
            .map((row) => row.message)
            .nonNulls
            .firstOrNull;
      });
      _notify(
        '{0} saved · {1} shared · {2} failed · {3} canceled · {4} need review · {5} skipped',
        values: [
          for (final state in [
            BatchResultState.saved,
            BatchResultState.handedOff,
            BatchResultState.failed,
            BatchResultState.canceled,
            BatchResultState.needsReview,
            BatchResultState.skipped,
          ])
            actions.count(state),
        ],
      );
    } on FileActionFailure {
      if (mounted) {
        setState(
          () => _error = 'Export could not start. Your results were retained.',
        );
      }
    } finally {
      actions.dispose();
      if (mounted) setState(() => _exporting = null);
    }
  });

  Future<void> _deleteSelected() => _manage(() async {
    final selections = await _reviewSelected();
    if (selections == null || selections.isEmpty || !_actionsVisible) return;
    final deletion = BatchResultDeletion(widget.session!);
    try {
      final outcomes = await deletion.run(
        selections,
        confirm: (rows) async =>
            mounted && await confirmBatchResultDeletion(context, rows),
        confirmUncertain: (rows) async =>
            mounted &&
            await confirmBatchResultDeletion(context, rows, uncertain: true),
      );
      if (!mounted) return;
      int count(BatchDeletionState state) =>
          outcomes.where((row) => row.state == state).length;
      setState(() {
        _selected.removeAll(
          outcomes
              .where(
                (row) =>
                    row.state == BatchDeletionState.deleted ||
                    row.state == BatchDeletionState.cleanupPending,
              )
              .map((row) => row.jobId),
        );
        _error = outcomes
            .where((row) => row.state == BatchDeletionState.failed)
            .map((row) => row.message)
            .firstOrNull;
      });
      if (count(BatchDeletionState.skipped) < outcomes.length) {
        _notify(
          '{0} deleted · {1} cleanup pending · {2} failed · {3} kept',
          values: [
            count(BatchDeletionState.deleted),
            count(BatchDeletionState.cleanupPending),
            count(BatchDeletionState.failed),
            count(BatchDeletionState.skipped),
          ],
        );
      }
    } on FileActionFailure {
      if (mounted) {
        setState(
          () => _error =
              'Deletion could not start. Remaining app results were retained.',
        );
      }
    } finally {
      deletion.dispose();
    }
  });

  /// Bottom bar while selecting: the selected size and Save, Share, Delete.
  Widget _selectionBar(
    BuildContext context, {
    required int bytes,
    required int hidden,
    required bool disabled,
  }) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final exporting = _exporting;
    final enabled = !disabled && _selected.isNotEmpty;
    Widget action(String key, IconData icon, String label, VoidCallback run) =>
        TextButton.icon(
          key: ValueKey('library-selection-$key'),
          onPressed: enabled ? run : null,
          style: key == 'delete'
              ? TextButton.styleFrom(foregroundColor: colors.error)
              : null,
          icon: Icon(icon),
          label: Text(label),
        );
    return Material(
      key: const ValueKey('library-selection-bar'),
      color: colors.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  [
                    context.tr('{0} selected · {1}', [
                      _selected.length,
                      mediaSize(bytes, context.numbers),
                    ]),
                    if (hidden > 0)
                      context.tr('{0} hidden by search or filters', [hidden]),
                  ].join(' · '),
                  textAlign: TextAlign.center,
                  style: text.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              if (exporting != null && exporting.running) ...[
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  semanticsLabel: context.tr('Exporting selected results'),
                ),
                TextButton(
                  onPressed: () => exporting.stopRemaining(),
                  child: Text(context.tr('Stop after this file')),
                ),
              ],
              Wrap(
                alignment: WrapAlignment.spaceEvenly,
                spacing: 8,
                children: [
                  action(
                    'save',
                    Icons.save_alt,
                    context.tr('Save'),
                    _exportSelected,
                  ),
                  action(
                    'share',
                    Icons.ios_share,
                    context.tr('Share'),
                    () => _exportSelected(share: true),
                  ),
                  action(
                    'delete',
                    Icons.delete_outline,
                    context.tr('Delete'),
                    _deleteSelected,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _clearFilters() {
    _search.clear();
    setState(() => _query = '');
    _changeView(filter: LibraryFilter.all);
  }

  /// One rounded container per group on both platforms; grid layout wraps
  /// individual cards. A null [group] is an ungrouped (non-date) sort.
  List<Widget> _section(
    BuildContext context,
    LibraryDayGroup? group,
    List<Widget> rows,
  ) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final header = group == null
        ? null
        : Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 12, 4, 8),
            child: Semantics(
              header: true,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.tr(group.label),
                      style: textTheme.titleSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Text(
                    '${rows.length}',
                    style: textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
    final Widget body;
    if (_layout == LibraryLayout.grid) {
      body = LayoutBuilder(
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
      );
    } else {
      body = Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(usesCupertino(context) ? 12 : 16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              // Inset to align after the 64 px thumbnail plus its gaps.
              if (i > 0) const Divider(height: 1, indent: 92),
              rows[i],
            ],
          ],
        ),
      );
    }
    return [?header, body];
  }

  List<Widget> _groupedRows(
    BuildContext context,
    List<JobRecord> jobs,
    Widget Function(JobRecord) rowFor,
    DateTime now,
  ) {
    final dated = _sort == LibrarySort.newest || _sort == LibrarySort.oldest;
    if (!dated) {
      return _section(context, null, [for (final job in jobs) rowFor(job)]);
    }
    final groups = <LibraryDayGroup, List<Widget>>{};
    for (final job in jobs) {
      groups
          .putIfAbsent(libraryDayGroup(job.createdAt, now), () => [])
          .add(rowFor(job));
    }
    final order = _sort == LibrarySort.newest
        ? LibraryDayGroup.values
        : LibraryDayGroup.values.reversed;
    return [
      for (final group in order)
        if (groups[group] != null) ..._section(context, group, groups[group]!),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    Widget page(List<Widget> children, LibraryChrome chrome, {Widget? bottom}) {
      final header = widget.sliverHeaderBuilder?.call(context, chrome);
      final padding = EdgeInsets.fromLTRB(16, 8, 16, widget.bottomPadding);
      final list = Align(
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
      final appBar = widget.appBarBuilder?.call(context, chrome);
      final body = PopScope(
        // Back leaves selection mode before it leaves the Library.
        canPop: !_selecting,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _setSelecting(false);
        },
        child: bottom == null
            ? list
            : Column(
                // Stretch so the selection bar spans the page instead of
                // shrinking to its buttons.
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: list),
                  bottom,
                ],
              ),
      );
      return appBar == null ? body : Scaffold(appBar: appBar, body: body);
    }

    if (session == null) {
      return widget.failed
          ? LibraryLoadFailedView(
              onReload: widget.onReload,
              onConvertSomethingNew: widget.onAddMedia,
            )
          : const LibraryLoadingView();
    }
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        _primeNames(session);
        String nameOf(JobRecord job) {
          final inputName = session.jobDisplayName(job);
          return _aliases[_nameKey(session, job)] ??
              (inputName == null
                  ? jobLabel(job, AppStrings.of(context))
                  : libraryDefaultName(job, inputName));
        }

        final inView = session.jobs.retainedRecords
            .where((r) => r.historyRemoved == _removed)
            .toList();
        final needle = _query.trim().toLowerCase();
        bool queryMatches(JobRecord job) => matchesQuery(
          job,
          needle,
          displayName: nameOf(job),
          taskLabel: jobLabel(job, AppStrings.of(context)),
          inputName: session.jobDisplayName(job),
        );
        final jobs =
            inView
                .where(
                  (job) => matchesFilter(job, _filter) && queryMatches(job),
                )
                .toList()
              ..sort(comparatorFor(_sort, nameOf));
        // A type filter hid matches that exist under All.
        final otherTypesMatch =
            jobs.isEmpty &&
            needle.isNotEmpty &&
            _filter != LibraryFilter.all &&
            inView.any(queryMatches);
        final hidden = session.jobs.retainedRecords
            .where((r) => r.historyRemoved)
            .length;
        final attention = inView.where(needsAttention).length;
        final disabled =
            _busy || (session.isBusy && !session.isGeneratingThumbnail);
        final bytes = jobs.fold<int>(
          0,
          (sum, job) => sum + (librarySize(job) ?? 0),
        );
        final summary = jobs.length == inView.length
            ? '${itemCount(jobs.length)}${bytes > 0 ? ' · ${libraryTotal(bytes, context.numbers)} in ClipSail' : ''}'
            : '${jobs.length} of ${itemCount(inView.length)}${bytes > 0 ? ' · ${libraryTotal(bytes, context.numbers)}' : ''}';
        final previewsVisible =
            widget.thumbnailsActive && _foreground && routeOnScreen(context);
        // A popup keeps previews shown but must not start native work.
        _previewWork = previewsVisible && routeInFront(context);
        _thumbnailJobs = jobs;
        final rowIds = jobs.map((job) => job.id).toSet();
        _thumbnailRows.removeWhere((id, _) => !rowIds.contains(id));
        _scheduleThumbnailWindow();
        final now = DateTime.now();
        Widget rowFor(JobRecord job) => LibraryRow(
          key: _thumbnailRows.putIfAbsent(job.id, GlobalKey.new),
          job: job,
          grid: _layout == LibraryLayout.grid,
          thumbnail: previewsVisible ? _thumbnails?.image(job) : null,
          name: nameOf(job),
          retention: session.retainedInputStatus(job),
          disabled: disabled,
          onOpen: () async {
            if (!_actionsVisible) return;
            await _thumbnails?.pause();
            if (_actionsVisible) widget.onOpen(job.id);
          },
          onAction: (choice) => _action(choice, job),
          onShare: _removed ? null : () => _share(job),
          selected: _selecting ? _selected.contains(job.id) : null,
          onToggleSelected: _selecting && !disabled && _selectable(job)
              ? () => setState(() {
                  if (!_selected.remove(job.id)) _selected.add(job.id);
                })
              : null,
        );
        final selectable = !_removed && inView.any(_selectable);
        // A result deleted or removed meanwhile drops out of the selection.
        _selected.removeWhere(
          (id) => !inView.any((job) => job.id == id && _selectable(job)),
        );
        final visibleSelectable = {
          for (final job in jobs)
            if (_selectable(job)) job.id,
        };
        final allSelected =
            visibleSelectable.isNotEmpty &&
            _selected.containsAll(visibleSelectable);
        final chrome = LibraryChrome(
          selectResults: selectable && !disabled
              ? () => _setSelecting(true)
              : null,
          removedCount: _removed ? 0 : hidden,
          showRemoved: disabled || _selecting
              ? null
              : () => setState(() {
                  _removed = true;
                  _error = null;
                }),
          selecting: _selecting,
          selectedCount: _selected.length,
          allSelected: allSelected,
          cancelSelection: _exporting == null
              ? () => _setSelecting(false)
              : null,
          toggleAll: disabled || visibleSelectable.isEmpty
              ? null
              : () => setState(() {
                  if (allSelected) {
                    _selected.removeAll(visibleSelectable);
                  } else {
                    _selected.addAll(visibleSelectable);
                  }
                }),
        );
        final bottom = _selecting
            ? _selectionBar(
                context,
                bytes: inView
                    .where((job) => _selected.contains(job.id))
                    .fold<int>(0, (sum, job) => sum + (librarySize(job) ?? 0)),
                hidden: _selected.difference(rowIds).length,
                disabled: disabled,
              )
            : null;
        final warnings = session.jobs.store.warnings.toSet();
        return page(
          [
            if (_removed) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: disabled
                      ? null
                      : () => setState(() {
                          _removed = false;
                          _error = null;
                        }),
                  icon: const Icon(Icons.arrow_back),
                  label: Text(context.tr('Back to Library')),
                ),
              ),
              PageHeading(
                context.tr('Removed entries'),
                style: textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'These entries are hidden from Library. Their retained files can still be managed here.',
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (inView.isNotEmpty) ...[
              LibrarySearch(
                controller: _search,
                onChanged: (value) => setState(() => _query = value),
              ),
              const SizedBox(height: 8),
            ],
            if (session.pendingWorkCount > 0) ...[
              ActiveJobBanner(
                session: session,
                onOpen: session.isConverting
                    ? () => widget.onOpen(null)
                    : widget.onOpenQueue,
              ),
              const SizedBox(height: 8),
            ],
            if (inView.isNotEmpty) ...[
              LibraryFilters(
                filter: _filter,
                onChanged: (value) => _changeView(filter: value),
                trailing: [
                  LibrarySortMenu(
                    sort: _sort,
                    onChanged: (value) => _changeView(sort: value),
                  ),
                  LibraryLayoutToggle(
                    layout: _layout,
                    onChanged: (layout) => _changeView(layout: layout),
                  ),
                ],
              ),
              if (attention > 0 || _filter == LibraryFilter.attention) ...[
                const SizedBox(height: 4),
                LibraryAttentionStrip(
                  count: attention,
                  filtering: _filter == LibraryFilter.attention,
                  onReview: () => _changeView(filter: LibraryFilter.attention),
                  onShowAll: () => _changeView(filter: LibraryFilter.all),
                ),
              ],
              const SizedBox(height: 8),
            ],
            if (_busy && session.isBusy)
              LinearProgressIndicator(
                semanticsLabel: context.tr('Updating recent files'),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: LibraryNoticeBanner(
                  message: context.trComposed(_error!),
                ),
              ),
            for (final warning in warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: LibraryNoticeBanner(
                  message: context.trComposed(warning),
                ),
              ),
            if (inView.isEmpty) ...[
              const SizedBox(height: 24),
              const ExcludeSemantics(child: Icon(Icons.history, size: 40)),
              const SizedBox(height: 16),
              Text(
                _removed
                    ? context.tr('No removed entries')
                    : context.tr('No conversions yet'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'Completed results and jobs that need your attention appear here.',
                ),
                textAlign: TextAlign.center,
              ),
            ] else if (jobs.isEmpty) ...[
              const SizedBox(height: 24),
              const ExcludeSemantics(child: Icon(Icons.search_off, size: 40)),
              const SizedBox(height: 16),
              if (otherTypesMatch) ...[
                Text(
                  context.tr('No matches in {0}', [context.tr(_filter.label)]),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  context.tr('Other types have results for “{0}”.', [
                    _query.trim(),
                  ]),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Center(
                  child: FilledButton(
                    onPressed: () => _changeView(filter: LibraryFilter.all),
                    child: Text(context.tr('Search all types')),
                  ),
                ),
              ] else ...[
                Text(
                  context.tr('No matching items'),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Center(
                  child: FilledButton.tonal(
                    onPressed: _clearFilters,
                    child: Text(context.tr('Clear filters')),
                  ),
                ),
              ],
            ] else
              ..._groupedRows(context, jobs, rowFor, now),
            if (inView.isNotEmpty) ...[
              const SizedBox(height: 8),
              Semantics(
                container: true,
                child: Text(
                  summary,
                  style: textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            if (!_removed) ...[
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'Results stay in this app until you delete them. Saving creates a separate external copy.',
                ),
                style: textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
          chrome,
          bottom: bottom,
        );
      },
    );
  }
}
