import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/converter_session.dart';
import '../../media/media_info.dart';
import '../../media/result_artifact.dart';
import '../../shared/widgets/page_content.dart';
import '../../shared/widgets/page_heading.dart';
import 'media_inspector_controller.dart';
import '../../l10n/app_strings.dart';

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
        title: Text(context.tr('Media details'))
            .nativeUiId(NativeUiIds.detailsRoute),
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
            Text(
              context.tr(
                'Measured media properties. File names do not determine codecs.',
              ),
            ),
            const SizedBox(height: 20),
            PageHeading(
              context.tr('Output'),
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
                        ? context.tr('Checking result…')
                        : context.tr('Result unavailable')),
              ),
            const SizedBox(height: 24),
            PageHeading(
              context.tr('Original'),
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
                  OriginalDetailsState.checking => context.tr(
                    'Checking retained original…',
                  ),
                  OriginalDetailsState.busy => context.tr(
                    'Original details are waiting. Finish the current action, then check again.',
                  ),
                  _ => context.tr(
                    'Original unavailable. Its retained private copy is missing, expired, changed, or could not be verified.',
                  ),
                }),
              ),
            if (controller.loading)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: LinearProgressIndicator(
                  semanticsLabel: context.tr(
                    'Checking retained original metadata',
                  ),
                ),
              ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: controller.loading || controller.session.isBusy
                  ? null
                  : controller.load,
              child: Text(context.tr('Check details again')),
            ),
            const SizedBox(height: 16),
            Text(
              context.tr(
                'Only the retained private copy is inspected. Your original is unchanged.',
              ),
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
      _row(context.tr('Container'), _known(media.format)),
      _row(
        context.tr('Duration'),
        media.duration.inMicroseconds > 0
            ? '${context.numbers.fixed(media.duration.inMicroseconds / 1000000, 3)} s'
            : context.tr('Unknown'),
      ),
      _row(context.tr('Size'), context.tr('{0} bytes', [bytes])),
      if (media.streams.where((s) => s.isVideo).isEmpty)
        _row(context.tr('Video'), context.tr('None')),
      for (final (index, stream)
          in media.streams.where((s) => s.isVideo).indexed) ...[
        _row(context.tr('Video {0} codec', [index + 1]), _known(stream.codec)),
        _row(
          context.tr('Video {0} dimensions', [index + 1]),
          stream.width == null ||
                  stream.height == null ||
                  stream.width! <= 0 ||
                  stream.height! <= 0
              ? context.tr('Unknown')
              : context.tr('{0} × {1} pixels (encoded)', [
                  stream.width,
                  stream.height,
                ]),
        ),
        _row(
          context.tr('Video {0} rotation', [index + 1]),
          '${stream.rotation}°',
        ),
        _row(
          context.tr('Video {0} frame rate', [index + 1]),
          _positive(stream.frameRate, 'fps'),
        ),
      ],
      if (!media.hasAudio) _row(context.tr('Audio'), context.tr('None')),
      for (final (index, stream)
          in media.streams.where((s) => s.type == 'audio').indexed) ...[
        _row(context.tr('Audio {0} codec', [index + 1]), _known(stream.codec)),
        _row(
          context.tr('Audio {0} sample rate', [index + 1]),
          _positive(stream.sampleRate, 'Hz'),
        ),
        _row(
          context.tr('Audio {0} channels', [index + 1]),
          _positive(stream.channels, 'channels'),
        ),
      ],
    ],
  );
}
