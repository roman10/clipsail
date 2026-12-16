import 'package:flutter/widgets.dart';

import '../../l10n/app_strings.dart';
import '../../shared/widgets/confirm_dialog.dart';

/// Asks before Setup leaves with unsaved edits. Resolves true only when the
/// user chooses Discard. The imported file is not touched either way.
Future<bool> confirmDiscardSetupChanges(BuildContext context) async =>
    await showConfirmDialog(
      context,
      title: context.tr('Discard changes?'),
      message: context.tr(
        'Your edits and choices on this page will be lost. The imported file stays available in ClipSail.',
      ),
      keepLabel: context.tr('Keep editing'),
      confirmLabel: context.tr('Discard'),
    ) ==
    true;
