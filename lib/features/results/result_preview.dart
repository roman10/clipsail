import 'dart:async';

import 'package:flutter/material.dart';

import '../../jobs/job_record.dart';
import '../../shared/media_labels.dart';
import '../library/library_thumbnail_controller.dart';
import 'result_controller.dart';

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
            (ModalRoute.of(context)?.isCurrent ?? true),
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
    final active =
        _foreground &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        !controller.busy &&
        controller.previewAllowed;
    _request(job, eligible && active);
    final image = eligible && active ? _thumbnails.image(job!) : null;
    final scheme = Theme.of(context).colorScheme;
    final audio = artifact?.result.media.video == null;
    final action = audio ? 'Listen to audio' : 'Open video';
    return Semantics(
      identifier: 'result-preview-${controller.jobId}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              height:
                  (184 + (MediaQuery.textScalerOf(context).scale(16) - 16) * 3)
                      .clamp(184.0, 328.0),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ExcludeSemantics(
                    child: ColoredBox(
                      color: scheme.surfaceContainerHighest,
                      child: image == null
                          ? Icon(
                              audio
                                  ? Icons.graphic_eq
                                  : Icons.video_file_outlined,
                              size: 56,
                              color: scheme.onSurfaceVariant,
                            )
                          : Image.memory(
                              image,
                              fit: BoxFit.contain,
                              gaplessPlayback: false,
                              errorBuilder: (_, _, _) => Icon(
                                Icons.video_file_outlined,
                                size: 56,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                    ),
                  ),
                  Center(
                    child: FilledButton.tonalIcon(
                      onPressed: controller.actionsBlocked
                          ? null
                          : controller.open,
                      icon: Icon(audio ? Icons.headphones : Icons.play_arrow),
                      label: Text(action),
                    ),
                  ),
                  if (artifact != null)
                    Positioned(
                      right: 10,
                      bottom: 10,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: scheme.surface.withValues(alpha: .94),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text(
                            mediaDuration(artifact.result.media.duration),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            audio
                ? 'Opens in an audio app.'
                : 'Opens your verified result in a video app.',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
