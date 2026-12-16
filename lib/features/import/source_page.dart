import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';

import '../../app/conversion_task.dart';
import '../../app/feature_policy.dart';
import '../batch/batch_review_page.dart';
import '../../app/converter_session.dart';
import '../../inputs/input_types.dart';
import '../../inputs/input_store.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/notice_banner.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/page_heading.dart';
import '../configure/audio_configure_page.dart';
import '../configure/configure_page.dart';
import '../../shared/widgets/pro_chip.dart';
import '../../shared/widgets/section_header_row.dart';
import '../configure/source_summary_card.dart';
import '../processing/processing_page.dart';
import 'action_chooser.dart';
import '../commerce/pro_entry.dart';
import '../../l10n/app_strings.dart';

enum _ReplaceChoice { photos, files, imported }

class SourcePage extends StatefulWidget {
  const SourcePage({
    super.key,
    this.task,
    required this.loadSession,
    this.startWith,
    this.openImportedCopies = false,
  });

  /// The chosen outcome, or null when the user picks media first (Add media).
  /// Without one, a verified file leads to the action chooser.
  final ConversionTask? task;
  final Future<ConverterSession> Function() loadSession;

  /// Opens this picker once the session is ready, saving one tap. Canceling it
  /// leaves both pickers on this page.
  final InputKind? startWith;

  /// Opens the Imported copies list once the session is ready (from the
  /// Library's Add media sheet). Closing it leaves this page's own choices.
  final bool openImportedCopies;

  @override
  State<SourcePage> createState() => _SourcePageState();
}

