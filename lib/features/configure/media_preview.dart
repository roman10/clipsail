import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../app/converter_session.dart';
import '../../media/media_engine.dart';
import '../../shared/media_edit_labels.dart';

/// Playback reads only the already committed private selection. No URL or
/// provider grant enters the player, and it owns no persistent cache.
class MediaPreview extends StatefulWidget {
  const MediaPreview({
    super.key,
    required this.session,
    required this.source,
    required this.edits,
    required this.enabled,
  });
  final ConverterSession session;
  final SelectedSource source;
  final MediaEdits edits;
  final bool enabled;
  @override
  State<MediaPreview> createState() => _MediaPreviewState();
}

class _MediaPreviewState extends State<MediaPreview>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin<MediaPreview> {
  // Keep this route's one bounded preview stable when its lazy list scrolls.
  // Recreating an asynchronous fallback can repeatedly shift sliver geometry.
  @override
  bool get wantKeepAlive => true;

  VideoPlayerController? _controller;
  Future<void>? _editsWork;
  MediaEdits? _appliedEdits;
  bool _unavailable = false;
  bool _ready = false;
  bool _foreground = true;
  bool _routeCurrent = true;
  bool _tickerEnabled = true;
  int _playbackIntent = 0;
  List<Uint8List> _frames = const [];
  bool _filmstripUnavailable = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context) ?? true;
    final ticking = TickerMode.valuesOf(context).enabled;
    if ((!current && _routeCurrent) || (!ticking && _tickerEnabled)) {
      _playbackIntent++;
      if (_ready) unawaited(_controller?.pause());
    }
    _routeCurrent = current;
    _tickerEnabled = ticking;
  }

  bool get _visibleForPlayback =>
      _routeCurrent &&
      _tickerEnabled &&
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      TickerMode.valuesOf(context).enabled;

  Future<void> _loadFrames() async {
    if (!mounted || widget.source.media.video == null) return;
    final reviewed = widget.source;
    try {
      final frames = await widget.session.previewFrames(reviewed);
      if (mounted && identical(reviewed, widget.source)) {
        setState(() {
          _frames = frames;
          _filmstripUnavailable = frames.isEmpty;
        });
      }
    } catch (_) {
      if (mounted && identical(reviewed, widget.source)) {
        setState(() => _filmstripUnavailable = true);
      }
    }
  }

  Future<void> _open() async {
    final controller = VideoPlayerController.file(widget.source.input.file);
    _controller = controller;
    try {
      await controller.initialize();
      if (!mounted || !identical(_controller, controller)) return;
      await _syncEdits(controller);
      while (_owns(controller) &&
          !_unavailable &&
          _appliedEdits != widget.edits) {
        await _syncEdits(controller);
      }
      if (!mounted || !identical(_controller, controller) || _unavailable) {
        return;
      }
      controller.addListener(_tick);
      setState(() => _ready = true);
    } catch (_) {
      if (mounted && identical(_controller, controller)) {
        setState(() => _unavailable = true);
      }
    } finally {
      // FFmpeg extraction is independent of platform player support. Keep its
      // existing session/source lease even when initialization fails, and never
      // let an old player's completion trigger work for a replacement source.
      if (mounted && identical(_controller, controller)) {
        await _loadFrames();
      }
    }
  }

  bool _owns(VideoPlayerController controller) =>
      mounted && identical(_controller, controller);

  Future<void> _queuePlayerWork(
    VideoPlayerController controller,
    Future<void> Function() action,
  ) {
    final work = (_editsWork ?? Future<void>.value()).then((_) async {
      try {
        if (_owns(controller) && !_unavailable) await action();
      } catch (_) {
        if (_owns(controller)) setState(() => _unavailable = true);
      }
    });
    _editsWork = work;
    return work;
  }

  Future<void> _syncEdits(VideoPlayerController controller) =>
      _queuePlayerWork(controller, () async {
        // A delayed older volume/seek must drain before applying current edits.
        // Replacements reset their tail; old work checks identity after awaits.
        while (_owns(controller) && !_unavailable) {
          final edits = widget.edits;
          if (_appliedEdits == edits) return;
          _appliedEdits = null;
          await controller.pause();
          if (!_owns(controller)) return;
          await controller.setVolume(edits.mute ? 0 : 1);
          if (!_owns(controller)) return;
          if (edits != widget.edits) continue;
          await controller.seekTo(edits.trimStart);
          if (!_owns(controller)) return;
          if (edits != widget.edits) continue;
          _appliedEdits = edits;
          return;
        }
      });

  Future<void> _seekTo(
    VideoPlayerController controller,
    Duration position,
    int intent,
  ) => _queuePlayerWork(controller, () async {
    if (intent != _playbackIntent) return;
    await controller.pause();
    if (!_owns(controller) || intent != _playbackIntent) return;
    await controller.seekTo(position);
  });

  void _tick() {
    final controller = _controller;
    if (!mounted || !_ready || controller == null) return;
    final end = widget.edits.trimEnd ?? widget.source.media.duration;
    if (controller.value.isPlaying && controller.value.position >= end) {
      unawaited(controller.pause());
    }
    if (controller.value.hasError && !_unavailable) {
      setState(() => _unavailable = true);
    } else {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(MediaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.edits != widget.edits ||
        !widget.enabled) {
      _playbackIntent++;
    }
    if (!identical(oldWidget.source, widget.source)) {
      final old = _controller;
      _controller = null;
      old?.removeListener(_tick);
      unawaited(old?.dispose());
      _ready = false;
      _unavailable = false;
      _editsWork = null;
      _appliedEdits = null;
      _frames = const [];
      _filmstripUnavailable = false;
      _open();
      return;
    }
    if (!_ready) return;
    if (!widget.enabled && oldWidget.edits == widget.edits) {
      unawaited(_controller!.pause());
    }
    if (oldWidget.edits != widget.edits) {
      unawaited(_syncEdits(_controller!));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _playbackIntent++;
      if (_ready) unawaited(_controller!.pause());
    }
  }

  @override
  void dispose() {
    _playbackIntent++;
    WidgetsBinding.instance.removeObserver(this);
    _controller?.removeListener(_tick);
    unawaited(_controller?.dispose());
    super.dispose();
  }

  Future<void> _toggle() async {
    final controller = _controller;
    if (controller == null || !mounted || !_ready || _unavailable) return;
    final intent = ++_playbackIntent;
    if (controller.value.isPlaying) {
      await controller.pause();
    } else {
      await _editsWork;
      if (!_owns(controller) || intent != _playbackIntent || _unavailable) {
        return;
      }
      final end = widget.edits.trimEnd ?? widget.source.media.duration;
      if (controller.value.position >= end ||
          controller.value.position < widget.edits.trimStart) {
        await _seekTo(controller, widget.edits.trimStart, intent);
      }
      if (mounted &&
          identical(_controller, controller) &&
          _ready &&
          !_unavailable &&
          widget.enabled &&
          !widget.session.isBusy &&
          identical(widget.session.source, widget.source) &&
          _foreground &&
          _visibleForPlayback &&
          intent == _playbackIntent) {
        await controller.play();
      }
    }
  }

  Widget _filmstrip() {
    if (_frames.isEmpty) {
      return _filmstripUnavailable && widget.source.media.video != null
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Frame strip unavailable. Use playback or exact trim times.',
              ),
            )
          : const SizedBox.shrink();
    }
    return PreviewFilmstrip(
      frames: _frames,
      duration: widget.source.media.duration,
      onSeek: !widget.enabled || !_ready
          ? null
          : (at) {
              final intent = ++_playbackIntent;
              final controller = _controller!;
              final end = widget.edits.trimEnd ?? widget.source.media.duration;
              final clamped = at < widget.edits.trimStart
                  ? widget.edits.trimStart
                  : at > end
                  ? end
                  : at;
              unawaited(_seekTo(controller, clamped, intent));
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_unavailable) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _filmstrip(),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Preview is unavailable for this file. You can still set exact trim times and convert.',
              ),
            ),
          ),
        ],
      );
    }
    if (!_ready) {
      return const SizedBox(
        height: 120,
        child: Center(
          child: CircularProgressIndicator.adaptive(
            semanticsLabel: 'Loading preview',
          ),
        ),
      );
    }
    final controller = _controller!;
    final start = widget.edits.trimStart.inMicroseconds.toDouble();
    final end = (widget.edits.trimEnd ?? widget.source.media.duration)
        .inMicroseconds
        .toDouble();
    final position = controller.value.position.inMicroseconds.toDouble().clamp(
      start,
      end,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.source.media.video != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: ColoredBox(
              color: Colors.black,
              child: SizedBox(
                height: 180,
                child: Center(
                  child: Transform.flip(
                    flipX: widget.edits.flipHorizontal,
                    flipY: widget.edits.flipVertical,
                    child: RotatedBox(
                      quarterTurns: widget.edits.quarterTurns,
                      child: AspectRatio(
                        aspectRatio: controller.value.aspectRatio,
                        child: VideoPlayer(controller),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        _filmstrip(),
        Row(
          children: [
            IconButton.filledTonal(
              tooltip: controller.value.isPlaying
                  ? 'Pause preview'
                  : 'Play selected range',
              onPressed: widget.enabled && _visibleForPlayback ? _toggle : null,
              icon: Icon(
                controller.value.isPlaying ? Icons.pause : Icons.play_arrow,
              ),
            ),
            Expanded(
              child: Slider.adaptive(
                key: const ValueKey('preview-seek'),
                min: start,
                max: end,
                value: position,
                label: editTime(controller.value.position),
                semanticFormatterCallback: (value) =>
                    editTime(Duration(microseconds: value.round())),
                onChanged: !widget.enabled
                    ? null
                    : (value) {
                        final intent = ++_playbackIntent;
                        unawaited(
                          _seekTo(
                            controller,
                            Duration(microseconds: value.round()),
                            intent,
                          ),
                        );
                      },
              ),
            ),
          ],
        ),
        Text(
          'Preview ${editTime(controller.value.position)}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// Every frame is a labeled seek target with a full 48-point tap area. A narrow
/// viewport scrolls the strip rather than squeezing six targets below that size.
class PreviewFilmstrip extends StatelessWidget {
  const PreviewFilmstrip({
    super.key,
    required this.frames,
    required this.duration,
    this.onSeek,
  });
  final List<Uint8List> frames;
  final Duration duration;
  final ValueChanged<Duration>? onSeek;

  @override
  Widget build(BuildContext context) {
    if (frames.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = (constraints.maxWidth / frames.length).clamp(
            48.0,
            160.0,
          );
          return ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < frames.length; i++)
                    Semantics(
                      key: ValueKey('preview-frame-$i'),
                      button: true,
                      enabled: onSeek != null,
                      label:
                          'Preview frame ${i + 1}, seek to ${editTime(Duration(microseconds: duration.inMicroseconds * i ~/ frames.length))}',
                      child: InkWell(
                        onTap: onSeek == null
                            ? null
                            : () => onSeek!(
                                Duration(
                                  microseconds:
                                      duration.inMicroseconds *
                                      i ~/
                                      frames.length,
                                ),
                              ),
                        child: Image.memory(
                          frames[i],
                          width: width,
                          height: 48,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
