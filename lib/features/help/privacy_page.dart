import 'package:flutter/material.dart';

import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/page_content.dart';
import '../../l10n/app_strings.dart';

class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Privacy'))),
    body: SafeArea(
      child: PageContent(
        children: [
          _PrivacySection(
            context.tr('Processing stays on your device'),
            context.tr(
              'ClipSail converts private copies on this device. The app does not upload your media or send diagnostics automatically. Your original is never overwritten or deleted.',
            ),
          ),
          _PrivacySection(
            context.tr('Files and cloud providers'),
            context.tr(
              'You choose items through Photos or Files; Pro also supports multiple-item imports. Your chosen provider may download a cloud item and use its own network connection or sign-in. Conversion starts only after a verified private copy is available.',
            ),
          ),
          _PrivacySection(
            context.tr('System backups and connected services'),
            context.tr(
              'Your operating system may include app data in backups or device transfers according to your settings. Files, Photos and other apps may sync copies you save or share. Manage those copies and backups through the relevant system or service settings.',
            ),
          ),
          _PrivacySection(
            context.tr('Saving and sharing are your choice'),
            context.tr(
              'A completed result first lives in the app. Save creates a separate copy in your chosen Files or Photos/Gallery destination. Share hands a copy to another app through the system sheet. That app or provider then handles the copy under its own privacy rules. Opening a share sheet does not prove delivery.',
            ),
          ),
          _PrivacySection(
            context.tr('Private storage and retention'),
            context.tr(
              'Unused temporary work expires after 24 hours. Staged input copies are eligible for cleanup after seven days; active work, your current selection and uncertain-save dependencies stay protected. A newer job using the same input extends its deadline. Retry views show the deadline before expiry. Restarting after expiry requires selecting the original again.',
            ),
          ),
          _PrivacySection(
            context.tr('Completed results and deletion'),
            context.tr(
              'Completed results remain until you explicitly delete the app result in Library. Removing a Library entry only hides it. App cleanup never deletes originals or external saved copies. Uninstalling the app can remove its private files; keep an external copy of results you need.',
            ),
          ),
          _PrivacySection(
            context.tr('Support reports are opt-in'),
            context.tr(
              'Creating a support report shows a local, editable preview. Generated reports contain numeric app/OS/component versions and coarse operation/error counts. They exclude media, filenames, paths, provider links, thumbnails, job identifiers and raw logs. No analytics service receives these reports automatically.',
            ),
          ),
          _PrivacySection(
            context.tr('Review before sharing'),
            context.tr(
              'Remove details you do not want to include. Save and Share use exactly the text displayed in the editor. Text you add is included too, so avoid adding personal information or media locations. Reviewed reports and their recovery records stay in app storage. An uncertain external save is checked only when you explicitly choose to check it.',
            ),
          ),
          _PrivacySection(
            context.tr('Apple and Google purchases'),
            context.tr(
              'When purchases are available, your store account and Apple or Google handle billing, purchase recovery and subscription management. ClipSail checks purchases through the store on this device. It does not send your media or purchase receipts to a ClipSail entitlement server. Purchase details are excluded from support reports.',
            ),
          ),
          _PrivacySection(
            context.tr('Contact'),
            context.tr(
              'Publisher: roman10. For privacy or support questions, contact hello@clipsail.app.',
            ),
          ),
        ],
      ),
    ),
  );
}

class _PrivacySection extends StatelessWidget {
  const _PrivacySection(this.title, this.body);
  final String title, body;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PageHeading(title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(body),
      ],
    ),
  );
}