class _SourcePageState extends State<SourcePage> {
  ConverterSession? _session;
  bool _loading = true;
  bool _failed = false;
  bool _startedWith = false, _startScheduled = false;
  bool _importedCopiesOpen = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final session = await widget.loadSession();
      if (!mounted) return;
      _session = session;
    } catch (_) {
      if (!mounted) return;
      _failed = true;
    }
    if (mounted) setState(() => _loading = false);
    _openStartPicker();
    _openImportedCopiesOnce();
  }

  bool _importedCopiesRequested = false;

  void _openImportedCopiesOnce() {
    final session = _session;
    if (!widget.openImportedCopies ||
        _importedCopiesRequested ||
        session == null) {
      return;
    }
    _importedCopiesRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_session, session)) return;
      _reviewImportedCopies(session, session.source).ignore();
    });
  }

  /// Once per page, and only when nothing else owns the session: the picker the
  /// caller asked for is the user's first tap already. While the session is
  /// busy (for example with retention maintenance after resume) each session
  /// change tries again, until the picker opens or the user picks one.
  void _openStartPicker() {
    final kind = widget.startWith, session = _session;
    if (kind == null || _startedWith || _startScheduled || session == null) {
      return;
    }
    _startScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startScheduled = false;
      if (!mounted || _startedWith || session.isBusy) return;
      _startedWith = true;
      _pickThenOpen(session, () => session.acquire(kind)).ignore();
    });
  }

  void _acquire(ConverterSession session, InputKind kind) {
    _startedWith = true;
    _pickThenOpen(session, () => session.acquire(kind)).ignore();
  }

  /// Task first: one file verified by a pick made on this page opens the
  /// task's setup at once, so the user is not asked to confirm a file they
  /// just chose. Leaving setup returns to the file card with Replace and
  /// Continue; that card never reopens setup by itself. A canceled or failed
  /// pick, a multi-file selection, or a source that was already selected when
  /// the pick started stays on this page.
  Future<void> _pickThenOpen(
    ConverterSession session,
    Future<void> Function() pick,
  ) async {
    final previous = session.source;
    await pick();
    final task = widget.task, source = session.source;
    if (task == null ||
        !mounted ||
        !identical(_session, session) ||
        source == null ||
        identical(source, previous) ||
        session.sources.length != 1 ||
        session.isBusy ||
        session.acquisition != AcquisitionState.ready ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _open(session, task);
  }

  bool Function() _currentFor(
    ConverterSession session,
    SelectedSource? previous,
  ) =>
      () =>
          mounted &&
          identical(_session, session) &&
          identical(session.source, previous) &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// The one guarded path for choosing an imported copy, shared by the dialog
  /// and the Recently added strip.
  Future<void> _selectImportedCopy(
    ConverterSession session,
    SelectedSource? previous,
    StagedInput copy,
  ) async {
    final current = _currentFor(session, previous);
    if (_importedCopiesOpen || !current() || session.isBusy) return;
    _startedWith = true;
    await _pickThenOpen(
      session,
      () => session.reviewImportedCopy(copy, current: current),
    );
  }

  Future<void> _reviewImportedCopies(
    ConverterSession session,
    SelectedSource? previous,
  ) async {
    final current = _currentFor(session, previous);
    if (_importedCopiesOpen || !current() || session.isBusy) return;
    final copies = session.importedCopies;
    if (copies.isEmpty) return;
    _startedWith = true;
    _importedCopiesOpen = true;
    var chosen = false;
    StagedInput? selected;
    try {
      selected = await showDialog<StagedInput>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: Text(dialogContext.tr('Imported copies')),
          children: [
            Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                dialogContext.tr(
                  'Choose a private copy already stored in ClipSail. This does not reopen the original or start conversion. Copies follow the existing retention policy.',
                ),
              ),
            ),
            for (var i = 0; i < copies.length; i++)
              SimpleDialogOption(
                onPressed: () {
                  if (chosen ||
                      !mounted ||
                      !identical(_session, session) ||
                      !identical(session.source, previous) ||
                      session.isBusy ||
                      !dialogContext.mounted ||
                      WidgetsBinding.instance.lifecycleState !=
                          AppLifecycleState.resumed ||
                      ModalRoute.of(dialogContext)?.isCurrent != true) {
                    return;
                  }
                  chosen = true;
                  Navigator.pop(dialogContext, copies[i]);
                },
                child: Text(
                  copies[i].displayName ??
                      dialogContext.tr('Imported copy {0}', [i + 1]),
                ),
              ).nativeUiId(NativeUiIds.input(copies[i].attempt, 'review-copy')),
            TextButton(
              onPressed: () {
                if (!chosen &&
                    mounted &&
                    dialogContext.mounted &&
                    WidgetsBinding.instance.lifecycleState ==
                        AppLifecycleState.resumed &&
                    ModalRoute.of(dialogContext)?.isCurrent == true) {
                  chosen = true;
                  Navigator.pop(dialogContext);
                }
              },
              child: Text(dialogContext.tr('Close')),
            ).nativeUiId(NativeUiIds.importedCopiesClose),
          ],
        ).nativeUiId(NativeUiIds.importedCopiesRoute, mergeDescendants: false),
      );
    } finally {
      _importedCopiesOpen = false;
    }
    if (selected == null) return;
    await _selectImportedCopy(session, previous, selected);
  }

  Future<void> _selectMany(
    ConverterSession session,
    SelectedSource? reviewed,
  ) async {
    if (!mounted ||
        !identical(_session, session) ||
        session.isBusy ||
        !identical(session.source, reviewed) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (session.features.allows(AppFeature.batch)) {
      await session.acquireMany(InputKind.files);
    } else {
      await _reviewPro(session, reviewed);
    }
  }

  Future<void> _reviewPro(
    ConverterSession session,
    SelectedSource? reviewed,
  ) async {
    if (!mounted ||
        !identical(_session, session) ||
        session.isBusy ||
        !identical(session.source, reviewed) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    // Choosing plans replaces any still-deferred startWith picker intent.
    // Closing plans leaves this page waiting for a fresh explicit picker tap.
    _startedWith = true;
    await showProPlans(context, session: session, reviewedSource: reviewed);
  }

  void _open(ConverterSession session, ConversionTask task) {
    Widget page(BuildContext setupContext) => session.sources.length > 1
        ? BatchReviewPage(session: session, task: task)
        : task == ConversionTask.audio
        ? AudioConfigurePage(
            session: session,
            onStart: (plan) =>
                ProcessingPage.startAudio(setupContext, session, plan),
          )
        : ConfigurePage(
            session: session,
            compression: task == ConversionTask.compress,
            onStart: (plan) =>
                ProcessingPage.start(setupContext, session, plan),
          );
    Navigator.of(context).push<void>(
      session.sources.length > 1
          ? MaterialPageRoute<void>(builder: page)
          : reviewPageRoute<void>(context: context, builder: page),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return session == null
        ? Scaffold(
            appBar: AppBar(
              title: Text(widget.task?.label ?? context.tr('Add media'))
                  .nativeUiId(NativeUiIds.sourceRoute),
            ),
            body: SafeArea(
              child: PageContent(
                children: [
                  if (_loading)
                    LinearProgressIndicator(
                      semanticsLabel: context.tr('Preparing file access'),
                    ),
                  if (_failed) ...[
                    NoticeBanner(
                      tone: NoticeTone.error,
                      text: context.tr(
                        'File access could not be prepared. Your files were retained.',
                      ),
                      actionLabel: context.tr('Try again'),
                      onAction: _load,
                    ),
                  ],
                ],
              ),
            ),
          )
        : ListenableBuilder(
            listenable: session,
            builder: (context, _) => _content(context, session),
          );
  }

  Widget _content(BuildContext context, ConverterSession session) {
    _openStartPicker();
    final busy = session.isAcquiring;
    final source = session.source;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.task?.label ??
                (source != null && !busy
                    ? context.tr('Choose an action')
                    : context.tr('Add media')),
          ).nativeUiId(NativeUiIds.sourceRoute),
        ),
        body: SafeArea(
          child: _switcher(
            context,
            source != null && !busy
                ? 'chooser'
                : busy
                ? 'importing'
                : 'picker',
            PageContent(
              children: [
                if (widget.task == null && source != null && !busy)
                  ..._chooser(context, session, source)
                else
                  ..._picker(context, session),
                for (final warning in session.warnings) ...[
                  const SizedBox(height: 16),
                  NoticeBanner(text: context.trComposed(warning)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Cross-fades between picker, import progress and chooser. Only the
  /// incoming child is laid out, so no identifier is ever duplicated.
  Widget _switcher(BuildContext context, String state, Widget child) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 250),
      layoutBuilder: (current, previous) => current ?? const SizedBox.shrink(),
      transitionBuilder: (child, animation) => FadeTransition(
        alwaysIncludeSemantics: true,
        opacity: animation,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.02),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: ValueKey(state), child: child),
    );
  }

  // Side by side on ordinary phones (about 312 px of content at 360 dp);
  // stacked only on very narrow windows or at large text sizes.
  bool _narrow(BuildContext context, double width) =>
      width < 280 || MediaQuery.textScalerOf(context).scale(10) > 13;

  Widget _tile(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String? hint,
    required VoidCallback? onTap,
    required bool filled,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final foreground = filled ? scheme.onPrimary : scheme.onSurface;
    final muted = filled ? scheme.onPrimary : scheme.onSurfaceVariant;
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: onTap != null,
        child: Material(
          color: filled ? scheme.primary : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 140),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExcludeSemantics(
                      child: Icon(icon, size: 36, color: foreground),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      label,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: foreground,
                      ),
                    ),
                    if (hint != null)
                      Text(
                        hint,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: muted,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The two system pickers as large tiles; stacked when narrow or at large
  /// text sizes.
  List<Widget> _sourceTiles(BuildContext context, ConverterSession session) {
    final photos = session.isBusy
        ? null
        : () => _acquire(session, InputKind.photos);
    final files = session.isBusy
        ? null
        : () => _acquire(session, InputKind.files);
    final audio = widget.task == ConversionTask.audio;
    return [
      LayoutBuilder(
        builder: (context, constraints) {
          final stacked = _narrow(context, constraints.maxWidth);
          // Two-up on a 360 dp phone each tile is about 150 px: a hint would
          // wrap to three lines, so only roomier tiles show it.
          final hints = stacked || constraints.maxWidth >= 360;
          final photosTile = _tile(
            context,
            icon: Icons.photo_library_outlined,
            label: context.tr('Photos & videos'),
            hint: hints ? context.tr('Camera roll and albums') : null,
            onTap: photos,
            filled: true,
          ).nativeUiId(NativeUiIds.sourceChoosePhotos);
          final filesTile = _tile(
            context,
            icon: Icons.folder_open,
            label: audio
                ? context.tr('Files · video or audio')
                : context.tr('Files'),
            hint: hints ? context.tr('Drive, Downloads, USB') : null,
            onTap: files,
            filled: false,
          ).nativeUiId(NativeUiIds.sourceChooseFile);
          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [photosTile, const SizedBox(height: 12), filesTile],
            );
          }
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: photosTile),
                const SizedBox(width: 12),
                Expanded(child: filesTile),
              ],
            ),
          );
        },
      ),
    ];
  }

  Widget _quietRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool pro = false,
    String? semanticsLabel,
  }) {
    final tile = ListTile(
      minTileHeight: 48,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: Icon(icon),
      enabled: onTap != null,
      title: Text(label),
      trailing: pro ? const ProChip() : null,
      onTap: onTap,
    );
    return semanticsLabel == null
        ? tile
        : Semantics(
            label: semanticsLabel,
            button: true,
            enabled: onTap != null,
            onTap: onTap,
            excludeSemantics: true,
            child: tile,
          );
  }

  Widget _importedCopiesRow(BuildContext context, ConverterSession session) =>
      _quietRow(
        context,
        icon: Icons.inventory_2_outlined,
        label: context.tr('Imported copies'),
        onTap: session.isBusy
            ? null
            : () => _reviewImportedCopies(session, session.source),
      ).nativeUiId(NativeUiIds.sourceImportedCopies);

  /// A shortcut to the latest imported copies. Choosing one takes the same
  /// guarded path as the Imported copies dialog.
  List<Widget> _recent(BuildContext context, ConverterSession session) {
    final copies = session.importedCopies;
    final shown = copies.reversed.take(10).toList();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final previous = session.source;
    return [
      const SizedBox(height: 16),
      SectionHeaderRow(
        title: context.tr('Recently added'),
        action: TextButton(
          onPressed: session.isBusy
              ? null
              : () => _reviewImportedCopies(session, previous),
          child: Text(context.tr('See all')),
        ).nativeUiId(NativeUiIds.sourceRecentSeeAll),
      ),
      const SizedBox(height: 8),
      SizedBox(
        height: MediaQuery.textScalerOf(context).scale(100),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: shown.length,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (context, i) {
            final copy = shown[i];
            final name =
                copy.displayName ??
                context.tr('Imported copy {0}', [copies.indexOf(copy) + 1]);
            return SizedBox(
              width: 168,
              child: MergeSemantics(
                child: Semantics(
                  button: true,
                  enabled: !session.isBusy,
                  child: Material(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(16),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: session.isBusy
                          ? null
                          : () => _selectImportedCopy(session, previous, copy),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            ExcludeSemantics(
                              child: Icon(
                                Icons.movie_outlined,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall,
                            ),
                            Text(
                              mediaSize(copy.bytes, context.numbers),
                              maxLines: 1,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ).nativeUiId(NativeUiIds.input(copy.attempt, 'recent-copy'));
          },
        ),
      ),
    ];
  }

  /// Quiet rows for batch selection. Guards match the former button stack.
  List<Widget> _batchRows(BuildContext context, ConverterSession session) {
    final allowed = session.features.allows(AppFeature.batch);
    if (!allowed && session.commerce == null) return const [];
    final full = session.isBusy || session.sources.length >= 20;
    final reviewedSource = session.source;
    return [
      _quietRow(
        context,
        icon: allowed ? Icons.library_add_outlined : Icons.lock_outline,
        label: context.tr('Select several files'),
        pro: !allowed,
        semanticsLabel: session.features.communityBuild
            ? context.tr('Select several files')
            : context.tr('Select several files · Pro'),
        onTap: full ? null : () => _selectMany(session, reviewedSource),
      ).nativeUiId(NativeUiIds.sourceSelectFiles),
      if (reviewedSource != null && allowed) ...[
        _quietRow(
          context,
          icon: Icons.add,
          label: context.tr('Add another file'),
          onTap: full
              ? null
              : () => session.acquire(InputKind.files, append: true),
        ).nativeUiId(NativeUiIds.sourceAppendFiles),
        _quietRow(
          context,
          icon: Icons.add_photo_alternate_outlined,
          label: context.tr('Add several from Photos'),
          onTap: full ? null : () => session.acquireMany(InputKind.photos),
        ).nativeUiId(NativeUiIds.sourceAppendPhotos),
      ],
    ];
  }

  /// Replace: the same pickers as the idle page, in a sheet over the file.
  Future<void> _replace(ConverterSession session) async {
    if (session.isBusy) return;
    final previous = session.source;
    final choice = await showModalBottomSheet<_ReplaceChoice>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _quietRow(
              sheetContext,
              icon: Icons.photo_library_outlined,
              label: sheetContext.tr('Photos & videos'),
              onTap: () => Navigator.pop(sheetContext, _ReplaceChoice.photos),
            ).nativeUiId(NativeUiIds.sourceChoosePhotos),
            _quietRow(
              sheetContext,
              icon: Icons.folder_open,
              label: widget.task == ConversionTask.audio
                  ? sheetContext.tr('Files · video or audio')
                  : sheetContext.tr('Files'),
              onTap: () => Navigator.pop(sheetContext, _ReplaceChoice.files),
            ).nativeUiId(NativeUiIds.sourceChooseFile),
            if (session.importedCopies.isNotEmpty)
              _quietRow(
                sheetContext,
                icon: Icons.inventory_2_outlined,
                label: sheetContext.tr('Imported copies'),
                onTap: () =>
                    Navigator.pop(sheetContext, _ReplaceChoice.imported),
              ).nativeUiId(NativeUiIds.sourceImportedCopies),
          ],
        ).nativeUiId(NativeUiIds.sourceReplaceSheet, mergeDescendants: false),
      ),
    );
    if (choice == null || !mounted || session.isBusy) return;
    switch (choice) {
      case _ReplaceChoice.imported:
        await _reviewImportedCopies(session, previous);
      case _ReplaceChoice.photos:
        _acquire(session, InputKind.photos);
      case _ReplaceChoice.files:
        _acquire(session, InputKind.files);
    }
  }

  /// Media first: a verified file, then what to make from it.
  List<Widget> _chooser(
    BuildContext context,
    ConverterSession session,
    SelectedSource source,
  ) => [
    ..._notices(context, session),
    SourceHeroCard(
      source: source,
      onReplace: session.isBusy ? null : () => _replace(session),
    ),
    const SizedBox(height: 12),
    const OriginalUntouchedChip(),
    ..._selection(session),
    ..._batchRows(context, session),
    const SizedBox(height: 24),
    ActionChooser(
      session: session,
      source: source,
      batchSources: session.sources,
      onChoose: (task) => _open(session, task),
    ),
  ];

  /// The session message and import issues as tonal banners.
  List<Widget> _notices(
    BuildContext context,
    ConverterSession session, {
    bool issues = true,
  }) => [
    if (session.message != null) ...[
      NoticeBanner(text: context.trComposed(session.message!)),
      const SizedBox(height: 16),
    ],
    if (issues)
      for (final issue in session.acquisitionIssues) ...[
        NoticeBanner(text: context.trComposed(issue), tone: NoticeTone.error),
        const SizedBox(height: 8),
      ],
  ];

  List<Widget> _selection(ConverterSession session) {
    if (session.sources.length < 2) return [];
    final scheme = Theme.of(context).colorScheme;
    final total = session.sources.fold<int>(
      0,
      (sum, selected) => sum + selected.input.bytes,
    );
    return [
      const SizedBox(height: 16),
      Text(
        context.tr('{0} files · {1}', [
          session.sources.length,
          mediaSize(total, context.numbers),
        ]),
        style: Theme.of(context).textTheme.titleMedium,
      ).nativeUiId(NativeUiIds.sourceSelectionCount),
      for (final selected in session.sources)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: ExcludeSemantics(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: SizedBox.square(
                dimension: 40,
                child: Icon(
                  selected.media.video != null
                      ? Icons.movie_outlined
                      : Icons.audiotrack_outlined,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
          ),
          title: Text(
            selected.input.displayName ??
                context.tr('Imported file {0}', [
                  session.sources.indexOf(selected) + 1,
                ]),
          ),
          subtitle: Text(
            mediaSummary(selected.media, selected.input.bytes, context.numbers),
          ),
          trailing: IconButton(
            tooltip: context.tr('Remove from selection'),
            onPressed: session.isBusy
                ? null
                : () => session.removeSource(selected.input.attempt),
            icon: const Icon(Icons.close),
          ),
        ),
    ];
  }

  /// Task first, or no verified file yet: pick, watch the import, review.
  List<Widget> _picker(BuildContext context, ConverterSession session) {
    final progress = session.inputProgress;
    final busy = session.isAcquiring;
    final stage = session.acquisition == AcquisitionState.inspecting
        ? 'Reading details'
        : switch (progress.phase) {
            InputPhase.choosing => 'Choose a file in the system picker',
            InputPhase.waiting => 'Downloading from your file provider',
            InputPhase.copying => 'Copying to ClipSail',
            InputPhase.verifying => 'Checking the copy',
          };
    final task = widget.task;
    final source = session.source;
    if (task != null && source != null && !busy) {
      return _taskFirstVerified(context, session, task, source);
    }
    return [
      PageHeading(
        context.tr('Choose your file.'),
        style: Theme.of(context).textTheme.headlineMedium,
      ),
      const SizedBox(height: 12),
      Text(
        context.tr(
          'Choose one file to get started. Your original will be kept unchanged.',
        ),
      ),
      const SizedBox(height: 24),
      if (busy) ...[
        _progressCard(context, session, stage),
        const SizedBox(height: 8),
      ] else ...[
        ..._sourceTiles(context, session),
        const SizedBox(height: 8),
      ],
      if (session.importedCopies.isNotEmpty) ...[
        _importedCopiesRow(context, session),
        if (!busy && source == null) ..._recent(context, session),
      ],
      ..._batchRows(context, session),
      if (session.message != null ||
          (!busy && session.acquisitionIssues.isNotEmpty))
        const SizedBox(height: 16),
      ..._notices(context, session, issues: !busy),
    ];
  }

  /// Task first with a verified file: the same layout as the media-first
  /// chooser, ending in Continue. Pickers and imported copies live in Replace.
  /// A fresh single pick skips this view on the way in (see [_pickThenOpen]);
  /// it is where setup returns to, and where several files are reviewed.
  List<Widget> _taskFirstVerified(
    BuildContext context,
    ConverterSession session,
    ConversionTask task,
    SelectedSource source,
  ) => [
    PageHeading(
      context.tr('Choose your file.'),
      style: Theme.of(context).textTheme.headlineMedium,
    ),
    const SizedBox(height: 16),
    ..._notices(context, session),
    SourceHeroCard(
      source: source,
      onReplace: session.isBusy ? null : () => _replace(session),
    ),
    const SizedBox(height: 12),
    const OriginalUntouchedChip(),
    ..._selection(session),
    ..._batchRows(context, session),
    const SizedBox(height: 24),
    FilledButton(
      onPressed: session.isBusy ? null : () => _open(session, task),
      child: Text(context.tr('Continue')),
    ).nativeUiId(
      NativeUiIds.input(source.input.attempt, NativeUiIds.sourceContinue),
    ),
  ];

  /// Import progress as a card at the top, with a visible Cancel.
  Widget _progressCard(
    BuildContext context,
    ConverterSession session,
    String stage,
  ) {
    final progress = session.inputProgress;
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                context.tr(stage),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value:
                  session.acquisition == AcquisitionState.acquiring &&
                      progress.phase == InputPhase.copying
                  ? progress.fraction
                  : null,
              semanticsLabel: context.tr(stage),
            ),
            if (progress.phase == InputPhase.copying) ...[
              const SizedBox(height: 8),
              Text(
                progress.total == null
                    ? context.tr('{0} copied', [
                        mediaSize(progress.bytes, context.numbers),
                      ])
                    : context.tr('{0} copied of {1}', [
                        mediaSize(progress.bytes, context.numbers),
                        mediaSize(progress.total!, context.numbers),
                      ]),
              ),
            ],
            if (progress.phase == InputPhase.waiting) ...[
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'A file from iCloud Drive or Google Drive may need to download first. This is separate from conversion.',
                ),
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: session.cancelAcquisition,
              child: Text(context.tr('Cancel import')),
            ),
          ],
        ),
      ),
    );
  }
}
