import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_strings.dart';
import '../../media/media_engine.dart';
import '../../shared/media_edit_labels.dart';
import '../../shared/native_ui_ids.dart';

/// One timeline for a source: thumbnails (or a waveform-style or plain track),
/// two trim handles and the playhead on the same strip, then one line with the
/// tappable start time, the kept length and the tappable end time.
///
/// Times are shown in whole seconds. The precise dialog opened from either
/// time keeps the exact stored value.
class TrimTimeline extends StatelessWidget {
  const TrimTimeline({
    super.key,
    required this.duration,
    required this.value,
    required this.onChanged,
    this.inputAttempt,
    this.frames = const [],
    this.waveform = false,
    this.position,
    this.onSeek,
    this.trimmable = true,
  });

  final Duration duration;
  final MediaEdits value;

  /// Null disables trimming, for example while a conversion is starting.
  final ValueChanged<MediaEdits>? onChanged;
  final String? inputAttempt;
  final List<Uint8List> frames;

  /// Draw a stylized (not decoded) waveform instead of a plain track.
  final bool waveform;

  /// The playhead. Null hides it, for example before the player is ready.
  final Duration? position;
  final ValueChanged<Duration>? onSeek;

  /// False shows only the strip with the playhead: no handles or times.
  final bool trimmable;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (duration > Duration.zero)
        TrimStrip(
          key: trimmable ? const ValueKey('trim-range') : null,
          duration: duration,
          value: value,
          onChanged: trimmable ? onChanged : null,
          showHandles: trimmable,
          frames: frames,
          waveform: waveform,
          position: position,
          onSeek: onSeek,
          inputAttempt: inputAttempt,
        ),
      if (trimmable)
        TrimTimes(
          duration: duration,
          value: value,
          onChanged: onChanged,
          inputAttempt: inputAttempt,
        ),
    ],
  );
}

MediaEdits _withTrim(MediaEdits value, {Duration? start, Duration? end}) =>
    MediaEdits(
      trimStart: start ?? value.trimStart,
      trimEnd: end ?? value.trimEnd,
      quarterTurns: value.quarterTurns,
      flipHorizontal: value.flipHorizontal,
      flipVertical: value.flipVertical,
      mute: value.mute,
    );

/// Start time · kept length · end time. Each time is a button that opens the
/// precise dialog and carries the existing native trim-start/trim-end id.
class TrimTimes extends StatelessWidget {
  const TrimTimes({
    super.key,
    required this.duration,
    required this.value,
    required this.onChanged,
    this.inputAttempt,
  });
  final Duration duration;
  final MediaEdits value;
  final ValueChanged<MediaEdits>? onChanged;
  final String? inputAttempt;

  Widget _identified(String action, Widget control) => inputAttempt == null
      ? control
      : control.nativeUiId(NativeUiIds.inputEdit(inputAttempt!, action));

