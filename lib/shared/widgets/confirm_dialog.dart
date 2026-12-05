import 'package:flutter/cupertino.dart' show CupertinoDialogAction;
import 'package:flutter/material.dart';

import '../adaptive.dart';

/// A two-choice confirmation that follows the platform: a Material dialog on
/// Android and a Cupertino alert on iOS. The first choice keeps the current
/// state (false) and the second confirms (true); dismissing returns null.
Future<bool?> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String keepLabel,
  required String confirmLabel,
}) => showAdaptiveDialog<bool>(
  context: context,
  builder: (context) => AlertDialog.adaptive(
    scrollable: true,
    title: Text(title),
    content: Text(message),
    actions: usesCupertino(context)
        ? [
            _CupertinoChoice(
              label: keepLabel,
              onPressed: () => Navigator.pop(context, false),
            ),
            _CupertinoChoice(
              label: confirmLabel,
              isDefault: true,
              onPressed: () => Navigator.pop(context, true),
            ),
          ]
        : [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(keepLabel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(confirmLabel),
            ),
          ],
  ),
);

/// One node per action, carrying the label and the tap. The framework's
/// action drops its tap semantics at large text sizes, which would leave
/// screen-reader users without a way to choose.
class _CupertinoChoice extends StatelessWidget {
  const _CupertinoChoice({
    required this.label,
    required this.onPressed,
    this.isDefault = false,
  });
  final String label;
  final VoidCallback onPressed;
  final bool isDefault;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      button: true,
      onTap: onPressed,
      child: CupertinoDialogAction(
        isDefaultAction: isDefault,
        onPressed: onPressed,
        child: Text(label),
      ),
    ),
  );
}
