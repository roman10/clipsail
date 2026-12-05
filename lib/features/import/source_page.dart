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
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/page_heading.dart';
import '../configure/audio_configure_page.dart';
import '../configure/configure_page.dart';
import '../configure/source_summary_card.dart';
import '../processing/processing_page.dart';
import 'action_chooser.dart';
import '../commerce/pro_entry.dart';

class SourcePage extends StatefulWidget {
  const SourcePage({
    super.key,
    this.task,
    required this.loadSession,
    this.startWith,
  });

  /// The chosen outcome, or null when the user picks media first (Add media).
  /// Without one, a verified file leads to the action chooser.
  final ConversionTask? task;
  final Future<ConverterSession> Function() loadSession;

  /// Opens this picker once the session is ready, saving one tap. Canceling it
  /// leaves both pickers on this page.
  final InputKind? startWith;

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
      session.acquire(kind).ignore();
    });
  }

  void _acquire(ConverterSession session, InputKind kind) {
    _startedWith = true;
    session.acquire(kind);
  }

  Future<void> _reviewImportedCopies(
    ConverterSession session,
    SelectedSource? previous,
  ) async {
    bool current() =>
        mounted &&
        identical(_session, session) &&
        identical(session.source, previous) &&
        ModalRoute.of(context)?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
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
          title: const Text('Imported copies'),
          children: [
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Choose a private copy already stored in ClipSail. This does not reopen the original or start conversion. Copies follow the existing retention policy.',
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
                child: Text(copies[i].displayName ?? 'Imported copy ${i + 1}'),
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
              child: const Text('Close'),
            ).nativeUiId(NativeUiIds.importedCopiesClose),
          ],
        ).nativeUiId(NativeUiIds.importedCopiesRoute, mergeDescendants: false),
      );
    } finally {
      _importedCopiesOpen = false;
    }
    if (selected == null || !current() || session.isBusy) return;
    await session.reviewImportedCopy(selected, current: current);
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
              title: Text(widget.task?.label ?? 'Add media')
                  .nativeUiId(NativeUiIds.sourceRoute),
            ),
            body: SafeArea(
              child: PageContent(
                children: [
                  const Text(
                    'Choose one file to get started. Your original will be kept unchanged.',
                  ),
                  const SizedBox(height: 24),
                  if (_loading)
                    const LinearProgressIndicator(
                      semanticsLabel: 'Preparing file access',
                    ),
                  if (_failed) ...[
                    const Text(
                      'File access could not be prepared. Your files were retained.',
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _load,
                      child: const Text('Try again'),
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
          title: Text(widget.task?.label ?? 'Add media')
              .nativeUiId(NativeUiIds.sourceRoute),
        ),
        body: SafeArea(
          child: PageContent(
            children: [
              if (widget.task == null && source != null && !busy)
                ..._chooser(context, session, source)
              else
                ..._picker(context, session),
              for (final warning in session.warnings) ...[
                const SizedBox(height: 16),
                Text(warning),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The two system pickers and the provider note, shared by both layouts.
  List<Widget> _pickers(
    BuildContext context,
    ConverterSession session, {
    required bool primary,
  }) {
    final reviewedSource = session.source;
    final photos = session.isBusy
        ? null
        : () => _acquire(session, InputKind.photos);
    final files = session.isBusy
        ? null
        : () => _acquire(session, InputKind.files);
    return [
      if (primary)
        FilledButton.icon(
          onPressed: photos,
          icon: const Icon(Icons.photo_library_outlined),
          label: const Text('Photos & videos'),
        ).nativeUiId(NativeUiIds.sourceChoosePhotos)
      else
        OutlinedButton.icon(
          onPressed: photos,
          icon: const Icon(Icons.photo_library_outlined),
          label: const Text('Photos & videos'),
        ).nativeUiId(NativeUiIds.sourceChoosePhotos),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: files,
        icon: const Icon(Icons.folder_open),
        label: Text(
          widget.task == ConversionTask.audio
              ? 'Files · video or audio'
              : 'Files',
        ),
      ).nativeUiId(NativeUiIds.sourceChooseFile),
      if (session.importedCopies.isNotEmpty) ...[
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: session.isBusy
              ? null
              : () => _reviewImportedCopies(session, reviewedSource),
          icon: const Icon(Icons.inventory_2_outlined),
          label: const Text('Imported copies'),
        ).nativeUiId(NativeUiIds.sourceImportedCopies),
      ],
      if (session.features.allows(AppFeature.batch) ||
          session.commerce != null) ...[
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: session.isBusy || session.sources.length >= 20
              ? null
              : () => _selectMany(session, reviewedSource),
          icon: Icon(
            session.features.allows(AppFeature.batch)
                ? Icons.library_add_outlined
                : Icons.lock_outline,
          ),
          label: Text(
            session.features.communityBuild
                ? 'Select several files'
                : 'Select several files · Pro',
          ),
        ).nativeUiId(NativeUiIds.sourceSelectFiles),
        if (session.source != null &&
            session.features.allows(AppFeature.batch)) ...[
          TextButton(
            onPressed: session.isBusy || session.sources.length >= 20
                ? null
                : () => session.acquire(InputKind.files, append: true),
            child: const Text('Add another file'),
          ).nativeUiId(NativeUiIds.sourceAppendFiles),
          TextButton(
            onPressed: session.isBusy || session.sources.length >= 20
                ? null
                : () => session.acquireMany(InputKind.photos),
            child: const Text('Add several from Photos'),
          ).nativeUiId(NativeUiIds.sourceAppendPhotos),
        ],
      ],
      const SizedBox(height: 16),
      Text(
        'A file from iCloud Drive or Google Drive may need to download first. This is separate from conversion.',
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    ];
  }

  /// Media first: a verified file, then what to make from it.
  List<Widget> _chooser(
    BuildContext context,
    ConverterSession session,
    SelectedSource source,
  ) => [
    if (session.message != null) ...[
      Semantics(liveRegion: true, child: Text(session.message!)),
      const SizedBox(height: 16),
    ],
    for (final issue in session.acquisitionIssues) ...[
      Text(issue),
      const SizedBox(height: 8),
    ],
    SourceSummaryCard(source: source),
    ..._selection(session),
    const SizedBox(height: 8),
    const Text('Imported copy verified. Your original stays unchanged.'),
    const SizedBox(height: 24),
    ActionChooser(
      session: session,
      source: source,
      batchSources: session.sources,
      onChoose: (task) => _open(session, task),
    ),
    const SizedBox(height: 32),
    PageHeading(
      'Choose a different file',
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 12),
    ..._pickers(context, session, primary: false),
  ];

  List<Widget> _selection(ConverterSession session) =>
      session.sources.length < 2
      ? []
      : [
          Text('${session.sources.length} selected files')
              .nativeUiId(NativeUiIds.sourceSelectionCount),
          for (final selected in session.sources)
            ListTile(
              title: Text(
                selected.input.displayName ??
                    'Imported file ${session.sources.indexOf(selected) + 1}',
              ),
              subtitle: Text(
                mediaSummary(selected.media, selected.input.bytes),
              ),
              trailing: IconButton(
                tooltip: 'Remove from selection',
                onPressed: session.isBusy
                    ? null
                    : () => session.removeSource(selected.input.attempt),
                icon: const Icon(Icons.close),
              ),
            ),
        ];

  /// Task first, or no verified file yet: pick, watch the import, review.
  List<Widget> _picker(BuildContext context, ConverterSession session) {
    final progress = session.inputProgress;
    final busy = session.isAcquiring;
    final stage = session.acquisition == AcquisitionState.inspecting
        ? 'Inspecting media'
        : switch (progress.phase) {
            InputPhase.choosing => 'Choose a file in the system picker',
            InputPhase.waiting => 'Waiting for your file provider',
            InputPhase.copying => 'Making a private copy',
            InputPhase.verifying => 'Verifying the imported copy',
          };
    final task = widget.task;
    final source = session.source;
    return [
      PageHeading(
        'Choose your file.',
        style: Theme.of(context).textTheme.headlineMedium,
      ),
      const SizedBox(height: 12),
      const Text(
        'Choose one file to get started. Your original will be kept unchanged.',
      ),
      const SizedBox(height: 24),
      ..._pickers(context, session, primary: true),
      if (busy) ...[
        const SizedBox(height: 24),
        Semantics(liveRegion: true, child: Text(stage)),
        const SizedBox(height: 12),
        LinearProgressIndicator(
          value:
              session.acquisition == AcquisitionState.acquiring &&
                  progress.phase == InputPhase.copying
              ? progress.fraction
              : null,
          semanticsLabel: stage,
        ),
        if (progress.phase == InputPhase.copying)
          Text(
            '${mediaSize(progress.bytes)} copied${progress.total == null ? '' : ' of ${mediaSize(progress.total!)}'}',
          ),
        TextButton(
          onPressed: session.cancelAcquisition,
          child: const Text('Cancel import'),
        ),
      ],
      if (session.message != null) ...[
        const SizedBox(height: 16),
        Semantics(liveRegion: true, child: Text(session.message!)),
      ],
      if (!busy)
        for (final issue in session.acquisitionIssues) Text(issue),
      if (task != null && source != null && !busy) ...[
        const SizedBox(height: 28),
        SourceSummaryCard(source: source),
        ..._selection(session),
        const SizedBox(height: 8),
        const Text('Imported copy verified. Your original stays unchanged.'),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: session.isBusy ? null : () => _open(session, task),
          child: const Text('Continue'),
        ).nativeUiId(
          NativeUiIds.input(source.input.attempt, NativeUiIds.sourceContinue),
        ),
      ],
    ];
  }
}
