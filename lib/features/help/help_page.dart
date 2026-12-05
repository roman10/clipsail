import 'dart:io';

import 'package:flutter/material.dart';

import '../../shared/widgets/page_heading.dart';

import 'package:flutter/services.dart';

import '../../diagnostics/diagnostic_report.dart';
import '../../branding/app_identity.dart';
import '../../shared/widgets/page_content.dart';
import 'privacy_page.dart';

class HelpPage extends StatefulWidget {
  const HelpPage({super.key, this.onSupportReport, this.loadEnvironment});
  final VoidCallback? onSupportReport;
  final Future<DiagnosticEnvironment> Function()? loadEnvironment;
  @override
  State<HelpPage> createState() => _HelpPageState();
}

class _HelpPageState extends State<HelpPage> {
  late final Future<DiagnosticEnvironment> environment =
      widget.loadEnvironment?.call() ??
      DiagnosticEnvironment.fetch(Platform.operatingSystem);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Help and support')),
    body: SafeArea(
      child: PageContent(
        children: [
          Text(
            AppIdentity.tagline,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          const _HelpTopic(
            'Supported devices',
            'ClipSail requires Android 13 or later, or iOS 17 or later. Supported media and device resources still determine whether a conversion can run. Follow the processing screen’s guidance when leaving the app.',
          ),
          const _HelpTopic(
            'File and duration limits',
            'Choose one file up to 500 MB (500,000,000 bytes) and 10 minutes. Video supports H.264, HEVC, VP8, VP9, MPEG-4 and MJPEG, up to 4096×2160 (4K) and 60 fps. Converted video is always at most 1080p and 30 fps, so larger or faster recordings are scaled down. Higher resolution, higher frame rates and unknown video profiles are rejected for video conversion, with a message naming the limit. These video limits do not apply to audio extraction: an 8K or 120 fps video can still be converted to MP3 or M4A. Size, duration and protection limits apply to every job, including when restarting.',
          ),
          const _HelpTopic(
            'Supported media',
            'Video: MP4, MOV, MKV, WebM and AVI with supported H.264, HEVC, VP8, VP9, MPEG-4 or MJPEG video. Audio: MP3, M4A/AAC, WAV/PCM, FLAC and OGG/Opus (Vorbis or Opus, including .oga and .opus). Outputs: MP4 with H.264 and AAC (or no audio), MP3, M4A, or WAV with Pro. Files import, Share to ClipSail and Open With accept these media formats on Android and iOS; Photos picks videos only. Some providers label media as generic files; choosing a file does not guarantee it can be converted. Native preview may be unavailable even when conversion works. Video output is opaque; transparency, subtitles, attachments and extra audio tracks are not preserved. The first video and first audio track are used. HDR video (HDR10, HLG, and Dolby Vision from iPhone and most Android phones) is converted to standard dynamic range (SDR), so bright highlights and colors may look slightly different from the original. Dolby Vision without a standard HDR base layer (such as profile 5) is not supported. The app checks actual streams before Start; a matching file extension alone is not enough. Protected media and unsupported video profiles are rejected for video conversion. Audio extraction needs an audio track.',
          ),
          const _HelpTopic(
            'Quality levels',
            'Choose Smaller, Balanced or Higher quality. Lower quality trades detail for a smaller file; smaller output is not guaranteed for every source. Estimates are approximate, not maximum file sizes. Custom target sizes are not available in this release. Earlier results remain available.',
          ),
          const _HelpTopic(
            'Choosing from Files or Photos',
            'Choose a file and wait for its private copy to finish. Pro also supports multiple-item imports, with a separate result for each file. A cloud item may need a network connection or provider sign-in before it is available. If access is lost, the provider is unavailable or the copy changes, select the original again. Canceling selection keeps your earlier selection and results.',
          ),
          const _HelpTopic(
            'Where did my result go?',
            'Completed results first live in this app. Open Library to find them. Save to Files creates a separate copy in the folder you select. Video can also be saved to Photos/Gallery when available; audio uses Files. Canceling or failing a save keeps the app result, so you can save it again without converting again.',
          ),
          const _HelpTopic(
            'Share, Open and uncertain saves',
            'Share opens the system sheet; it does not prove that a recipient received or saved the file. Open asks a compatible app to play the result. If a save outcome is uncertain, check the chosen destination or use Check saved copy before saving another copy. A check reads the earlier copy without repairing, replacing or deleting it. A missing viewer can be handled by saving the file and choosing a compatible player.',
          ),
          const _HelpTopic(
            'Interrupted conversions and storage',
            'Follow the processing screen’s guidance. Some systems allow processing after you leave; others require keeping the app open. System limits can still stop work. Nothing restarts automatically. You can explicitly restart from the beginning while the retained input is available. Input copies are eligible for expiry after seven days; their retry screen shows the deadline. After expiry, select the original again. Keep enough device space for the input, output and temporary work.',
          ),
          const _HelpTopic(
            'Clearing space without losing originals',
            'Settings → App storage shows private usage and reviewed cleanup. Unused temporary work expires after 24 hours; active work, current selections and uncertain-save dependencies are protected. Removing a Library entry only hides it. Delete app result in Library removes only that app-owned output, leaving originals and external saved copies unchanged. Keep an external copy before uninstalling.',
          ),
          const _HelpTopic(
            'Earlier apps and purchases',
            'ClipSail is a separate app with a useful free core and no ads or daily conversion quota. When Pro purchases are available, restore this app’s purchases through the same Apple or Google store account. Purchases from an earlier app do not automatically transfer, and Apple and Google purchases are separate. Keep any earlier purchase receipt for a support request.',
          ),
          const SizedBox(height: 16),
          Semantics(
            identifier: 'support-contact-email',
            label: 'Support email',
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: const SelectableText(AppIdentity.supportEmail),
            ),
          ),
          TextButton.icon(
            icon: const Icon(Icons.copy_outlined),
            label: const Text('Copy support email'),
            onPressed: () async {
              try {
                await Clipboard.setData(
                  const ClipboardData(text: AppIdentity.supportEmail),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Support email copied.')),
                  );
                }
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'The email could not be copied. Select the address above to copy it.',
                      ),
                    ),
                  );
                }
              }
            },
          ),
          PageHeading(
            'Support report',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const Text(
            'Preview a local report of app/OS versions and coarse operation/error counts. Generated reports exclude media, names, paths and raw logs. You can edit or remove details before choosing Save or Share. Nothing is sent automatically.',
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: widget.onSupportReport,
            child: const Text('Create support report'),
          ),
          if (widget.onSupportReport == null)
            const Text(
              'Report creation is available after saved jobs load and the current operation finishes.',
            ),
          TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const PrivacyPage()),
            ),
            child: const Text('Read privacy details'),
          ),
          const SizedBox(height: 16),
          PageHeading(
            'About this app',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          FutureBuilder<DiagnosticEnvironment>(
            future: environment,
            builder: (context, snapshot) {
              final value = snapshot.data;
              return Text(
                value == null
                    ? snapshot.hasError
                          ? 'App version unavailable.'
                          : 'Reading app version…'
                    : 'Version ${value.appVersion} · Build ${value.appBuild}',
              );
            },
          ),
          const Text('Publisher: ${AppIdentity.publisher}'),
          TextButton(
            onPressed: () => showLicensePage(
              context: context,
              applicationName: AppIdentity.name,
            ),
            child: const Text('Open-source licenses'),
          ),
          Semantics(
            label: 'Website',
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: const SelectableText(AppIdentity.website),
            ),
          ),
        ],
      ),
    ),
  );
}

class _HelpTopic extends StatelessWidget {
  const _HelpTopic(this.title, this.body);
  final String title, body;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text(title),
    childrenPadding: const EdgeInsets.only(bottom: 16),
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    children: [Text(body)],
  );
}
