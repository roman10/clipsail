import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../shared/native_ui_ids.dart';

import '../../jobs/job_record.dart';
import '../../platform/file_types.dart';
import 'result_controller.dart';
import '../../l10n/app_strings.dart';

/// The result's file actions and their in-place feedback: Save and Share
/// buttons, a status line directly above them and a snackbar confirmation.
class SaveActions extends StatefulWidget {
  const SaveActions({super.key, required this.controller, this.pinned = false});
  final ResultController controller;

  /// Whether the actions sit in a bar pinned to the bottom of the screen, so a
  /// snackbar can float above them.
  final bool pinned;

  /// Whether both action rows fit beside each other at this width and scale.
  static bool sideBySide(BuildContext context, double width) =>
      width >= 336 && MediaQuery.textScalerOf(context).scale(14) <= 16;

  /// Conservative height of the action bar including its status block, used
  /// to decide whether it can be pinned without covering more than ~40% of the
  /// viewport.
  static double estimatedHeight(
    BuildContext context,
    double width, {
    required ResultController controller,
  }) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final video = controller.artifact?.result.media.video != null;
    final button = (20 * scale + 32).clamp(52.0, double.infinity);
    final side = sideBySide(context, width - 32);
    final rows = video ? (side ? 2 : 3) : (side ? 1 : 2);
    final job = controller.job;
    final reporting =
        controller.busy || (job != null && job.exportState != ExportState.none);
    final line = 24 * scale;
    final status =
        (reporting ? 2 * line + 16 : 0) +
        (job?.exportCleanupPending == true ? 3 * line : 0) +
        (controller.canCheckSave ? 48 : 0);
    return rows * button + (rows - 1) * 8 + 24 + status;
  }

  @override
  State<SaveActions> createState() => _SaveActionsState();
}

class _SaveActionsState extends State<SaveActions> {
  ResultController get controller => widget.controller;

  /// A save started while this view was showing, so its success earns a
  /// confirmation; a result opened already saved does not.
  bool _pendingConfirm = false;
  String? _confirmedAttempt;
  late Listenable _listenable = Listenable.merge([
    controller,
    controller.session,
  ]);

  @override
  void initState() {
    super.initState();
    _listenable.addListener(_changed);
  }

  @override
  void didUpdateWidget(SaveActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      _listenable.removeListener(_changed);
      _listenable = Listenable.merge([controller, controller.session]);
      _listenable.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _listenable.removeListener(_changed);
    super.dispose();
  }

  bool get _succeeded {
    final job = controller.job;
    return job != null &&
        job.exportKind == ExportKind.save &&
        job.exportState == ExportState.saved &&
        (job.exportVerified || job.exportSystemConfirmed);
  }

  void _changed() {
    if (controller.busy && controller.action == ResultAction.saving) {
      _pendingConfirm = true;
      return;
    }
    final job = controller.job;
    final attempt = job?.exportAttemptId;
    if (!_pendingConfirm || controller.busy || job == null || attempt == null) {
      return;
    }
    if (_succeeded && _confirmedAttempt != attempt) {
      _pendingConfirm = false;
      _confirmedAttempt = attempt;
      WidgetsBinding.instance.addPostFrameCallback((_) => _confirm(job));
    } else if (job.exportState != ExportState.choosing &&
        job.exportState != ExportState.writing) {
      _pendingConfirm = false;
    }
  }

