import 'package:flutter/material.dart';

import '../../media/media_engine.dart';
import '../../shared/native_ui_ids.dart';
import '../../l10n/app_strings.dart';
import 'trim_timeline.dart';

/// Edits stay local to setup until the exact reviewed request is started.
class MediaEditControls extends StatelessWidget {
  const MediaEditControls({
    super.key,
    required this.duration,
    required this.value,
    required this.onChanged,
    this.inputAttempt,
    this.audioOnly = false,
    this.hasAudio = true,
    this.showMute = true,
    this.showTrim = true,
  });

  final String? inputAttempt;
  final Duration duration;
  final MediaEdits value;
  final ValueChanged<MediaEdits>? onChanged;
  final bool audioOnly;
  final bool hasAudio;
  final bool showMute;

  /// False when the trim strip lives elsewhere, for example in [MediaPreview]
  /// next to the playhead. Rotate, flip, mute and Reset edits remain.
  final bool showTrim;

  Widget _identified(String action, Widget control) => inputAttempt == null
      ? control
      : control.nativeUiId(NativeUiIds.inputEdit(inputAttempt!, action));

  MediaEdits _copy({
    int? turns,
    bool? horizontal,
    bool? vertical,
    bool? mute,
  }) => MediaEdits(
    trimStart: value.trimStart,
    trimEnd: value.trimEnd,
    quarterTurns: turns ?? value.quarterTurns,
    flipHorizontal: horizontal ?? value.flipHorizontal,
    flipVertical: vertical ?? value.flipVertical,
    mute: mute ?? value.mute,
  );

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTrim)
          TrimTimeline(
            duration: duration,
            value: value,
            onChanged: onChanged,
            inputAttempt: inputAttempt,
          ),
        if (!audioOnly) ...[
          if (showTrim) const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _identified(
                'rotate',
                ActionChip(
                  avatar: const Icon(Icons.rotate_right),
                  label: Text(
                    value.quarterTurns == 0
                        ? context.tr('Rotate')
                        : context.tr('Rotate · {0}°', [
                            value.quarterTurns * 90,
                          ]),
                  ),
                  onPressed: !enabled
                      ? null
                      : () => onChanged!(
                          _copy(turns: (value.quarterTurns + 1) % 4),
                        ),
                ),
              ),
              _identified(
                'flip-horizontal',
                FilterChip(
                  avatar: const Icon(Icons.flip),
                  label: Text(context.tr('Flip horizontal')),
                  selected: value.flipHorizontal,
                  onSelected: !enabled
                      ? null
                      : (selected) => onChanged!(_copy(horizontal: selected)),
                ),
              ),
              _identified(
                'flip-vertical',
                FilterChip(
                  avatar: const Icon(Icons.flip),
                  label: Text(context.tr('Flip vertical')),
                  selected: value.flipVertical,
                  onSelected: !enabled
                      ? null
                      : (selected) => onChanged!(_copy(vertical: selected)),
                ),
              ),
              if (showMute)
                _identified(
                  'mute',
                  FilterChip(
                    avatar: const Icon(Icons.volume_off_outlined),
                    label: Text(context.tr('No sound')),
                    selected: value.mute,
                    onSelected: !enabled || !hasAudio
                        ? null
                        : (selected) => onChanged!(_copy(mute: selected)),
                  ),
                ),
            ],
          ),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _identified(
            'reset',
            TextButton(
              onPressed: !enabled || value.isIdentity
                  ? null
                  : () => onChanged!(const MediaEdits()),
              child: Text(context.tr('Reset edits')),
            ),
          ),
        ),
      ],
    );
  }
}
