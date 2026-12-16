import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../app/converter_session.dart';
import '../../media/media_engine.dart';
import '../../shared/media_edit_labels.dart';
import '../../shared/widgets/page_content.dart';
import '../../l10n/app_strings.dart';
import 'trim_timeline.dart';

/// Playback reads only the already committed private selection. No URL or
/// provider grant enters the player, and it owns no persistent cache.
class MediaPreview extends StatefulWidget {
  const MediaPreview({
    super.key,
    required this.session,
    required this.source,
    required this.edits,
    required this.enabled,
    this.showTrim = false,
    this.onEditsChanged,
    this.inputAttempt,
    this.audioOnly = false,
  });
  final ConverterSession session;
  final SelectedSource source;
  final MediaEdits edits;
  final bool enabled;

  /// Put the trim handles and times on the preview's strip, next to the
  /// playhead. [onEditsChanged] null keeps them visible but inert.
  final bool showTrim;
  final ValueChanged<MediaEdits>? onEditsChanged;

  /// Owner for the native ids on the strip, its handles, playhead and times.
  final String? inputAttempt;

  /// Audio results show a compact player without the video frame or
  /// thumbnails. Playback still covers only the trimmed range.
  final bool audioOnly;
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
    if (!mounted || widget.source.media.video == null || widget.audioOnly) {
      return;
    }
    final reviewed = widget.source;
    try {
      final frames = await widget.session.previewFrames(reviewed);
      if (mounted && identical(reviewed, widget.source)) {
        setState(() => _frames = frames);
      }
    } catch (_) {
      // Without frames the strip shows a plain track; trimming still works.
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

  void _seek(Duration at) {
    final controller = _controller;
    if (!widget.enabled || !_ready || _unavailable || controller == null) {
      return;
    }
    final intent = ++_playbackIntent;
    final end = widget.edits.trimEnd ?? widget.source.media.duration;
    final clamped = at < widget.edits.trimStart
        ? widget.edits.trimStart
        : at > end
        ? end
        : at;
    unawaited(_seekTo(controller, clamped, intent));
  }

  Widget _playButton(
    VideoPlayerController? controller, {
    bool overlay = false,
  }) {
    final playing = controller?.value.isPlaying ?? false;
    final onPressed =
        controller != null && widget.enabled && _visibleForPlayback
        ? _toggle
        : null;
    final tooltip = playing
        ? context.tr('Pause preview')
        : context.tr('Play selected range');
    final icon = Icon(playing ? Icons.pause : Icons.play_arrow);
    if (!overlay) {
      return IconButton.filledTonal(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: icon,
      );
    }
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      iconSize: 32,
      style: IconButton.styleFrom(
        minimumSize: const Size(56, 56),
        backgroundColor: Colors.black54,
        foregroundColor: Colors.white,
        disabledBackgroundColor: Colors.black38,
        disabledForegroundColor: Colors.white60,
        side: const BorderSide(color: Colors.white38, width: 2),
      ),
      icon: icon,
    );
  }

  Widget _videoFrame(
    VideoPlayerController? controller,
    Duration? position,
    Duration end,
  ) => ClipRRect(
    borderRadius: BorderRadius.circular(16),
    child: ColoredBox(
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const compactHeight = 180.0;
          final maxHeight = (MediaQuery.sizeOf(context).height * .4).clamp(
            compactHeight,
            320.0,
          );
          final height = usesWideMediaLayout(context)
              ? (constraints.maxWidth * 9 / 16).clamp(compactHeight, maxHeight)
              : compactHeight;
          return SizedBox(
            height: height,
            child: Stack(
              children: [
                Positioned.fill(
                  child: controller == null
                      ? Center(
                          child: CircularProgressIndicator.adaptive(
                            semanticsLabel: context.tr('Loading preview'),
                          ),
                        )
                      : GestureDetector(
                          // The overlaid button is the accessible control.
                          excludeFromSemantics: true,
                          onTap: widget.enabled && _visibleForPlayback
                              ? _toggle
                              : null,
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
                if (controller != null) ...[
                  Center(child: _playButton(controller, overlay: true)),
                  if (position != null)
                    PositionedDirectional(
                      start: 8,
                      bottom: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            '${shortTime(position)} / ${shortTime(end)}',
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          );
        },
      ),
    ),
  );

  Widget _audioRow(
    VideoPlayerController? controller,
    Duration? position,
    Duration end,
  ) => Row(
    children: [
      _playButton(controller),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          position == null
              ? shortTime(end - widget.edits.trimStart)
              : '${shortTime(position)} / ${shortTime(end)}',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final media = widget.source.media;
    final showFrame = media.video != null && !widget.audioOnly;
    final controller = _ready && !_unavailable ? _controller : null;
    final start = widget.edits.trimStart;
    final end = widget.edits.trimEnd ?? media.duration;
    Duration? position;
    if (controller != null) {
      final at = controller.value.position;
      position = at < start ? start : (at > end ? end : at);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_unavailable)
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                context.tr(
                  'Preview is unavailable for this file. You can still set exact trim times and convert.',
                ),
              ),
            ),
          )
        else if (showFrame)
          _videoFrame(controller, position, end)
        else
          _audioRow(controller, position, end),
        const SizedBox(height: 8),
        TrimTimeline(
          duration: media.duration,
          value: widget.edits,
          onChanged: widget.showTrim ? widget.onEditsChanged : null,
          trimmable: widget.showTrim,
          inputAttempt: widget.inputAttempt,
          frames: showFrame || _unavailable && !widget.audioOnly
              ? _frames
              : const [],
          waveform: !showFrame && media.video == null || widget.audioOnly,
          position: position,
          onSeek: controller == null || !widget.enabled ? null : _seek,
        ),
      ],
    );
  }
}
