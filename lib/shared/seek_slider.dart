import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import 'native_ui_ids.dart';

const _maximumExactInteger = 9007199254740991;

/// Per-view transport ownership for the ordinary iOS seek control.
/// Native events carry the last rendered revision, never permission to seek a
/// different input or an obsolete player state.
class SeekSliderPlatformBinding {
  SeekSliderPlatformBinding({
    required int viewId,
    required this.semanticId,
    required this.onChanged,
  }) : _channel = MethodChannel('app.clipsail/native_seek_slider/$viewId') {
    _channel.setMethodCallHandler(_handle);
  }

  final String semanticId;
  final ValueChanged<int> onChanged;
  final MethodChannel _channel;
  int _revision = -1;
  int _durationUs = 0;
  bool _enabled = false;
  bool _disposed = false;

  void update({
    required int positionUs,
    required int durationUs,
    required bool enabled,
    required int revision,
  }) {
    if (_disposed || revision <= _revision) return;
    if (semanticId.isEmpty ||
        durationUs <= 0 ||
        durationUs > _maximumExactInteger ||
        positionUs < 0 ||
        positionUs > durationUs ||
        revision < 0 ||
        revision > _maximumExactInteger) {
      _enabled = false;
      return;
    }
    _revision = revision;
    _durationUs = durationUs;
    _enabled = enabled;
    _channel.invokeMethod<void>('update', {
      'semanticId': semanticId,
      'positionUs': positionUs,
      'durationUs': durationUs,
      'enabled': enabled,
      'revision': revision,
    }).ignore();
  }

  /// Whether the event was taken. The native side offers a release again when
  /// a newer revision was already on its way.
  Future<bool> _handle(MethodCall call) async {
    final value = call.arguments;
    if (_disposed ||
        !_enabled ||
        call.method != 'onChanged' ||
        value is! Map ||
        value.length != 3 ||
        value['semanticId'] != semanticId ||
        value['revision'] is! int ||
        value['revision'] != _revision ||
        value['positionUs'] is! int) {
      return false;
    }
    final position = value['positionUs'] as int;
    if (position < 0 || position > _durationUs) return false;
    onChanged(position);
    return true;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _enabled = false;
    _channel.setMethodCallHandler(null);
  }
}

/// A native iOS slider with the same time range and callback as Material Slider.
/// Other platforms keep the existing semantic formatter and Material behavior.
class SeekSlider extends StatefulWidget {
  const SeekSlider({
    super.key,
    required this.semanticId,
    required this.position,
    required this.duration,
    required this.onChanged,
  });

  final String semanticId;
  final Duration position;
  final Duration duration;
  final ValueChanged<Duration>? onChanged;

  @override
  State<SeekSlider> createState() => _SeekSliderState();
}

class _SeekSliderState extends State<SeekSlider> {
  static final Set<Factory<OneSequenceGestureRecognizer>> _nativeSeekGestures =
      {
        Factory<HorizontalDragGestureRecognizer>(
          () => HorizontalDragGestureRecognizer(),
        ),
      };

  SeekSliderPlatformBinding? _binding;
  int _revision = 0;

  int get _positionUs => widget.position.inMicroseconds;
  int get _durationUs => widget.duration.inMicroseconds;
  bool get _valid =>
      widget.semanticId.isNotEmpty &&
      _durationUs > 0 &&
      _durationUs <= _maximumExactInteger &&
      _positionUs >= 0 &&
      _positionUs <= _durationUs;
  bool get _enabled => _valid && widget.onChanged != null;
  Map<String, Object> get _payload => {
    'semanticId': widget.semanticId,
    'positionUs': _positionUs,
    'durationUs': _durationUs,
    'enabled': _enabled,
    'revision': _revision,
  };

  @override
  void didUpdateWidget(SeekSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.semanticId != widget.semanticId) {
      _binding?.dispose();
      _binding = null;
    }
    _revision += 1;
    _update();
  }

  void _update() => _binding?.update(
    positionUs: _positionUs,
    durationUs: _durationUs,
    enabled: _enabled,
    revision: _revision,
  );

  void _created(int id, String semanticId) {
    if (!mounted || semanticId != widget.semanticId) return;
    _binding?.dispose();
    _binding = SeekSliderPlatformBinding(
      viewId: id,
      semanticId: semanticId,
      onChanged: (positionUs) {
        if (mounted && _enabled && widget.semanticId == semanticId) {
          widget.onChanged?.call(Duration(microseconds: positionUs));
        }
      },
    );
    // Arm callbacks only after the native view and Dart handler both exist.
    _update();
  }

  @override
  void dispose() {
    _binding?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform == TargetPlatform.iOS && !kIsWeb) {
      if (!_valid) return const SizedBox(height: 48);
      final semanticId = widget.semanticId;
      return SizedBox(
        height: 48,
        child: UiKitView(
          key: ValueKey(semanticId),
          viewType: 'app.clipsail/native_seek_slider',
          gestureRecognizers: _nativeSeekGestures,
          creationParams: _payload,
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: (id) => _created(id, semanticId),
        ),
      );
    }
    return Slider(
      value: _positionUs.toDouble(),
      max: _durationUs.toDouble(),
      semanticFormatterCallback: (value) => context.tr('{0} seconds in range', [
        context.numbers.fixed(value / 1000000, 1),
      ]),
      onChanged: widget.onChanged == null
          ? null
          : (value) => widget.onChanged!(Duration(microseconds: value.round())),
    ).nativeUiId(widget.semanticId);
  }
}