  /// A snackbar confirms success; uncertain outcomes never rely on one.
  void _confirm(JobRecord job) {
    if (!mounted || !_isCurrent(context)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final files = job.exportTarget == SaveTarget.files;
    final bar = context.size?.height ?? 0;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(context.trComposed(_status(context))),
        behavior: SnackBarBehavior.floating,
        margin: widget.pinned ? EdgeInsets.fromLTRB(16, 0, 16, bar + 24) : null,
        action: files
            ? SnackBarAction(
                label: context.tr('Open'),
                onPressed: () {
                  if (mounted &&
                      _isCurrent(context) &&
                      !controller.actionsBlocked) {
                    controller.open(savedCopy: true);
                  }
                },
              )
            : null,
      ),
    );
  }

  bool _isCurrent(BuildContext context) =>
      context.mounted && ModalRoute.of(context)?.isCurrent == true;

  Future<bool> _reviewUncertainSave(BuildContext context) async {
    if (!controller.needsSaveReview) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(context.tr('An earlier save is uncertain')),
        content: Text(
          context.tr(
            'A copy may already exist at the destination. Check it before creating another copy or opening a new share sheet. Your app-owned result is safe.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('Not now')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'check'),
            child: Text(context.tr('Check saved copy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'continue'),
            child: Text(context.tr('Continue with a new action')),
          ),
        ],
      ),
    );
    if (choice == 'check' && context.mounted && _isCurrent(context)) {
      await controller.checkSave();
    }
    return choice == 'continue';
  }

  Future<void> _save(BuildContext context, SaveTarget target) async {
    if (!_isCurrent(context) || !await controller.prepareToLeave()) return;
    try {
      if (!context.mounted ||
          !_isCurrent(context) ||
          !await _reviewUncertainSave(context) ||
          !context.mounted ||
          !_isCurrent(context)) {
        return;
      }
      // Photos/Gallery saves never expose the file name, so skip the dialog.
      final choice = target == SaveTarget.library
          ? (
              name: controller.normalizedName(
                controller.resultName ?? controller.defaultName,
              ),
              target: target,
              useRememberedFolder: false,
            )
          : await showDialog<
              ({String name, SaveTarget target, bool useRememberedFolder})
            >(
              context: context,
              builder: (context) =>
                  _NameDialog(controller: controller, target: target),
            );
      if (choice != null && context.mounted && _isCurrent(context)) {
        await controller.save(
          choice.name,
          target: choice.target,
          rememberFolder: choice.target == SaveTarget.files,
          useRememberedFolder: choice.useRememberedFolder,
        );
      }
    } finally {
      controller.resumePreview();
    }
  }

  Future<void> _share(BuildContext context) async {
    if (!_isCurrent(context) || !await controller.prepareToLeave()) return;
    try {
      if (context.mounted &&
          _isCurrent(context) &&
          await _reviewUncertainSave(context) &&
          context.mounted &&
          _isCurrent(context)) {
        await controller.share();
      }
    } finally {
      controller.resumePreview();
    }
  }

  String _status(BuildContext context) {
    if (controller.action == ResultAction.renaming) return 'Renaming result…';
    if (controller.action == ResultAction.reviewingSettings) {
      return 'Reviewing reusable settings…';
    }
    final job = controller.job;
    if (job == null || job.exportState == ExportState.none) {
      return 'No file action yet. Your result is kept in the app.';
    }
    if (controller.action == ResultAction.checking) {
      return 'Checking the saved copy without changing it…';
    }
    if (controller.canceling) return 'Stopping the file action safely…';
    return switch (job.exportState) {
      ExportState.none => 'Your result is kept in the app.',
      ExportState.choosing =>
        job.exportKind == ExportKind.share
            ? 'Opening the system share sheet…'
            : 'Choose where to save your copy…',
      ExportState.writing =>
        job.exportTarget == SaveTarget.library &&
                Theme.of(context).platform == TargetPlatform.iOS
            ? 'Waiting for Photos to confirm the save…'
            : 'Saving and verifying your copy…',
      ExportState.saved =>
        job.exportSystemConfirmed
            ? 'Saved to Photos.'
            : job.exportVerified
            ? job.exportTarget == SaveTarget.library
                  ? 'Saved to Gallery.'
                  : 'Saved copy verified.'
            : 'The saved copy needs checking.',
      ExportState.handedOff => 'Share sheet closed.',
      ExportState.canceled =>
        'File action canceled. Your result is still in the app.',
      ExportState.failed =>
        'File action failed. Your result is still in the app.',
      ExportState.interrupted => 'The external save outcome is uncertain. Check the destination before saving again.',
    };
  }

  ButtonStyle _style(BuildContext context, {bool progress = false}) {
    final scheme = Theme.of(context).colorScheme;
    return FilledButton.styleFrom(
      minimumSize: const Size(0, 52),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          Theme.of(context).platform == TargetPlatform.iOS ? 14 : 16,
        ),
      ),
      // The button that owns the running action stays legible while every
      // other file action is disabled.
      disabledBackgroundColor: progress ? scheme.secondaryContainer : null,
      disabledForegroundColor: progress ? scheme.onSecondaryContainer : null,
    );
  }

  /// Label for a finished save on this target.
  String _savedLabel(SaveTarget target, bool ios) => switch (target) {
    SaveTarget.files => 'Saved to Files',
    SaveTarget.library => ios ? 'Saved to Photos' : 'Saved to Gallery',
  };

  /// Whether the status describes an outcome that needs the user's attention
  /// and so must stay visible rather than rely on a transient message.
  bool _needsAttention(JobRecord? job) =>
      job != null &&
      (job.exportCleanupPending ||
          const {
            ExportState.interrupted,
            ExportState.failed,
          }.contains(job.exportState) ||
          (job.exportState == ExportState.saved &&
              !job.exportVerified &&
              !job.exportSystemConfirmed));

  @override
  Widget build(BuildContext context) {
    final job = controller.job;
    final scheme = Theme.of(context).colorScheme;
    final colors = ClipSailColors.of(context);
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final disabled = controller.actionsBlocked;
    final video = controller.artifact!.result.media.video != null;
    final action = controller.action;
    final fileAction =
        controller.busy &&
        const {
          ResultAction.saving,
          ResultAction.sharing,
          ResultAction.checking,
        }.contains(action);
    final status = _status(context);
    final idle = status.startsWith('No file action yet');
    final attention = _needsAttention(job);
    final succeeded = _succeeded;
    final savedTarget = succeeded ? job!.exportTarget : null;
    final progressValue =
        job?.exportState == ExportState.writing &&
            action == ResultAction.saving &&
            !(job?.exportTarget == SaveTarget.library && ios) &&
            !controller.canceling
        ? controller.session.jobs.progress.clamp(0, .99).toDouble()
        : null;

    Widget running(String label, Color color) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            value: progressValue,
            color: color,
            semanticsLabel: context.trComposed(status),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            progressValue == null
                ? label
                : '$label ${context.numbers.percent((progressValue * 100).round())}',
          ),
        ),
      ],
    );
    final savingTarget = fileAction && action == ResultAction.saving
        ? job?.exportTarget
        : null;
    final sharing = fileAction && action == ResultAction.sharing;

    final libraryDone = savedTarget == SaveTarget.library;
    final filesDone = savedTarget == SaveTarget.files;
    final libraryLabel = ios ? 'Save to Photos' : 'Save to Gallery';
    final library =
        (libraryDone
                ? FilledButton.tonalIcon(
                    style: _style(context),
                    onPressed: disabled
                        ? null
                        : () => _save(context, SaveTarget.library),
                    icon: const Icon(Icons.check),
                    label: Text(
                      context.tr(_savedLabel(SaveTarget.library, ios)),
                    ),
                  )
                : FilledButton.icon(
                    style: _style(
                      context,
                      progress: savingTarget == SaveTarget.library,
                    ),
                    onPressed: disabled
                        ? null
                        : () => _save(context, SaveTarget.library),
                    icon: savingTarget == SaveTarget.library
                        ? null
                        : const Icon(Icons.photo_library_outlined),
                    label: savingTarget == SaveTarget.library
                        ? running(
                            context.tr('Saving…'),
                            scheme.onSecondaryContainer,
                          )
                        : Text(context.tr(libraryLabel)),
                  ))
            .nativeUiId(NativeUiIds.job(controller.jobId, 'save-library'));
    Widget filesButton() {
      if (filesDone) {
        return FilledButton.tonalIcon(
          style: _style(context),
          onPressed: disabled ? null : () => _save(context, SaveTarget.files),
          icon: const Icon(Icons.check),
          label: Text(context.tr(_savedLabel(SaveTarget.files, ios))),
        );
      }
      final owner = savingTarget == SaveTarget.files;
      final label = owner
          ? running(
              context.tr('Saving…'),
              video ? scheme.onSecondaryContainer : scheme.onSecondaryContainer,
            )
          : Text(context.tr('Save to Files'));
      final icon = owner ? null : const Icon(Icons.folder_outlined);
      final style = _style(context, progress: owner);
      final onPressed = disabled
          ? null
          : () => _save(context, SaveTarget.files);
      return video
          ? FilledButton.tonalIcon(
              style: style,
              onPressed: onPressed,
              icon: icon,
              label: label,
            )
          : FilledButton.icon(
              style: style,
              onPressed: onPressed,
              icon: icon,
              label: label,
            );
    }

    final files = filesButton().nativeUiId(
      NativeUiIds.job(controller.jobId, 'save-files'),
    );
    final share = FilledButton.tonalIcon(
      style: _style(context, progress: sharing),
      onPressed: disabled ? null : () => _share(context),
      icon: sharing ? null : const Icon(Icons.ios_share),
      label: sharing
          ? running(context.tr('Sharing…'), scheme.onSecondaryContainer)
          : Text(context.tr('Share')),
    ).nativeUiId(NativeUiIds.job(controller.jobId, 'share'));

    final openSaved =
        job?.exportVerified == true && job?.exportTarget == SaveTarget.files;
    final statusBlock = <Widget>[
      if (!idle || fileAction)
        DecoratedBox(
          decoration: BoxDecoration(
            color: attention ? colors.cautionContainer : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: attention
                ? const EdgeInsets.all(12)
                : const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (attention) ...[
                  Icon(
                    Icons.info_outline,
                    size: 20,
                    color: colors.onCautionContainer,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          idle ? '' : context.trComposed(status),
                          style: attention
                              ? Theme.of(context).textTheme.bodyMedium
                                    ?.copyWith(color: colors.onCautionContainer)
                              : Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      if (fileAction)
                        TextButton(
                          onPressed: controller.canCancel
                              ? controller.cancelAction
                              : null,
                          child: Text(context.tr('Cancel file action')),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      if (fileAction && action == ResultAction.checking)
        LinearProgressIndicator(semanticsLabel: context.trComposed(status)),
      if (job?.exportCleanupPending == true)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            context.tr(
              'A partial copy may remain at the destination. Inspect it before creating another copy.',
            ),
          ),
        ),
      if (controller.canCheckSave || openSaved)
        Wrap(
          children: [
            if (controller.canCheckSave)
              TextButton(
                onPressed: disabled ? null : controller.checkSave,
                child: Text(
                  job?.exportTarget == SaveTarget.library
                      ? context.tr('Check save status')
                      : context.tr('Check saved copy'),
                ),
              ),
            if (openSaved)
              Semantics(
                identifier: 'saved-export-${job!.exportAttemptId}',
                child: TextButton(
                  onPressed: disabled
                      ? null
                      : () => controller.open(savedCopy: true),
                  child: Text(context.tr('Open saved copy')),
                ),
              ),
          ],
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ...statusBlock,
        if (statusBlock.isNotEmpty) const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 8.0;
            final side = SaveActions.sideBySide(context, constraints.maxWidth);
            if (video) {
              final tonal = side
                  ? Row(
                      children: [
                        Expanded(child: files),
                        const SizedBox(width: gap),
                        Expanded(child: share),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        files,
                        const SizedBox(height: gap),
                        share,
                      ],
                    );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  library,
                  const SizedBox(height: gap),
                  tonal,
                ],
              );
            }
            return side
                ? Row(
                    children: [
                      Expanded(flex: 5, child: files),
                      const SizedBox(width: gap),
                      Expanded(flex: 4, child: share),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      files,
                      const SizedBox(height: gap),
                      share,
                    ],
                  );
          },
        ),
      ],
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.controller, required this.target});
  final ResultController controller;
  final SaveTarget target;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(
    text: widget.controller.resultName ?? widget.controller.defaultName,
  );
  SaveTarget get _target => widget.target;
  String? _folderLabel;
  bool _folderReady = false;
  bool _useRememberedFolder = true;
  @override
  void initState() {
    super.initState();
    if (_target == SaveTarget.files) {
      _loadFolderLabel();
    } else {
      _folderReady = true;
    }
  }

  Future<void> _loadFolderLabel() async {
    final label = await widget.controller.rememberedFolderLabel();
    if (mounted) {
      setState(() {
        _folderLabel = label;
        _useRememberedFolder = label != null;
        _folderReady = true;
      });
    }
  }

  String get _library =>
      Theme.of(context).platform == TargetPlatform.iOS ? 'Photos' : 'Gallery';
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(
      _target == SaveTarget.files
          ? context.tr('Save to Files')
          : context.tr('Save to {0}', [context.tr(_library)]),
    ).nativeUiId(NativeUiIds.job(widget.controller.jobId, 'save-dialog')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_target == SaveTarget.library)
          Text(
            Theme.of(context).platform == TargetPlatform.iOS
                ? context.tr(
                    'Allow adding this video to Photos. Your library stays private.',
                  )
                : context.tr(
                    'Save a new video in Movies/ClipSail. The copy is checked before it appears in Gallery.',
                  ),
          ),
        if (_target == SaveTarget.files) ...[
          Text(
            !_folderReady
                ? context.tr('Loading saved folder…')
                : _folderLabel == null
                ? context.tr(
                    'Choose a folder when you save. A verified save remembers that folder.',
                  )
                : context.tr(
                    'Last saved folder: {0}. If access has changed, choose a folder again.',
                    [_folderLabel],
                  ),
          ),
          if (_folderLabel != null)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('Choose a different folder')),
              value: !_useRememberedFolder,
              onChanged: (value) =>
                  setState(() => _useRememberedFolder = !(value ?? false)),
            ),
        ],
        TextField(
          key: const Key('export-name'),
          controller: _name,
          maxLength: 200,
          decoration: InputDecoration(labelText: context.tr('File name')),
          onChanged: (_) => setState(() {}),
        ).nativeUiId(NativeUiIds.job(widget.controller.jobId, 'save-name')),
        const SizedBox(height: 12),
        Text(
          context.tr('Will save as: {0}', [
            widget.controller.normalizedName(_name.text),
          ]),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            'Spaces and unsupported characters become hyphens. The file format stays the same.',
          ),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ).nativeUiId(NativeUiIds.job(widget.controller.jobId, 'save-cancel')),
      FilledButton(
        onPressed: !_folderReady
            ? null
            : () => Navigator.pop(context, (
                name: widget.controller.normalizedName(_name.text),
                target: _target,
                useRememberedFolder: _useRememberedFolder,
              )),
        child: Text(
          _target == SaveTarget.files
              ? context.tr('Save file')
              : context.tr('Save to {0}', [context.tr(_library)]),
        ),
      ).nativeUiId(NativeUiIds.job(widget.controller.jobId, 'save-confirm')),
    ],
  );
}
