import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../jobs/job_record.dart';
import '../../platform/file_types.dart';
import 'result_controller.dart';

class SaveActions extends StatelessWidget {
  const SaveActions({super.key, required this.controller});
  final ResultController controller;

  bool _isCurrent(BuildContext context) =>
      context.mounted && ModalRoute.of(context)?.isCurrent == true;

  Future<bool> _reviewUncertainSave(BuildContext context) async {
    if (!controller.needsSaveReview) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('An earlier save is uncertain'),
        content: const Text(
          'A copy may already exist at the destination. Check it before creating another copy or opening a new share sheet. Your app-owned result is safe.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Not now'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'check'),
            child: const Text('Check saved copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'continue'),
            child: const Text('Continue with a new action'),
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
                controller.resultName ?? 'Converted',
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

  ButtonStyle _style(BuildContext context) => OutlinedButton.styleFrom(
    minimumSize: const Size(0, 52),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(
        Theme.of(context).platform == TargetPlatform.iOS ? 14 : 16,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final job = controller.job;
    final disabled = controller.actionsBlocked;
    final fileAction =
        controller.busy &&
        const {
          ResultAction.saving,
          ResultAction.sharing,
          ResultAction.checking,
        }.contains(controller.action);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        if (controller.artifact!.result.media.video != null) ...[
          FilledButton.icon(
            style: _style(context),
            onPressed: disabled
                ? null
                : () => _save(context, SaveTarget.library),
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(
              Theme.of(context).platform == TargetPlatform.iOS
                  ? 'Save to Photos'
                  : 'Save to Gallery',
            ),
          ).nativeUiId(NativeUiIds.job(controller.jobId, 'save-library')),
          const SizedBox(height: 12),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final actions = [
              OutlinedButton.icon(
                style: _style(context),
                onPressed: disabled
                    ? null
                    : () => _save(context, SaveTarget.files),
                icon: const Icon(Icons.folder_outlined),
                label: const Text('Save to Files'),
              ).nativeUiId(NativeUiIds.job(controller.jobId, 'save-files')),
              OutlinedButton.icon(
                style: _style(context),
                onPressed: disabled ? null : () => _share(context),
                icon: const Icon(Icons.ios_share),
                label: const Text('Share'),
              ).nativeUiId(NativeUiIds.job(controller.jobId, 'share')),
            ];
            return constraints.maxWidth >= 336 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 16
                ? Row(
                    children: [
                      Expanded(child: actions[0]),
                      const SizedBox(width: 12),
                      Expanded(child: actions[1]),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      actions[0],
                      const SizedBox(height: 12),
                      actions[1],
                    ],
                  );
          },
        ),
        const SizedBox(height: 16),
        Semantics(liveRegion: true, child: Text(_status(context))),
        if (fileAction) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value:
                job?.exportState == ExportState.writing &&
                    controller.action == ResultAction.saving &&
                    !(job?.exportTarget == SaveTarget.library &&
                        Theme.of(context).platform == TargetPlatform.iOS) &&
                    !controller.canceling
                ? controller.session.jobs.progress.clamp(0, .99)
                : null,
            semanticsLabel: _status(context),
          ),
          TextButton(
            onPressed: controller.canCancel ? controller.cancelAction : null,
            child: const Text('Cancel file action'),
          ),
        ],
        if (job?.exportCleanupPending == true)
          const Text(
            'A partial copy may remain at the destination. Inspect it before creating another copy.',
          ),
        if (controller.canCheckSave)
          TextButton(
            onPressed: disabled ? null : controller.checkSave,
            child: Text(
              job?.exportTarget == SaveTarget.library
                  ? 'Check save status'
                  : 'Check saved copy',
            ),
          ),
        if (job?.exportVerified == true &&
            job?.exportTarget == SaveTarget.files)
          Semantics(
            identifier: 'saved-export-${job!.exportAttemptId}',
            child: OutlinedButton(
              onPressed: disabled
                  ? null
                  : () => controller.open(savedCopy: true),
              child: const Text('Open saved copy'),
            ),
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
    text: widget.controller.resultName ?? 'Converted',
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
      _target == SaveTarget.files ? 'Save to Files' : 'Save to $_library',
    ).nativeUiId(NativeUiIds.job(widget.controller.jobId, 'save-dialog')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_target == SaveTarget.library)
          Text(
            Theme.of(context).platform == TargetPlatform.iOS
                ? 'Allow adding this video to Photos. Your library stays private.'
                : 'Save a new video in Movies/ClipSail. The copy is checked before it appears in Gallery.',
          ),
        if (_target == SaveTarget.files) ...[
          Text(
            !_folderReady
                ? 'Loading saved folder…'
                : _folderLabel == null
                ? 'Choose a folder when you save. A verified save remembers that folder.'
                : 'Last saved folder: $_folderLabel. If access has changed, choose a folder again.',
          ),
          if (_folderLabel != null)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Choose a different folder'),
              value: !_useRememberedFolder,
              onChanged: (value) =>
                  setState(() => _useRememberedFolder = !(value ?? false)),
            ),
        ],
        TextField(
          key: const Key('export-name'),
          controller: _name,
          maxLength: 200,
          decoration: const InputDecoration(labelText: 'File name'),
          onChanged: (_) => setState(() {}),
        ).nativeUiId(NativeUiIds.job(widget.controller.jobId, 'save-name')),
        const SizedBox(height: 12),
        Text('Will save as: ${widget.controller.normalizedName(_name.text)}'),
        const SizedBox(height: 8),
        const Text(
          'Spaces and unsupported characters become hyphens. The file format stays the same.',
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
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
          _target == SaveTarget.files ? 'Save file' : 'Save to $_library',
        ),
      ).nativeUiId(NativeUiIds.job(widget.controller.jobId, 'save-confirm')),
    ],
  );
}
