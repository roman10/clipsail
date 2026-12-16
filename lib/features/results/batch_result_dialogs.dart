import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../results/batch_result_deletion.dart';
import '../../shared/media_labels.dart';

/// Asks before another copy is exported over an uncertain earlier save.
Future<bool> confirmUncertainResultExport(BuildContext context) async =>
    await showAdaptiveDialog<bool>(
      context: context,
      builder: (context) => AlertDialog.adaptive(
        scrollable: true,
        title: Text(context.tr('Check the earlier save')),
        content: Text(
          context.tr(
            'An earlier external copy may already exist. Check its destination before deliberately creating another copy.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('Skip this result')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('Create another copy')),
          ),
        ],
      ),
    ) ??
    false;

/// Confirms deleting the reviewed [rows]; [uncertain] is the second
/// acknowledgement for rows whose earlier external save is uncertain.
Future<bool> confirmBatchResultDeletion(
  BuildContext context,
  List<ReviewedBatchDeletion> rows, {
  bool uncertain = false,
}) async {
  final bytes = rows.fold<int>(0, (sum, row) => sum + row.review.bytes);
  return await showAdaptiveDialog<bool>(
        context: context,
        builder: (context) => AlertDialog.adaptive(
          scrollable: true,
          title: Text(
            uncertain
                ? context.tr('Delete despite uncertain saves?')
                : context.tr('Delete selected app results?'),
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                uncertain
                    ? context.tr(
                        'An external copy may already exist for these results. Check each destination. Deleting the app result does not resolve that save and can prevent a later app-based check. Skip keeps these results; other confirmed results can still be deleted.',
                      )
                    : context.tr(
                        'Delete {0} reviewed app-owned results ({1} including receipts)? History entries stay, but these jobs will no longer open or restart. Staged inputs, originals, external copies and save journals stay retained.',
                        [rows.length, mediaSize(bytes, context.numbers)],
                      ),
              ),
              const SizedBox(height: 12),
              for (final row in rows) Text(row.selection.name),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(
                uncertain
                    ? context.tr('Skip uncertain results')
                    : context.tr('Keep results'),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                uncertain
                    ? context.tr('Delete despite uncertain saves')
                    : context.tr('Delete app results'),
              ),
            ),
          ],
        ),
      ) ??
      false;
}