  Widget _time(BuildContext context, bool start) {
    final time = shortTime(start ? value.trimStart : value.trimEnd ?? duration);
    return _identified(
      start ? 'trim-start' : 'trim-end',
      TextButton(
        key: ValueKey(start ? 'trim-start' : 'trim-end'),
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        onPressed: onChanged == null
            ? null
            : () => chooseTrimTime(
                context,
                start: start,
                value: value,
                duration: duration,
                onChanged: onChanged!,
              ),
        child: Text(
          time,
          semanticsLabel: start
              ? context.tr('Trim start, {0}', [time])
              : context.tr('Trim end, {0}', [time]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final end = value.trimEnd ?? duration;
    var kept = end - value.trimStart;
    // A positive sub-second range never reads as nothing kept.
    if (kept > Duration.zero && kept < const Duration(seconds: 1)) {
      kept = const Duration(seconds: 1);
    }
    final theme = Theme.of(context);
    // One line normally; at large text sizes the three parts stack.
    return OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      overflowAlignment: OverflowBarAlignment.center,
      children: [
        _time(context, true),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Semantics(
            container: true,
            child: Text(
              context.tr('{0} kept', [shortTime(kept)]),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        _time(context, false),
      ],
    );
  }
}

/// Opens the precise trim dialog. The field starts with the exact stored value
/// (see [mediaTimestamp]) so Apply without typing never rounds it.
Future<void> chooseTrimTime(
  BuildContext context, {
  required bool start,
  required MediaEdits value,
  required Duration duration,
  required ValueChanged<MediaEdits> onChanged,
}) async {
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
  if (selected != null) {
    onChanged(
      _withTrim(
        value,
        start: start ? selected : null,
        end: start ? null : selected,
      ),
    );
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
    title: Text(
      widget.start ? context.tr('Trim start') : context.tr('Trim end'),
    ),
    content: TextField(
      controller: widget.controller,
      autofocus: true,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: context.tr('Seconds'),
        helperText: context.tr('Use decimals for a precise position.'),
        helperMaxLines: 3,
        errorText: error,
        errorMaxLines: 3,
      ),
      onSubmitted: (_) => _apply(),
    ),
    actions: [
      TextButton(onPressed: _dismiss, child: Text(context.tr('Cancel'))),
      FilledButton(onPressed: _apply, child: Text(context.tr('Apply'))),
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
            ? context.tr('Start must be before the end and at least zero.')
            : context.tr('End must be after the start and within the file.'),
      );
      return;
    }
    _dismiss(candidate);
  }
}

enum _DragTarget { start, end, playhead }

/// The strip itself. Dragging near a handle moves it; dragging or tapping
/// elsewhere moves the playhead. Each handle and the playhead is a separate
/// focusable semantic slider with increase/decrease actions, a formatted time
/// value and a 48 dp target. Drags keep microsecond values exactly as the
/// previous range slider did; nothing is snapped to whole seconds.
class TrimStrip extends StatefulWidget {
  const TrimStrip({
    super.key,
    required this.duration,
    required this.value,
    required this.onChanged,
    this.showHandles = true,
    this.frames = const [],
    this.waveform = false,
    this.position,
    this.onSeek,
    this.inputAttempt,
  });
  final Duration duration;
  final MediaEdits value;
  final ValueChanged<MediaEdits>? onChanged;

  /// Receipt attempt for native IDs on the strip, both handles and the
  /// playhead. Null publishes none.
  final String? inputAttempt;
  final bool showHandles;
  final List<Uint8List> frames;
  final bool waveform;
  final Duration? position;
  final ValueChanged<Duration>? onSeek;

  static const height = 48.0;
  static const inset = 16.0;
  static const handleWidth = 12.0;

  @override
  State<TrimStrip> createState() => _TrimStripState();
}

class _TrimStripState extends State<TrimStrip> {
  Rect _track = Rect.zero;
  _DragTarget? _drag;

  int get _total => widget.duration.inMicroseconds;
  Duration get _start => widget.value.trimStart;
  Duration get _end => widget.value.trimEnd ?? widget.duration;

  /// Keyboard and assistive-technology step.
  Duration get _step {
    if (widget.duration >= const Duration(seconds: 10)) {
      return const Duration(seconds: 1);
    }
    return Duration(microseconds: math.max(1, _total ~/ 10));
  }

  double _x(Duration value) =>
      _track.left +
      _track.width * (value.inMicroseconds / _total).clamp(0.0, 1.0);

  Duration _at(double x) => Duration(
    microseconds: (((x - _track.left) / _track.width).clamp(0.0, 1.0) * _total)
        .round(),
  );

  bool get _trimming => widget.showHandles && widget.onChanged != null;
  bool get _seeking => widget.onSeek != null && widget.position != null;

  String? _id(String edit) => widget.inputAttempt == null
      ? null
      : NativeUiIds.inputEdit(widget.inputAttempt!, edit);

  void _setStart(Duration start) {
    final latest = _end.inMicroseconds - 1;
    final micros = math.min(math.max(0, start.inMicroseconds), latest);
    if (micros == _start.inMicroseconds || micros >= _end.inMicroseconds) {
      return;
    }
    widget.onChanged?.call(
      _withTrim(widget.value, start: Duration(microseconds: micros)),
    );
  }

  void _setEnd(Duration end) {
    final micros = math.max(
      math.min(end.inMicroseconds, _total),
      _start.inMicroseconds + 1,
    );
    if (micros == _end.inMicroseconds || micros > _total) {
      return;
    }
    widget.onChanged?.call(
      _withTrim(widget.value, end: Duration(microseconds: micros)),
    );
  }

  void _seek(Duration at) {
    final clamped = at < _start ? _start : (at > _end ? _end : at);
    widget.onSeek?.call(clamped);
  }

  void _dragStart(DragStartDetails details) {
    final x = details.localPosition.dx;
    _drag = null;
    if (_trimming) {
      final toStart = (x - _x(_start)).abs();
      final toEnd = (x - _x(_end)).abs();
      if (math.min(toStart, toEnd) <= 24) {
        _drag = toStart < toEnd || (toStart == toEnd && x <= _x(_start))
            ? _DragTarget.start
            : _DragTarget.end;
        return;
      }
    }
    if (_seeking) {
      _drag = _DragTarget.playhead;
      _seek(_at(x));
    }
  }

  void _dragUpdate(DragUpdateDetails details) {
    final at = _at(details.localPosition.dx);
    switch (_drag) {
      case _DragTarget.start:
        if (_trimming) _setStart(at);
      case _DragTarget.end:
        if (_trimming) _setEnd(at);
      case _DragTarget.playhead:
        if (_seeking) _seek(at);
      case null:
        break;
    }
  }

  Widget _background(ColorScheme scheme) {
    if (widget.frames.isNotEmpty) {
      return Row(
        children: [
          for (var i = 0; i < widget.frames.length; i++)
            Expanded(
              child: Image.memory(
                widget.frames[i],
                key: ValueKey('preview-frame-$i'),
                height: TrimStrip.height,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                excludeFromSemantics: true,
              ),
            ),
        ],
      );
    }
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: widget.waveform
          ? CustomPaint(
              painter: _WaveformPainter(scheme.primary.withValues(alpha: .55)),
            )
          : const SizedBox.expand(),
    );
  }

  Widget _target({
    required Duration value,
    required String label,
    required bool enabled,
    required Duration minimum,
    required Duration maximum,
    required ValueChanged<Duration> onSet,
    required double width,
    required String? identifier,
  }) {
    final x = _x(value);
    Duration bounded(Duration next) =>
        next < minimum ? minimum : (next > maximum ? maximum : next);
    final increased = bounded(value + _step);
    final decreased = bounded(value - _step);
    return Positioned(
      left: (x - 24).clamp(0.0, math.max(0.0, width - 48)),
      top: 0,
      width: 48,
      height: TrimStrip.height,
      child: _SliderTarget(
        identifier: identifier,
        label: label,
        value: shortTime(value),
        increasedValue: shortTime(increased),
        decreasedValue: shortTime(decreased),
        onIncrease: enabled && increased != value
            ? () => onSet(increased)
            : null,
        onDecrease: enabled && decreased != value
            ? () => onSet(decreased)
            : null,
        enabled: enabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // The strip is a container of the handle and playhead sliders, never a
    // merged node: each child keeps its own identifier and actions.
    final identifier = _id('trim-strip');
    return Semantics(
      container: identifier != null,
      explicitChildNodes: identifier != null,
      identifier: identifier,
      child: _strip(scheme),
    );
  }

  Widget _strip(ColorScheme scheme) {
    return SizedBox(
      height: TrimStrip.height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          _track = Rect.fromLTWH(
            TrimStrip.inset,
            0,
            math.max(1, width - TrimStrip.inset * 2),
            TrimStrip.height,
          );
          final startX = _x(_start);
          final endX = _x(_end);
          final position = widget.position;
          final dim = widget.frames.isNotEmpty
              ? Colors.black.withValues(alpha: .55)
              : scheme.surface.withValues(alpha: .7);
          const radius = Radius.circular(8);
          final active = _trimming || _seeking;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            // Pick the handle under the finger, not where the slop ended.
            dragStartBehavior: DragStartBehavior.down,
            // Each handle and the playhead publishes its own slider node.
            excludeFromSemantics: true,
            onTapUp: _seeking
                ? (details) => _seek(_at(details.localPosition.dx))
                : null,
            onHorizontalDragStart: active ? _dragStart : null,
            onHorizontalDragUpdate: active ? _dragUpdate : null,
            onHorizontalDragEnd: active ? (_) => _drag = null : null,
            onHorizontalDragCancel: active ? () => _drag = null : null,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fromRect(
                  rect: _track,
                  child: ClipRRect(
                    borderRadius: const BorderRadius.all(radius),
                    child: _background(scheme),
                  ),
                ),
                if (startX > _track.left)
                  Positioned(
                    left: _track.left,
                    width: startX - _track.left,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: dim,
                          borderRadius: const BorderRadius.horizontal(
                            left: radius,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (endX < _track.right)
                  Positioned(
                    left: endX,
                    width: _track.right - endX,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: dim,
                          borderRadius: const BorderRadius.horizontal(
                            right: radius,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (widget.showHandles) ...[
                  Positioned(
                    left: startX,
                    width: math.max(0, endX - startX),
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.symmetric(
                            horizontal: BorderSide(
                              color: scheme.primary,
                              width: 3,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  for (final start in [true, false])
                    Positioned(
                      left: start ? startX - TrimStrip.handleWidth : endX,
                      width: TrimStrip.handleWidth,
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        child: _Handle(
                          color: widget.onChanged == null
                              ? scheme.onSurface.withValues(alpha: .38)
                              : scheme.primary,
                          grip: scheme.onPrimary,
                          start: start,
                        ),
                      ),
                    ),
                ],
                if (position != null)
                  Positioned(
                    left: _x(position) - 1.5,
                    width: 3,
                    top: 2,
                    bottom: 2,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(2),
                          border: Border.all(color: scheme.primary, width: .5),
                        ),
                      ),
                    ),
                  ),
                if (widget.showHandles)
                  _target(
                    value: _start,
                    label: context.tr('Trim start'),
                    enabled: _trimming,
                    minimum: Duration.zero,
                    maximum: _end - const Duration(microseconds: 1),
                    onSet: _setStart,
                    width: width,
                    identifier: _id('trim-start-handle'),
                  ),
                if (position != null && widget.onSeek != null)
                  _target(
                    value: position,
                    label: context.tr('Playback position'),
                    enabled: true,
                    minimum: _start,
                    maximum: _end,
                    onSet: _seek,
                    width: width,
                    identifier: _id('playhead'),
                  ),
                if (widget.showHandles)
                  _target(
                    value: _end,
                    label: context.tr('Trim end'),
                    enabled: _trimming,
                    minimum: _start + const Duration(microseconds: 1),
                    maximum: widget.duration,
                    onSet: _setEnd,
                    width: width,
                    identifier: _id('trim-end-handle'),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Handle extends StatelessWidget {
  const _Handle({required this.color, required this.grip, required this.start});
  final Color color, grip;
  final bool start;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.horizontal(
        left: start ? const Radius.circular(8) : Radius.zero,
        right: start ? Radius.zero : const Radius.circular(8),
      ),
    ),
    child: Center(
      child: SizedBox(
        width: 3,
        height: 18,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: grip,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    ),
  );
}

class _IncreaseIntent extends Intent {
  const _IncreaseIntent();
}

class _DecreaseIntent extends Intent {
  const _DecreaseIntent();
}

/// A transparent 48 dp target: one semantic slider that keyboard users can
/// focus and move with the arrow keys.
class _SliderTarget extends StatefulWidget {
  const _SliderTarget({
    required this.identifier,
    required this.label,
    required this.value,
    required this.increasedValue,
    required this.decreasedValue,
    required this.onIncrease,
    required this.onDecrease,
    required this.enabled,
  });
  final String? identifier;
  final String label, value, increasedValue, decreasedValue;
  final VoidCallback? onIncrease, onDecrease;
  final bool enabled;

  @override
  State<_SliderTarget> createState() => _SliderTargetState();
}

class _SliderTargetState extends State<_SliderTarget> {
  bool _highlight = false;

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: widget.identifier,
    container: true,
    slider: true,
    enabled: widget.enabled,
    label: widget.label,
    value: widget.value,
    increasedValue: widget.onIncrease == null ? null : widget.increasedValue,
    decreasedValue: widget.onDecrease == null ? null : widget.decreasedValue,
    onIncrease: widget.onIncrease,
    onDecrease: widget.onDecrease,
    child: FocusableActionDetector(
      enabled: widget.enabled,
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowRight): _IncreaseIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): _IncreaseIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _DecreaseIntent(),
        SingleActivator(LogicalKeyboardKey.arrowDown): _DecreaseIntent(),
      },
      actions: {
        _IncreaseIntent: CallbackAction<_IncreaseIntent>(
          onInvoke: (_) => widget.onIncrease?.call(),
        ),
        _DecreaseIntent: CallbackAction<_DecreaseIntent>(
          onInvoke: (_) => widget.onDecrease?.call(),
        ),
      },
      onShowFocusHighlight: (value) => setState(() => _highlight = value),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: _highlight
              ? Border.all(
                  color: Theme.of(context).colorScheme.primary,
                  width: 2,
                )
              : null,
        ),
        child: const SizedBox.expand(),
      ),
    ),
  );
}

/// A fixed, stylized bar pattern. It suggests audio without decoding any.
class _WaveformPainter extends CustomPainter {
  const _WaveformPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const bars = 48;
    final paint = Paint()..color = color;
    final slot = size.width / bars;
    final barWidth = math.max(1.0, slot * .55);
    var seed = 7;
    for (var i = 0; i < bars; i++) {
      seed = seed * 16807 % 2147483647;
      final level =
          .25 + (seed % 100) / 100 * .65 * (.4 + .6 * math.sin(i / 5).abs());
      final height = size.height * .8 * level.clamp(.12, 1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(slot * (i + .5), size.height / 2),
            width: barWidth,
            height: height,
          ),
          const Radius.circular(1.5),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) =>
      oldDelegate.color != color;
}
