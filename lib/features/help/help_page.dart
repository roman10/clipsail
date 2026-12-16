import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/settings_group.dart';

class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Help topics'))),
    body: SafeArea(
      child: PageContent(
        children: [
          SettingsGroupHeading(context.tr('Compatibility & conversion')),
          SettingsGroup(
            child: Column(
              children: [
                _HelpTopic(
                  context.tr('Supported devices'),
                  context.tr(
                    'ClipSail requires Android 13 or later, or iOS 17 or later. Supported media and device resources still determine whether a conversion can run. Follow the processing screen’s guidance when leaving the app.',
                  ),
                ),
                _HelpTopic(
                  context.tr('File and duration limits'),
                  context.tr(
                    'Choose one file up to 500 MB (500,000,000 bytes) and 10 minutes. Video supports H.264, HEVC, VP8, VP9, MPEG-4 and MJPEG, up to 4096×2160 (4K) and 60 fps. Converted video is always at most 1080p and 30 fps, so larger or faster recordings are scaled down. Higher resolution, higher frame rates and unknown video profiles are rejected for video conversion, with a message naming the limit. These video limits do not apply to audio extraction: an 8K or 120 fps video can still be converted to MP3 or M4A. Size, duration and protection limits apply to every job, including when restarting.',
                  ),
                ),
                _HelpTopic(
                  context.tr('Supported media'),
                  context.tr(
                    'Video: MP4, MOV, MKV, WebM and AVI with supported H.264, HEVC, VP8, VP9, MPEG-4 or MJPEG video. Audio: MP3, M4A/AAC, WAV/PCM, FLAC and OGG/Opus (Vorbis or Opus, including .oga and .opus). Outputs: MP4 with H.264 and AAC (or no audio), MP3, M4A, or WAV with Pro. Files import, Share to ClipSail and Open With accept these media formats on Android and iOS; Photos picks videos only. Some providers label media as generic files; choosing a file does not guarantee it can be converted. Native preview may be unavailable even when conversion works. Video output is opaque; transparency, subtitles, attachments and extra audio tracks are not preserved. The first video and first audio track are used. HDR video (HDR10, HLG, and Dolby Vision from iPhone and most Android phones) is converted to standard dynamic range (SDR), so bright highlights and colors may look slightly different from the original. Dolby Vision without a standard HDR base layer (such as profile 5) is not supported. The app checks actual streams before Start; a matching file extension alone is not enough. Protected media and unsupported video profiles are rejected for video conversion. Audio extraction needs an audio track.',
                  ),
                ),
                _HelpTopic(
                  context.tr('Quality levels'),
                  context.tr(
                    'Choose Smaller, Balanced or Higher quality. Lower quality trades detail for a smaller file; smaller output is not guaranteed for every source. Estimates are approximate, not maximum file sizes. Custom target sizes are not available in this release. Earlier results remain available.',
                  ),
                ),
                _HelpTopic(
                  context.tr('Choosing from Files or Photos'),
                  context.tr(
                    'Choose a file and wait for its private copy to finish. Pro also supports multiple-item imports, with a separate result for each file. A cloud item may need a network connection or provider sign-in before it is available. If access is lost, the provider is unavailable or the copy changes, select the original again. Canceling selection keeps your earlier selection and results.',
                  ),
                ),
              ],
            ),
          ),
          SettingsGroupHeading(context.tr('Results & troubleshooting')),
          SettingsGroup(
            child: Column(
              children: [
                _HelpTopic(
                  context.tr('Where did my result go?'),
                  context.tr(
                    'Completed results first live in this app. Open Library to find them. Save to Files creates a separate copy in the folder you select. Video can also be saved to Photos/Gallery when available; audio uses Files. Canceling or failing a save keeps the app result, so you can save it again without converting again.',
                  ),
                ),
                _HelpTopic(
                  context.tr('Share, Open and uncertain saves'),
                  context.tr(
                    'Share opens the system sheet; it does not prove that a recipient received or saved the file. Open asks a compatible app to play the result. If a save outcome is uncertain, check the chosen destination or use Check saved copy before saving another copy. A check reads the earlier copy without repairing, replacing or deleting it. A missing viewer can be handled by saving the file and choosing a compatible player.',
                  ),
                ),
                _HelpTopic(
                  context.tr('Interrupted conversions and storage'),
                  context.tr(
                    'Follow the processing screen’s guidance. Some systems allow processing after you leave; others require keeping the app open. System limits can still stop work. Nothing restarts automatically. You can explicitly restart from the beginning while the retained input is available. Input copies are eligible for expiry after seven days; their retry screen shows the deadline. After expiry, select the original again. Keep enough device space for the input, output and temporary work.',
                  ),
                ),
                _HelpTopic(
                  context.tr('Clearing space without losing originals'),
                  context.tr(
                    'Settings → App storage shows private usage and reviewed cleanup. Unused temporary work expires after 24 hours; active work, current selections and uncertain-save dependencies are protected. Removing a Library entry only hides it. Delete app result in Library removes only that app-owned output, leaving originals and external saved copies unchanged. Keep an external copy before uninstalling.',
                  ),
                ),
                _HelpTopic(
                  context.tr('Earlier apps and purchases'),
                  context.tr(
                    'ClipSail is a separate app with a useful free core and no ads or daily conversion quota. When Pro purchases are available, restore this app’s purchases through the same Apple or Google store account. Purchases from an earlier app do not automatically transfer, and Apple and Google purchases are separate. Keep any earlier purchase receipt for a support request.',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// One disclosure row. Unlike [ExpansionTile], which on Android adds a second
/// live-region node labelled only "Collapsed"/"Expanded", this exposes a single
/// focusable node: the title with its expanded state and tap action.
class _HelpTopic extends StatefulWidget {
  const _HelpTopic(this.title, this.body);
  final String title, body;

  @override
  State<_HelpTopic> createState() => _HelpTopicState();
}

class _HelpTopicState extends State<_HelpTopic> {
  var _expanded = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        expanded: _expanded,
        // Flutter's Android bridge does not surface the expanded flag to
        // TalkBack, so speak the state as a hint there (Material's
        // collapsedHint/expandedHint read "Expanded"/"Collapsed"). iOS maps it natively.
        hint: Theme.of(context).platform == TargetPlatform.android
            ? (_expanded
                  ? MaterialLocalizations.of(context).collapsedHint
                  : MaterialLocalizations.of(context).expandedHint)
            : null,
        child: ListTile(
          title: Text(widget.title),
          trailing: ExcludeSemantics(
            child: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
          ),
          onTap: () => setState(() => _expanded = !_expanded),
        ),
      ),
      if (_expanded)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: SizedBox(width: double.infinity, child: Text(widget.body)),
        ),
    ],
  );
}
