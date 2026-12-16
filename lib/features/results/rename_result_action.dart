import 'package:flutter/material.dart';

import 'result_controller.dart';
import '../../l10n/app_strings.dart';

class RenameResultAction extends StatelessWidget {
  const RenameResultAction({super.key, required this.controller});
  final ResultController controller;
  @override
  Widget build(BuildContext context) {
    if (controller.oversized) return const SizedBox.shrink();
    return IconButton(
      tooltip: context.tr('Rename result'),
      icon: const Icon(Icons.edit_outlined),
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
    );
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.controller});
  final ResultController controller;
  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _text = TextEditingController(
    text: widget.controller.resultName ?? widget.controller.defaultName,
  );
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog.adaptive(
    scrollable: true,
    title: Text(context.tr('Rename result')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(
            'Choose the name shown in the app and used for future saved copies.',
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('result-name'),
          controller: _text,
          maxLength: 120,
          decoration: InputDecoration(labelText: context.tr('Result name')),
        ),
        ValueListenableBuilder(
          valueListenable: _text,
          builder: (context, _, _) => Text(
            context.tr('New name: {0}', [
              widget.controller.normalizedName(_text.text),
            ]),
          ),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(
          context,
          widget.controller.normalizedName(_text.text),
        ),
        child: Text(context.tr('Rename')),
      ),
    ],
  );
}
