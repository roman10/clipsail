import 'package:flutter/material.dart';

import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/page_content.dart';

class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Privacy')),
    body: const SafeArea(
      child: PageContent(
        children: [
          _PrivacySection(
            'Processing stays on your device',
            'ClipSail converts private copies on this device. The app does not upload your media or send diagnostics automatically. Your original is never overwritten or deleted.',
          ),
          _PrivacySection(
            'Files and cloud providers',
            'You choose items through Photos or Files; Pro also supports multiple-item imports. Your chosen provider may download a cloud item and use its own network connection or sign-in. Conversion starts only after a verified private copy is available.',
          ),
          _PrivacySection(
            'System backups and connected services',
            'Your operating system may include app data in backups or device transfers according to your settings. Files, Photos and other apps may sync copies you save or share. Manage those copies and backups through the relevant system or service settings.',
          ),
          _PrivacySection(
            'Saving and sharing are your choice',
            'A completed result first lives in the app. Save creates a separate copy in your chosen Files or Photos/Gallery destination. Share hands a copy to another app through the system sheet. That app or provider then handles the copy under its own privacy rules. Opening a share sheet does not prove delivery.',
          ),
          _PrivacySection(
            'Private storage and retention',
            'Unused temporary work expires after 24 hours. Staged input copies are eligible for cleanup after seven days; active work, your current selection and uncertain-save dependencies stay protected. A newer job using the same input extends its deadline. Retry views show the deadline before expiry. Restarting after expiry requires selecting the original again.',
          ),
          _PrivacySection(
            'Completed results and deletion',
            'Completed results remain until you explicitly delete the app result in Library. Removing a Library entry only hides it. App cleanup never deletes originals or external saved copies. Uninstalling the app can remove its private files; keep an external copy of results you need.',
          ),
          _PrivacySection(
            'Support reports are opt-in',
            'Creating a support report shows a local, editable preview. Generated reports contain numeric app/OS/component versions and coarse operation/error counts. They exclude media, filenames, paths, provider links, thumbnails, job identifiers and raw logs. No analytics service receives these reports automatically.',
          ),
          _PrivacySection(
            'Review before sharing',
            'Remove details you do not want to include. Save and Share use exactly the text displayed in the editor. Text you add is included too, so avoid adding personal information or media locations. Reviewed reports and their recovery records stay in app storage. An uncertain external save is checked only when you explicitly choose to check it.',
          ),
          _PrivacySection(
            'Apple and Google purchases',
            'When purchases are available, your store account and Apple or Google handle billing, purchase recovery and subscription management. ClipSail checks purchases through the store on this device. It does not send your media or purchase receipts to a ClipSail entitlement server. Purchase details are excluded from support reports.',
          ),
          _PrivacySection(
            'Contact',
            'Publisher: roman10. For privacy or support questions, contact hello@clipsail.app.',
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
