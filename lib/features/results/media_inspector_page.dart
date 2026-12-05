import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/converter_session.dart';
import '../../media/media_info.dart';
import '../../media/result_artifact.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/page_heading.dart';
import 'media_inspector_controller.dart';

class MediaInspectorPage extends StatefulWidget {
  const MediaInspectorPage({
    super.key,
    required this.session,
    required this.jobId,
    required this.reviewed,
    this.oversized = false,
    this.queueOrigin = false,
  });
  final ConverterSession session;
  final String jobId;
  final ResultArtifact reviewed;
  final bool oversized;
  final bool queueOrigin;
  @override
  State<MediaInspectorPage> createState() => _MediaInspectorPageState();
}

class _MediaInspectorPageState extends State<MediaInspectorPage> {
  late final controller = MediaInspectorController(
    widget.session,
    widget.jobId,
    reviewed: widget.reviewed,
    oversized: widget.oversized,
    queueOrigin: widget.queueOrigin,
  );
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.load();
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      MediaInspectorView(controller: controller);
}

class MediaInspectorView extends StatelessWidget {
  const MediaInspectorView({super.key, required this.controller});
  final MediaInspectorController controller;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, controller.session]),
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text('Media details').nativeUiId(NativeUiIds.detailsRoute),
        leading: !(ModalRoute.of(context)?.impliesAppBarDismissal ?? false)
            ? null
            : (ModalRoute.of(context)?.fullscreenDialog == true
                      ? const CloseButton()
                      : const BackButton())
                  .nativeUiId(
                    NativeUiIds.job(controller.jobId, 'details-back'),
                  ),
      ),
      body: SafeArea(
        child: PageContent(
          children: [
            const Text(
              'Measured media properties. File names do not determine codecs.',
            ),
            const SizedBox(height: 20),
            PageHeading(
              'Output',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            if (controller.output case final output?)
              MediaMetadataDetails(
                media: output.result.media,
                bytes: output.result.bytes,
              )
            else
              Text(
                controller.outputError ??
                    (controller.queueOrigin
                        ? 'Checking result…'
                        : 'Result unavailable'),
              ),
            const SizedBox(height: 24),
            PageHeading(
              'Original',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            if (controller.original case final original?)
              MediaMetadataDetails(
                media: original,
                bytes: controller.originalBytes!,
              )
            else
              Semantics(
                liveRegion: true,
                child: Text(switch (controller.originalState) {
                  OriginalDetailsState.waiting ||
                  OriginalDetailsState.checking =>
                    'Checking retained original…',
                  OriginalDetailsState.busy => 'Original details are waiting. Finish the current action, then check again.',
                  _ => 'Original unavailable. Its retained private copy is missing, expired, changed, or could not be verified.',
                }),
              ),
            if (controller.loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: LinearProgressIndicator(
                  semanticsLabel: 'Checking retained original metadata',
                ),
              ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: controller.loading || controller.session.isBusy
                  ? null
                  : controller.load,
              child: const Text('Check details again'),
            ),
            const SizedBox(height: 16),
            const Text(
              'Only the retained private copy is inspected. Your original is unchanged.',
            ),
          ],
        ),
      ),
    ),
  );
}

/// Values come exclusively from probe/validated artifact metadata, not a name.
class MediaMetadataDetails extends StatelessWidget {
  const MediaMetadataDetails({
    super.key,
    required this.media,
    required this.bytes,
  });
  final MediaInfo media;
  final int bytes;
  String _known(String value) =>
      value.trim().isEmpty || value == 'unknown' ? 'Unknown' : value;
  String _positive(num? value, String unit) =>
      value == null || !value.isFinite || value <= 0
      ? 'Unknown'
      : '$value $unit';
  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Semantics(
      container: true,
      label: '$label: $value',
      excludeSemantics: true,
      child: Text('$label: $value'),
    ),
  );
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _row('Container', _known(media.format)),
      _row(
        'Duration',
        media.duration.inMicroseconds > 0
            ? '${(media.duration.inMicroseconds / 1000000).toStringAsFixed(3)} s'
            : 'Unknown',
      ),
      _row('Size', '$bytes bytes'),
      if (media.streams.where((s) => s.isVideo).isEmpty) _row('Video', 'None'),
      for (final (index, stream)
          in media.streams.where((s) => s.isVideo).indexed) ...[
        _row('Video ${index + 1} codec', _known(stream.codec)),
        _row(
          'Video ${index + 1} dimensions',
          stream.width == null ||
                  stream.height == null ||
                  stream.width! <= 0 ||
                  stream.height! <= 0
              ? 'Unknown'
              : '${stream.width} × ${stream.height} pixels (encoded)',
        ),
        _row('Video ${index + 1} rotation', '${stream.rotation}°'),
        _row(
          'Video ${index + 1} frame rate',
          _positive(stream.frameRate, 'fps'),
        ),
      ],
      if (!media.hasAudio) _row('Audio', 'None'),
      for (final (index, stream)
          in media.streams.where((s) => s.type == 'audio').indexed) ...[
        _row('Audio ${index + 1} codec', _known(stream.codec)),
        _row(
          'Audio ${index + 1} sample rate',
          _positive(stream.sampleRate, 'Hz'),
        ),
        _row(
          'Audio ${index + 1} channels',
          _positive(stream.channels, 'channels'),
        ),
      ],
    ],
  );
}
