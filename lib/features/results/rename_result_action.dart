import 'package:flutter/material.dart';

import 'result_controller.dart';

class RenameResultAction extends StatelessWidget {
  const RenameResultAction({super.key, required this.controller});
  final ResultController controller;
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed:
        controller.actionsBlocked ||
            controller.oversized ||
            controller.nameWarning != null
        ? null
        : () async {
            bool current() =>
                context.mounted && ModalRoute.of(context)?.isCurrent == true;
            if (!current() || !await controller.prepareToLeave()) return;
            try {
              if (!context.mounted || !current()) return;
              final name = await showAdaptiveDialog<String>(
                context: context,
                builder: (_) => _RenameDialog(controller: controller),
              );
              if (name != null && context.mounted && current()) {
                await controller.rename(name);
              }
            } finally {
              controller.resumePreview();
            }
          },
    icon: const Icon(Icons.drive_file_rename_outline),
    label: const Text('Rename result'),
  );
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.controller});
  final ResultController controller;
  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _text = TextEditingController(
    text: widget.controller.resultName ?? 'Converted',
  );
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog.adaptive(
    scrollable: true,
    title: const Text('Rename result'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Choose the name shown in the app and used for future saved copies.',
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('result-name'),
          controller: _text,
          maxLength: 120,
          decoration: const InputDecoration(labelText: 'Result name'),
        ),
        ValueListenableBuilder(
          valueListenable: _text,
          builder: (context, _, _) =>
              Text('New name: ${widget.controller.normalizedName(_text.text)}'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(
          context,
          widget.controller.normalizedName(_text.text),
        ),
        child: const Text('Rename'),
      ),
    ],
  );
}
