import 'package:flutter/material.dart';

import '../../media/media_engine.dart';
import '../../shared/media_edit_labels.dart';
import '../../shared/native_ui_ids.dart';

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
  });

  final String? inputAttempt;
  final Duration duration;
  final MediaEdits value;
  final ValueChanged<MediaEdits>? onChanged;
  final bool audioOnly;
  final bool hasAudio;
  final bool showMute;

  Widget _identified(String action, Widget control) => inputAttempt == null
      ? control
      : control.nativeUiId(NativeUiIds.inputEdit(inputAttempt!, action));

  MediaEdits _copy({
    Duration? start,
    Duration? end,
    int? turns,
    bool? horizontal,
    bool? vertical,
    bool? mute,
  }) => MediaEdits(
    trimStart: start ?? value.trimStart,
    trimEnd: end ?? value.trimEnd,
    quarterTurns: turns ?? value.quarterTurns,
    flipHorizontal: horizontal ?? value.flipHorizontal,
    flipVertical: vertical ?? value.flipVertical,
    mute: mute ?? value.mute,
  );

  @override
  Widget build(BuildContext context) {
    final end = value.trimEnd ?? duration;
    final enabled = onChanged != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Trim', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          '${editTime(value.trimStart)} – ${editTime(end)} · '
          '${editTime(end - value.trimStart)} kept',
        ),
        if (duration.inMicroseconds > 0)
          RangeSlider(
            key: const ValueKey('trim-range'),
            min: 0,
            max: duration.inMicroseconds.toDouble(),
            values: RangeValues(
              value.trimStart.inMicroseconds.toDouble(),
              end.inMicroseconds.toDouble(),
            ),
            labels: RangeLabels(editTime(value.trimStart), editTime(end)),
            semanticFormatterCallback: (value) =>
                editTime(Duration(microseconds: value.round())),
            onChanged: !enabled
                ? null
                : (range) {
                    final start = Duration(microseconds: range.start.round());
                    final end = Duration(microseconds: range.end.round());
                    if (start < end) onChanged!(_copy(start: start, end: end));
                  },
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _identified(
              'trim-start',
              OutlinedButton(
                key: const ValueKey('trim-start'),
                onPressed: !enabled ? null : () => _chooseTime(context, true),
                child: Text('Start ${editTime(value.trimStart)}'),
              ),
            ),
            _identified(
              'trim-end',
              OutlinedButton(
                key: const ValueKey('trim-end'),
                onPressed: !enabled ? null : () => _chooseTime(context, false),
                child: Text('End ${editTime(end)}'),
              ),
            ),
          ],
        ),
        if (!audioOnly) ...[
          const SizedBox(height: 12),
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
                        ? 'Rotate'
                        : 'Rotate · ${value.quarterTurns * 90}°',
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
                  label: const Text('Flip horizontal'),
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
                  label: const Text('Flip vertical'),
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
                    label: const Text('No sound'),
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
              child: const Text('Reset edits'),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _chooseTime(BuildContext context, bool start) async {
    final current = start ? value.trimStart : value.trimEnd ?? duration;
    final controller = TextEditingController(
      // Slider and source endpoints can contain fractional milliseconds. Keep
      // their exact value when reopening the dialog, including the file end.
      text: mediaTimestamp(current),
    );
    final selected = await showDialog<Duration>(
      context: context,
      builder: (context) => _TrimTimeDialog(
        controller: controller,
        start: start,
        minimum: start ? Duration.zero : value.trimStart,
        maximum: start ? value.trimEnd ?? duration : duration,
      ),
    );
    // The dialog's field can still be mounted during its exit animation.
    // Let its owning State dispose the controller after the route is removed.
    if (selected != null && onChanged != null) {
      onChanged!(
        _copy(start: start ? selected : null, end: start ? null : selected),
      );
    }
  }
}

class _TrimTimeDialog extends StatefulWidget {
  const _TrimTimeDialog({
    required this.controller,
    required this.start,
    required this.minimum,
    required this.maximum,
  });
  final TextEditingController controller;
  final bool start;
  final Duration minimum;
  final Duration maximum;
  @override
  State<_TrimTimeDialog> createState() => _TrimTimeDialogState();
}

class _TrimTimeDialogState extends State<_TrimTimeDialog> {
  String? error;
  bool _dismissed = false;

  bool get _ownsDialog =>
      mounted && !_dismissed && ModalRoute.of(context)?.isCurrent == true;

  void _dismiss([Duration? selected]) {
    if (!_ownsDialog) return;
    _dismissed = true;
    Navigator.pop(context, selected);
  }

  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.start ? 'Trim start' : 'Trim end'),
    content: TextField(
      controller: widget.controller,
      autofocus: true,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: 'Seconds',
        helperText: 'Use decimals for a precise position.',
        errorText: error,
      ),
      onSubmitted: (_) => _apply(),
    ),
    actions: [
      TextButton(onPressed: _dismiss, child: const Text('Cancel')),
      FilledButton(onPressed: _apply, child: const Text('Apply')),
    ],
  );
  void _apply() {
    if (!_ownsDialog) return;
    final seconds = double.tryParse(widget.controller.text.trim());
    final micros =
        seconds == null ||
            !seconds.isFinite ||
            seconds < 0 ||
            seconds >
                widget.maximum.inMicroseconds / Duration.microsecondsPerSecond
        ? null
        : (seconds * Duration.microsecondsPerSecond).round();
    final candidate = micros == null ? null : Duration(microseconds: micros);
    final valid =
        candidate != null &&
        (widget.start
            ? candidate >= widget.minimum && candidate < widget.maximum
            : candidate > widget.minimum && candidate <= widget.maximum);
    if (!valid) {
      setState(
        () => error = widget.start
            ? 'Start must be before the end and at least zero.'
            : 'End must be after the start and within the file.',
      );
      return;
    }
    _dismiss(candidate);
  }
}
