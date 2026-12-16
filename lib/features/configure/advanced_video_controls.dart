import 'package:flutter/material.dart';

import '../../media/media_engine.dart';
import '../../l10n/app_strings.dart';

/// Qualified output bounds preserve source proportions and never upscale.
Future<VideoSettings?> showAdvancedVideoSettings(
  BuildContext context, {
  required VideoSettings value,
}) => showDialog<VideoSettings>(
  context: context,
  builder: (_) => _AdvancedVideoDialog(value: value),
);

class _AdvancedVideoDialog extends StatefulWidget {
  const _AdvancedVideoDialog({required this.value});
  final VideoSettings value;
  @override
  State<_AdvancedVideoDialog> createState() => _AdvancedVideoDialogState();
}

class _AdvancedVideoDialogState extends State<_AdvancedVideoDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _long, _short, _bitrate, _width, _height;
  late bool _customDimensions, _preserveAspect;
  late int _fps;
  @override
  void initState() {
    super.initState();
    _long = TextEditingController(text: '${widget.value.maxLongEdge}');
    _short = TextEditingController(text: '${widget.value.maxShortEdge}');
    _bitrate = TextEditingController(
      text: '${widget.value.videoBitrate ~/ 1000}',
    );
    _fps = widget.value.frameRate;
    final json = widget.value.toJson();
    _width = TextEditingController(text: '${json['targetWidth'] ?? ''}');
    _height = TextEditingController(text: '${json['targetHeight'] ?? ''}');
    _customDimensions = _width.text.isNotEmpty || _height.text.isNotEmpty;
    _preserveAspect = json['preserveAspectRatio'] != false;
  }

  @override
  void dispose() {
    _long.dispose();
    _short.dispose();
    _bitrate.dispose();
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  String? _dimension(String? value, int maximum) {
    final number = int.tryParse(value ?? '');
    return number == null || number < 2 || number > maximum || number.isOdd
        ? context.tr('Use an even number from 2 to {0}.', [maximum])
        : null;
  }

  String? _targetDimension(String? value, bool width) {
    if (value == null || value.trim().isEmpty) {
      if (!_preserveAspect ||
          (_width.text.trim().isEmpty && _height.text.trim().isEmpty)) {
        return _preserveAspect
            ? context.tr('Enter at least one dimension.')
            : context.tr('Both dimensions are required for stretching.');
      }
      return null;
    }
    final error = _dimension(value, 1920);
    if (error != null) return error;
    final other = int.tryParse(width ? _height.text : _width.text);
    if (other != null && other > 1080 && int.parse(value) > 1080) {
      return context.tr('At least one dimension must be 1080 px or less.');
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.tr('Advanced video')),
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('Use custom dimensions')),
            value: _customDimensions,
            onChanged: (value) => setState(() => _customDimensions = value),
          ),
          if (_customDimensions) ...[
            TextFormField(
              key: const ValueKey('video-target-width'),
              controller: _width,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: context.tr('Width (px)'),
                helperText: context.tr(
                  'Leave one dimension blank to derive it.',
                ),
                helperMaxLines: 3,
              ),
              validator: (value) => _targetDimension(value, true),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const ValueKey('video-target-height'),
              controller: _height,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: context.tr('Height (px)')),
              validator: (value) => _targetDimension(value, false),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('Preserve aspect ratio')),
              value: _preserveAspect,
              onChanged: (value) => setState(() => _preserveAspect = value),
            ),
            Text(
              _preserveAspect
                  ? context.tr(
                      'Fit inside these dimensions, preserving proportions. No upscaling.',
                    )
                  : context.tr(
                      'The video will stretch to both exact dimensions. Both must fit the source.',
                    ),
            ),
            const SizedBox(height: 16),
          ] else ...[
            Text(context.tr('Custom resolution bounds')),
            const SizedBox(height: 8),
            Text(
              context.tr(
                'Original proportions are preserved. Smaller sources stay at their original size.',
              ),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const ValueKey('video-long-edge'),
              controller: _long,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: context.tr('Long edge (px)'),
              ),
              validator: (value) => _dimension(value, 1920),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const ValueKey('video-short-edge'),
              controller: _short,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: context.tr('Short edge (px)'),
              ),
              validator: (value) {
                final error = _dimension(value, 1080);
                if (error != null) return error;
                return int.parse(value!) > (int.tryParse(_long.text) ?? 0)
                    ? context.tr(
                        'The shorter edge cannot exceed the longer edge.',
                      )
                    : null;
              },
            ),
            const SizedBox(height: 16),
          ],
          DropdownButtonFormField<int>(
            isExpanded: true,
            initialValue: _fps,
            decoration: InputDecoration(labelText: context.tr('Frame rate')),
            items: [
              for (final fps in {12, 15, 24, 25, 30, _fps}.toList()..sort())
                DropdownMenuItem(
                  value: fps,
                  child: Text(context.tr('{0} fps', [fps])),
                ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _fps = value);
            },
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const ValueKey('video-bitrate'),
            controller: _bitrate,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: context.tr('Bitrate (kb/s)'),
              helperText: context.tr(
                'Higher bitrates usually create larger files.',
              ),
              helperMaxLines: 3,
            ),
            validator: (value) {
              final bitrate = int.tryParse(value ?? '');
              return bitrate == null || bitrate < 64 || bitrate > 20000
                  ? context.tr('Choose 64 to 20,000 kb/s.')
                  : null;
            },
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (!_form.currentState!.validate()) return;
          Navigator.pop(
            context,
            VideoSettings.fromJson({
              ...widget.value.toJson(),
              'advancedControls': true,
              'maxLongEdge': _customDimensions ? 1920 : int.parse(_long.text),
              'maxShortEdge': _customDimensions ? 1080 : int.parse(_short.text),
              'targetWidth': _customDimensions
                  ? int.tryParse(_width.text)
                  : null,
              'targetHeight': _customDimensions
                  ? int.tryParse(_height.text)
                  : null,
              'preserveAspectRatio': !_customDimensions || _preserveAspect,
              'frameRate': _fps,
              'videoBitrate': int.parse(_bitrate.text) * 1000,
            }),
          );
        },
        child: Text(context.tr('Apply video settings')),
      ),
    ],
  );
}
