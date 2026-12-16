import 'dart:async';

import 'package:flutter/material.dart';

import '../../shared/media_labels.dart';
import '../../shared/native_ui_ids.dart';
import '../../shared/seek_slider.dart';

import 'package:video_player/video_player.dart';

import '../../app/converter_session.dart';
import '../../media/media_engine.dart';
import '../../shared/widgets/page_content.dart';
import 'compression_sample_controller.dart';
import 'compression_sample_lease.dart';
import 'conversion_plan.dart';
import '../../l10n/app_strings.dart';

/// A clock time such as 0:03, with tenths only when they matter: 0:01.5.
@visibleForTesting
String sampleTime(Duration value, [NumberStyle numbers = NumberStyle.english]) {
  final tenths = (value.inMilliseconds / 100).round();
  final seconds = tenths ~/ 10;
  final clock = '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  return tenths % 10 == 0
      ? clock
      : '$clock${numbers.decimalSeparator}${tenths % 10}';
}

Future<void> showCompressionSample(
  BuildContext context,
  ConverterSession session,
  ConversionPlan reviewed,
) => session.withCompressionSample(reviewed, (lease) async {
  final controller = CompressionSampleController(lease);
  try {
    if (context.mounted) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => CompressionSamplePage(controller: controller),
        ),
      );
    }
  } finally {
    await controller.close();
  }
});

class CompressionSamplePage extends StatefulWidget {
  const CompressionSamplePage({super.key, required this.controller});
  final CompressionSampleController controller;
  @override
  State<CompressionSamplePage> createState() => _CompressionSamplePageState();
}

class _CompressionSamplePageState extends State<CompressionSamplePage>
    with WidgetsBindingObserver {
  CompressionSampleController get controller => widget.controller;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    controller.open().ignore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      controller.resume();
    } else {
      controller.background();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.close().ignore();
    super.dispose();
  }

  Widget _canvas() {
    final player = controller.active;
    final plan = controller.lease.plan;
    final edits = plan.video.settings.edits;
    Widget picture = Center(child: Text(context.tr('Loading preview…')));
    if (controller.unavailable) {
      picture = Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            context.tr(
              'Comparison unavailable. You can still go back and convert the full video.',
            ),
          ),
        ),
      );
    } else if (controller.ready && player != null) {
      picture = VideoPlayer(player);
      if (controller.side == CompressionSampleSide.original) {
        picture = Transform.flip(
          flipX: edits.flipHorizontal,
          flipY: edits.flipVertical,
          child: RotatedBox(quarterTurns: edits.quarterTurns, child: picture),
        );
      }
    }
    return Semantics(
      label: controller.side == CompressionSampleSide.original
          ? context.tr('Original video with your edits')
          : context.tr('Compressed sample'),
      child: AspectRatio(
        aspectRatio: plan.video.width / plan.video.height,
        child: ClipRect(
          child: ColoredBox(
            color: Colors.black,
            child: DefaultTextStyle(
              style: const TextStyle(color: Colors.white),
              child: picture,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final lease = controller.lease;
      final generating = lease.state == CompressionSampleState.generating;
      final output = lease.output;
      final attempt = lease.reviewed.source.input.attempt;
      return Scaffold(
        appBar: AppBar(
          title: Text(context.tr('Compare a sample'))
              .nativeUiId(NativeUiIds.sampleRoute),
        ),
        body: PageContent(
          children: [
            Text(
              context.tr('Part shown: {0}–{1}', [
                sampleTime(lease.plan.sourceStart, context.numbers),
                sampleTime(lease.plan.sourceEnd, context.numbers),
              ]),
            ).nativeUiId(NativeUiIds.input(attempt, 'sample-range')),
            const SizedBox(height: 12),
            _canvas(),
            const SizedBox(height: 12),
            Text(
              context.tr(
                'This sample is approximate. Other parts may look different, and the full video may have a different size or go over a size limit.',
              ),
            ),
            const SizedBox(height: 12),
            if (generating ||
                lease.state == CompressionSampleState.reviewed) ...[
              Text(
                context.tr(
                  'Keep the app open while the sample is made. Leaving stops it.',
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (lease.state == CompressionSampleState.reviewed)
              FilledButton(
                onPressed: controller.originalReady && !controller.unavailable
                    ? () => controller.generate().ignore()
                    : null,
                child: Text(context.tr('Create sample')),
              ).nativeUiId(NativeUiIds.input(attempt, 'sample-generate')),
            if (generating) ...[
              LinearProgressIndicator(value: lease.progress)
                  .nativeUiId(NativeUiIds.input(attempt, 'sample-progress')),
              Text(
                context.tr('Creating sample… {0}%', [
                  (lease.progress * 100).floor(),
                ]),
              ).nativeUiId(NativeUiIds.input(attempt, 'sample-progress-text')),
              OutlinedButton(
                onPressed: () => lease.cancel().ignore(),
                child: Text(context.tr('Cancel sample')),
              ).nativeUiId(NativeUiIds.input(attempt, 'sample-cancel')),
            ],
            if (lease.failure != null)
              Text(
                lease.failure!.code == MediaError.canceled
                    ? context.tr(
                        'Sample canceled. To try again, go back and open Compare a sample.',
                      )
                    : context.trComposed(lease.failure!.message),
              ),
            if (output != null) ...[
              Text(
                context.tr('Sample: {0} · {1}', [
                  mediaSize(output.bytes, context.numbers),
                  sampleTime(output.media.duration, context.numbers),
                ]),
              ).nativeUiId(NativeUiIds.input(attempt, 'sample-output')),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final side in CompressionSampleSide.values)
                    ChoiceChip(
                      label: Text(
                        side == CompressionSampleSide.original
                            ? context.tr('Original')
                            : context.tr('Sample'),
                      ),
                      selected: controller.side == side,
                      onSelected:
                          controller.sampleReady && !controller.unavailable
                          ? (_) => controller.select(side).ignore()
                          : null,
                    ).nativeUiId(
                      NativeUiIds.input(attempt, 'sample-side-${side.name}'),
                    ),
                ],
              ),
            ],
            if (!generating && controller.ready && !controller.unavailable) ...[
              SeekSlider(
                semanticId: NativeUiIds.input(attempt, 'sample-seek'),
                position: controller.relativePosition,
                duration: lease.plan.duration,
                onChanged: (value) => controller.seek(value).ignore(),
              ),
              OutlinedButton.icon(
                onPressed: () => controller.togglePlayback().ignore(),
                icon: Icon(
                  controller.active!.value.isPlaying
                      ? Icons.pause
                      : Icons.play_arrow,
                ),
                label: Text(
                  controller.active!.value.isPlaying
                      ? context.tr('Pause')
                      : context.tr('Play'),
                ),
              ).nativeUiId(
                NativeUiIds.input(
                  attempt,
                  controller.active!.value.isPlaying
                      ? 'sample-pause'
                      : 'sample-play',
                ),
              ),
            ],
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.tr('Done')),
            ).nativeUiId(NativeUiIds.input(attempt, 'sample-return')),
          ],
        ),
      );
    },
  );
}
