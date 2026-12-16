import 'package:flutter/material.dart';

import '../../branding/app_identity.dart';
import '../../l10n/app_strings.dart';

/// The single reassurance line under a result. The longer explanations live in
/// a sheet opened by "How saving works".
class ResultTrustFooter extends StatelessWidget {
  const ResultTrustFooter({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.lock_outline, size: 16, color: muted),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  container: true,
                  child: Text(
                    context.tr(
                      'Your original is unchanged. This result stays private in {0} until you save or share it.',
                      [AppIdentity.name],
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    alignment: Alignment.centerLeft,
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: () => showModalBottomSheet<void>(
                    context: context,
                    showDragHandle: true,
                    isScrollControlled: true,
                    builder: (_) => const _HowSavingWorks(),
                  ),
                  child: Text(context.tr('How saving works')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HowSavingWorks extends StatelessWidget {
  const _HowSavingWorks();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(
                context.tr('How saving works'),
                style: theme.textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              context.tr(
                'Your original is unchanged. A result kept here is separate from a copy saved outside the app.',
              ),
            ),
            const SizedBox(height: 8),
            Text(context.tr('Location: in {0}', [AppIdentity.name])),
            const SizedBox(height: 8),
            Text(context.tr('Checked on this device. Kept in your Library.')),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(context.tr('Done')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
