import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../jobs/job_record.dart';
import '../../shared/media_labels.dart';
import '../library/library_thumbnail_controller.dart';
import 'result_controller.dart';
import '../../l10n/app_strings.dart';
import '../../shared/route_visibility.dart';

/// A receipt-backed saved-output frame. Opening uses the existing platform
/// viewer and revalidates the artifact; this widget never creates an input.
class ResultPreview extends StatefulWidget {
  const ResultPreview({super.key, required this.controller});
  final ResultController controller;
  @override
  State<ResultPreview> createState() => _ResultPreviewState();
}

class _ResultPreviewState extends State<ResultPreview>
    with WidgetsBindingObserver {
  late LibraryThumbnailController _thumbnails;
  bool _scheduled = false;
  JobRecord? _wanted;
  bool _enabled = false;
  bool _foreground =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
  }

  void _bind() {
    _thumbnails = LibraryThumbnailController(widget.controller.session)
      ..addListener(_changed);
  }

  @override
  void didUpdateWidget(ResultPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _thumbnails.dispose();
      _bind();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _thumbnails.stop().ignore();
    if (mounted) setState(() {});
  }

  @override
  void didHaveMemoryPressure() {
    _thumbnails.stop().ignore();
    if (mounted) setState(() {});
  }

  void _request(JobRecord? job, bool enabled) {
    _wanted = job;
    _enabled = enabled;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      _thumbnails.update(
        _wanted == null ? [] : [_wanted!],
        enabled:
            _enabled &&
            _foreground &&
            !widget.controller.busy &&
            widget.controller.previewAllowed &&
            routeOnScreen(context) &&
            routeInFront(context),
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _thumbnails.dispose(); // Session retains its owner until actual drain.
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final artifact = controller.artifact;
    final video = artifact?.result.media.video;
    final job = controller.job;
    final eligible =
        artifact != null &&
        !controller.oversized &&
        job?.state == JobState.completed &&
        job?.resultSha256 == artifact.resultSha256 &&
        job?.resultBytes == artifact.result.bytes &&
        video != null;
    // Showing a finished preview costs nothing; only new native work must
    // yield to file actions, dialogs (previewAllowed) and routes in front.
    final shown = eligible && _foreground && routeOnScreen(context);
    _request(job, shown && !controller.busy && controller.previewAllowed);
    final image = shown ? _thumbnails.image(job!) : null;
    final audio = video == null;
    final action = audio ? 'Listen to audio' : 'Open video';
    final duration = artifact == null
        ? null
        : mediaDuration(artifact.result.media.duration);
    final resolution = mediaResolutionLabel(video);
    final audioFacts = !audio || artifact == null
        ? null
        : (mediaMetaLine(
            artifact.result.media,
            artifact.result.file.path.split('.').last,
            (source, [values = const []]) => context.tr(source, values),
            context.numbers,
          ).split(' · ')..removeAt(0)).join(' · ');
    final blocked = controller.actionsBlocked;
    final verified = artifact != null && !controller.oversized;
    final ratio = video == null || video.displayHeight <= 0
        ? null
        : video.displayWidth / video.displayHeight;
    final oddRatio = ratio != null && (ratio - 16 / 9).abs() > .02;
    Widget fallback() => Center(
      child: Icon(
        audio ? Icons.graphic_eq : Icons.video_file_outlined,
        size: 56,
        color: Colors.white54,
      ),
    );
    Widget frame() => AspectRatio(
      aspectRatio: 16 / 9,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            child: audio
                ? const _Waveform()
                : ColoredBox(
                    color: _ink,
                    child: image == null
                        ? fallback()
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              if (oddRatio)
                                ClipRect(
                                  child: ImageFiltered(
                                    imageFilter: ui.ImageFilter.blur(
                                      sigmaX: 24,
                                      sigmaY: 24,
                                    ),
                                    child: Image.memory(
                                      image,
                                      fit: BoxFit.cover,
                                      gaplessPlayback: false,
                                      errorBuilder: (_, _, _) =>
                                          const SizedBox(),
                                    ),
                                  ),
                                ),
                              Image.memory(
                                image,
                                fit: oddRatio ? BoxFit.contain : BoxFit.cover,
                                gaplessPlayback: false,
                                errorBuilder: (_, _, _) => fallback(),
                              ),
                            ],
                          ),
                  ),
          ),
          if (!audio) ...[
            const ExcludeSemantics(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0x66000000)],
                    stops: [.55, 1],
                  ),
                ),
              ),
            ),
          ],
          ExcludeSemantics(
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: blocked ? .3 : .5),
                  shape: BoxShape.circle,
                ),
                child: SizedBox(
                  width: 60,
                  height: 60,
                  child: Icon(
                    audio ? Icons.headphones : Icons.play_arrow_rounded,
                    size: 32,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
          if (verified)
            const Positioned(left: 12, top: 12, child: _VerifiedPill()),
          if (resolution != null)
            Positioned(left: 12, bottom: 12, child: _Badge(resolution)),
          if (audioFacts != null && audioFacts.isNotEmpty)
            Positioned(left: 12, bottom: 12, child: _Badge(audioFacts)),
          if (duration != null)
            Positioned(right: 12, bottom: 12, child: _Badge(duration)),
        ],
      ),
    );
    return Semantics(
      identifier: 'result-preview-${controller.jobId}',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Semantics(
          button: true,
          enabled: !blocked,
          label: context.tr(action),
          value: duration,
          excludeSemantics: true,
          onTap: blocked ? null : controller.open,
          child: Material(
            color: _ink,
            child: InkWell(
              key: const Key('result-open'),
              onTap: blocked ? null : controller.open,
              child: frame(),
            ),
          ),
        ),
      ),
    );
  }
}

const _ink = Color(0xFF121A30);

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .6),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: Colors.white),
        ),
      ),
    ),
  );
}

class _VerifiedPill extends StatelessWidget {
  const _VerifiedPill();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.verified_user_outlined,
                size: 16,
                color: scheme.onPrimaryContainer,
              ),
              const SizedBox(width: 4),
              Text(
                context.tr('Verified'),
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: scheme.onPrimaryContainer),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Decorative waveform for audio results. The bars carry no information, so
/// they stay out of the semantics tree.
class _Waveform extends StatelessWidget {
  const _Waveform();

  static final _heights = List<double>.generate(44, (i) {
    final wave = (math.sin(i * .55) * math.cos(i * .21)).abs();
    return (10 + wave * 70 + (i * 37) % 13) / 100;
  });

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF121A30), Color(0xFF283659)],
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (final h in _heights)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: FractionallySizedBox(
                  heightFactor: h.clamp(.08, 1.0),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .55),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
