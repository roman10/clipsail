import 'package:flutter/material.dart';

import '../shared/media_edit_labels.dart';
import '../media/media_engine.dart';
import '../shared/media_labels.dart';
import '../shared/widgets/page_content.dart';
import 'preset_resolver.dart';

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

  String _audioDescription() {
    final request = resolution.request!;
    final settings = request.audioSettings;
    final encoding = request.audioTarget == AudioTarget.wav
        ? '16-bit PCM'
        : '${(settings?.bitrate ?? 128000) ~/ 1000} kb/s';
    return '${request.audioTarget!.extension.toUpperCase()} · $encoding${settings?.outputSampleRate == null ? '' : ' · ${settings!.outputSampleRate} Hz'}${settings?.outputChannels == null
        ? ''
        : settings!.outputChannels == 1
        ? ' · mono'
        : ' · stereo'}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Review preset')),
    body: SafeArea(
      child: PageContent(
        children: [
          Text(
            resolution.preset.name,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 12),
          Text(resolution.source.input.displayName ?? 'Selected media'),
          Text(
            mediaSummary(
              resolution.source.media,
              resolution.source.input.bytes,
            ),
          ),
          const SizedBox(height: 20),
          if (!resolution.canApply) ...[
            Text(
              'These settings need another choice.',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final issue in resolution.unsupported)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(issue),
              ),
            const SizedBox(height: 16),
            const Text(
              'No settings have been applied. Choose another preset or adjust the saved settings.',
            ),
          ] else ...[
            if (resolution.video case final video?) ...[
              Text(
                'MP4 · ${video.width} × ${video.height} · up to ${video.frameRate} fps',
              ),
              Text('Video bitrate: ${video.videoBitrate ~/ 1000} kb/s'),
            ] else
              Text(_audioDescription()),
            for (final label in mediaEditLabels(resolution.request!.edits))
              Text(label),
            const SizedBox(height: 16),
            const Text(
              'Apply these settings to the selected file, then review and start its conversion. Existing jobs keep their settings.',
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _applying ? null : _apply,
              child: const Text('Use these settings'),
            ),
          ],
          if (_error != null) Semantics(liveRegion: true, child: Text(_error!)),
          TextButton(
            onPressed: _applying ? null : () => Navigator.pop(context),
            child: const Text('Back to presets'),
          ),
        ],
      ),
    ),
  );
}
