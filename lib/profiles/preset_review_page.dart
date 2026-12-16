import 'package:flutter/material.dart';

import '../shared/media_edit_labels.dart';
import '../media/media_engine.dart';
import '../shared/media_labels.dart';
import '../shared/widgets/page_content.dart';
import 'preset_resolver.dart';
import '../l10n/app_strings.dart';

/// A resolved preset is reviewed for one specific committed input. This action
/// returns settings to its caller; conversion still requires its own Start.
class PresetReviewPage extends StatefulWidget {
  const PresetReviewPage({
    super.key,
    required this.resolution,
    required this.onApply,
  });
  final PresetResolution resolution;
  final Future<void> Function(PresetResolution) onApply;

  @override
  State<PresetReviewPage> createState() => _PresetReviewPageState();
}

class _PresetReviewPageState extends State<PresetReviewPage> {
  bool _applying = false;
  String? _error;
  PresetResolution get resolution => widget.resolution;
  Future<void> _apply() async {
    if (_applying) return;
    setState(() {
      _applying = true;
      _error = null;
    });
    try {
      await widget.onApply(resolution);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Settings could not be applied. Review the current file and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  String _audioDescription(BuildContext context) {
    final request = resolution.request!;
    final settings = request.audioSettings;
    final encoding = request.audioTarget == AudioTarget.wav
        ? context.tr('16-bit PCM')
        : '${(settings?.bitrate ?? 128000) ~/ 1000} kb/s';
    return '${request.audioTarget!.extension.toUpperCase()} · $encoding${settings?.outputSampleRate == null ? '' : ' · ${settings!.outputSampleRate} Hz'}${settings?.outputChannels == null
        ? ''
        : settings!.outputChannels == 1
        ? ' · ${context.tr('mono')}'
        : ' · ${context.tr('stereo')}'}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Review preset'))),
    body: SafeArea(
      child: PageContent(
        children: [
          Text(
            resolution.preset.displayName(AppStrings.of(context)),
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 12),
          Text(
            resolution.source.input.displayName ?? context.tr('Selected media'),
          ),
          Text(
            mediaSummary(
              resolution.source.media,
              resolution.source.input.bytes,
              context.numbers,
            ),
          ),
          const SizedBox(height: 20),
          if (!resolution.canApply) ...[
            Text(
              context.tr('These settings need another choice.'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final issue in resolution.unsupported)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(context.tr(issue)),
              ),
            const SizedBox(height: 16),
            Text(
              context.tr(
                'No settings have been applied. Choose another preset or adjust the saved settings.',
              ),
            ),
          ] else ...[
            if (resolution.video case final video?) ...[
              Text(
                context.tr('MP4 · {0} × {1} · up to {2} fps', [
                  video.width,
                  video.height,
                  video.frameRate,
                ]),
              ),
              Text(
                context.tr('Video bitrate: {0} kb/s', [
                  video.videoBitrate ~/ 1000,
                ]),
              ),
            ] else
              Text(_audioDescription(context)),
            for (final label in mediaEditLabels(
              resolution.request!.edits,
              AppStrings.of(context),
            ))
              Text(label),
            const SizedBox(height: 16),
            Text(
              context.tr(
                'Apply these settings to the selected file, then review and start its conversion. Existing jobs keep their settings.',
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _applying ? null : _apply,
              child: Text(context.tr('Use these settings')),
            ),
          ],
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Text(context.trComposed(_error!)),
            ),
          TextButton(
            onPressed: _applying ? null : () => Navigator.pop(context),
            child: Text(context.tr('Back to presets')),
          ),
        ],
      ),
    ),
  );
}
