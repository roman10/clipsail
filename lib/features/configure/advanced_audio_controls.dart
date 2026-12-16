import 'package:flutter/material.dart';

import '../../media/media_engine.dart';
import '../../l10n/app_strings.dart';

Future<AudioSettings?> showAdvancedAudioSettings(
  BuildContext context, {
  required AudioSettings value,
  MediaInfo? source,
}) => showDialog<AudioSettings>(
  context: context,
  builder: (_) => _AdvancedAudioDialog(value: value, source: source),
);

class _AdvancedAudioDialog extends StatefulWidget {
  const _AdvancedAudioDialog({required this.value, this.source});
  final AudioSettings value;
  final MediaInfo? source;
  @override
  State<_AdvancedAudioDialog> createState() => _AdvancedAudioDialogState();
}

class _AdvancedAudioDialogState extends State<_AdvancedAudioDialog> {
  late int _bitrate, _sampleRate, _channels;
  String? _notice;
  int _rateRevision = 0;
  bool get _wav => widget.value.target == AudioTarget.wav;
  int? get _rate => _sampleRate == 0
      ? widget.source?.streams
            .where((s) => s.type == 'audio')
            .firstOrNull
            ?.sampleRate
      : _sampleRate;
  int? get _count => _channels == 0
      ? widget.source?.streams
            .where((s) => s.type == 'audio')
            .firstOrNull
            ?.channels
      : _channels;
  List<int> get _bitrates {
    final rates = AudioSettings.bitrates.where((rate) {
      if (widget.value.target == AudioTarget.mp3 &&
          _rate != null &&
          _rate! <= 24000 &&
          rate > 160000) {
        return false;
      }
      if (widget.value.target == AudioTarget.m4a &&
          _rate != null &&
          _count != null &&
          rate > _rate! * _count! * 6) {
        return false;
      }
      return true;
    }).toList()..sort();
    return rates.isEmpty ? [64000] : rates;
  }

  void _normalizeBitrate() {
    if (_wav) return;
    var rateChanged = false;
    if (widget.value.target == AudioTarget.m4a &&
        _rate != null &&
        _count != null &&
        _count! > 0 &&
        _rate! * _count! * 6 < 64000) {
      _sampleRate = 16000;
      _rateRevision++;
      rateChanged = true;
    }
    if (_bitrates.contains(_bitrate) && !rateChanged) return;
    if (!_bitrates.contains(_bitrate)) {
      _bitrate = _bitrates.contains(128000) ? 128000 : _bitrates.last;
    }
    _notice = widget.value.target == AudioTarget.mp3
        ? 'Bitrate reset to ${_bitrate ~/ 1000} kb/s for this MP3 sample rate.'
        : 'AAC settings reset to ${_bitrate ~/ 1000} kb/s${rateChanged ? ' and 16 kHz' : ''} for compatible audio.';
  }

  @override
  void initState() {
    super.initState();
    _bitrate = widget.value.bitrate ?? 128000;
    _sampleRate = widget.value.sampleRate ?? 0;
    _channels = widget.value.channels ?? 0;
    _normalizeBitrate();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.tr('Advanced audio')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_wav)
          Text(
            context.tr(
              'WAV uses 16-bit PCM without lossy compression. Files can be much larger than MP3 or M4A.',
            ),
          ),
        if (!_wav) ...[
          DropdownButtonFormField<int>(
            isExpanded: true,
            key: ValueKey('audio-bitrate-$_sampleRate-$_channels'),
            initialValue: _bitrate,
            decoration: InputDecoration(labelText: context.tr('Audio bitrate')),
            items: [
              for (final bitrate in _bitrates)
                DropdownMenuItem(
                  value: bitrate,
                  child: Text(context.tr('{0} kb/s', [bitrate ~/ 1000])),
                ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _bitrate = value);
            },
          ),
          const SizedBox(height: 16),
        ],
        Text(
          _wav
              ? context.tr('Automatic uses 48 kHz stereo.')
              : context.tr('Automatic follows the source where supported.'),
        ),
        const SizedBox(height: 12),
        KeyedSubtree(
          key: const ValueKey('audio-sample-rate'),
          child: DropdownButtonFormField<int>(
            isExpanded: true,
            key: ValueKey(_rateRevision),
            initialValue: _sampleRate,
            decoration: InputDecoration(labelText: context.tr('Sample rate')),
            items: [
              DropdownMenuItem(value: 0, child: Text(context.tr('Automatic'))),
              for (final rate in [16000, 22050, 24000, 32000, 44100, 48000])
                DropdownMenuItem(
                  value: rate,
                  child: Text(
                    context.tr('{0} kHz', [
                      context.numbers.decimal('${rate / 1000}'),
                    ]),
                  ),
                ),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                _sampleRate = value;
                _notice = null;
                _normalizeBitrate();
              });
            },
          ),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<int>(
          isExpanded: true,
          key: const ValueKey('audio-channels'),
          initialValue: _channels,
          decoration: InputDecoration(labelText: context.tr('Channels')),
          items: [
            DropdownMenuItem(value: 0, child: Text(context.tr('Automatic'))),
            DropdownMenuItem(value: 1, child: Text(context.tr('Mono'))),
            DropdownMenuItem(value: 2, child: Text(context.tr('Stereo'))),
          ],
          onChanged: (value) {
            if (value != null) {
              setState(() {
                _channels = value;
                _notice = null;
                _normalizeBitrate();
              });
            }
          },
        ),
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Semantics(
              liveRegion: true,
              child: Text(context.trComposed(_notice!)),
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () {
          final settings = AudioSettings(
            target: widget.value.target,
            bitrate: _wav ? null : _bitrate,
            sampleRate: _sampleRate == 0 ? null : _sampleRate,
            channels: _channels == 0 ? null : _channels,
            edits: widget.value.edits,
          );
          try {
            if (widget.source != null) {
              settings.validateFor(widget.source!);
            } else {
              settings.validate();
            }
            Navigator.pop(context, settings);
          } on MediaFailure {
            setState(
              () => _notice = 'These choices are incompatible. Choose a lower bitrate, a higher sample rate, or stereo.',
            );
          }
        },
        child: Text(context.tr('Apply audio settings')),
      ),
    ],
  );
}
