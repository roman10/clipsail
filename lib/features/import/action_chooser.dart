import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/conversion_task.dart';
import '../../app/converter_session.dart';
import '../../app/feature_policy.dart';
import '../../media/media_engine.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_heading.dart';
import '../configure/audio_conversion_plan.dart';
import '../configure/choice_list.dart';
import '../configure/conversion_plan.dart';
import '../configure/preset_entry.dart';
import '../batch/batch_plan.dart';
import '../commerce/pro_entry.dart';

/// "What do you want to make?" for a verified file picked before any task.
/// One row per outcome, in the order of [ConversionTask]. A row that cannot
/// apply to this file is disabled with its reason; any other limit is left for
/// the setup page to explain, as it does after a task-first start.
class ActionChooser extends StatefulWidget {
  const ActionChooser({
    super.key,
    required this.session,
    required this.source,
    required this.onChoose,
    this.heading = 'What do you want to make?',
    this.enabled = true,
    this.batchSources = const [],
  });
  final ConverterSession session;
  final SelectedSource source;
  final ValueChanged<ConversionTask> onChoose;
  final String heading;
  final bool enabled;

  /// Existing multi-source review only. Single-file edit and preset entries
  /// keep their source-bound contracts. Task plans are resolved per member.
  final List<SelectedSource> batchSources;

  @override
  State<ActionChooser> createState() => _ActionChooserState();
}

class _ActionChooserState extends State<ActionChooser> {
  late final Future<EngineInfo> _capabilities = _load();
  bool _presetEntryOpen = false;
  String? _presetError;

  // The engine caches its capabilities, so this is the lookup the setup pages
  // make. A failure only leaves the estimates out.
  Future<EngineInfo> _load() async => widget.session.engine.initialize();

  String? _unavailable(ConversionTask task) => switch (task) {
    ConversionTask.compress || ConversionTask.video =>
      widget.source.media.video == null ? 'Needs a video file' : null,
    ConversionTask.audio =>
      widget.source.media.hasAudio ? null : 'This file has no sound',
  };

  List<BatchPlan> _batchPlans(ConversionTask task, EngineInfo capabilities) => [
    for (final source in widget.batchSources)
      BatchPlan.resolve(
        source: source,
        task: task,
        capabilities: capabilities,
        encoder: Platform.isAndroid
            ? VideoEncoder.mediaCodec
            : VideoEncoder.videoToolbox,
      ),
  ];

  String? _taskUnavailable(ConversionTask task, EngineInfo? capabilities) {
    if (widget.batchSources.length < 2) return _unavailable(task);
    if (capabilities == null) {
      return 'File compatibility could not be checked yet';
    }
    return _batchPlans(task, capabilities).any((plan) => plan.isReady)
        ? null
        : '0 ready · ${widget.batchSources.length} blocked. No selected files can use this task';
  }

  /// The estimate of the plan the setup page opens with, or null.
  int? _estimate(ConversionTask task, EngineInfo capabilities) {
    final source = widget.source;
    final encoder = Platform.isAndroid
        ? VideoEncoder.mediaCodec
        : VideoEncoder.videoToolbox;
    try {
      return switch (task) {
        ConversionTask.compress => ConversionPlan.compress(
          source: source,
          capabilities: capabilities,
          encoder: encoder,
          preset: widget.session.preferredCompressionPreset,
        ).estimatedBytes,
        ConversionTask.video => ConversionPlan.mp4(
          source: source,
          capabilities: capabilities,
          encoder: encoder,
        ).estimatedBytes,
        ConversionTask.audio => AudioConversionPlan.create(
          source: source,
          capabilities: capabilities,
          target: widget.session.preferredAudioTarget,
        ).estimatedBytes,
      };
    } catch (_) {
      return null;
    }
  }

  void _reviewVideoEdits() {
    if (!mounted ||
        !widget.enabled ||
        widget.session.isBusy ||
        !identical(widget.session.source, widget.source) ||
        _unavailable(ConversionTask.video) != null) {
      return;
    }
    // This is an entry into the existing reviewed MP4 plan, not a new media
    // operation or a promise of lossless editing. Setup still owns Start.
    widget.onChoose(ConversionTask.video);
  }

  Future<void> _reviewSavedPreset() async {
    if (!mounted ||
        _presetEntryOpen ||
        !widget.enabled ||
        widget.session.isBusy ||
        ModalRoute.of(context)?.isCurrent != true ||
        !identical(widget.session.source, widget.source)) {
      return;
    }
    setState(() {
      _presetEntryOpen = true;
      _presetError = null;
    });
    try {
      if (!widget.session.features.allows(AppFeature.savedPresets)) {
        await showProPlans(
          context,
          session: widget.session,
          reviewedSource: widget.source,
        );
        return;
      }
      await showSavedPresetEntry(
        context,
        session: widget.session,
        reviewedSource: widget.source,
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => _presetError =
              'Saved settings could not be reviewed. Your files were retained.',
        );
      }
    } finally {
      if (mounted) setState(() => _presetEntryOpen = false);
    }
  }

  String _taskDescription(ConversionTask task, EngineInfo? capabilities) {
    if (widget.batchSources.length < 2 || capabilities == null) {
      return task.description;
    }
    final plans = _batchPlans(task, capabilities);
    final ready = plans.where((plan) => plan.isReady).toList();
    final counts =
        '${ready.length} ready · ${plans.length - ready.length} blocked';
    if (ready.isEmpty) return counts;
    final bytes = ready.fold<int>(0, (sum, plan) => sum + plan.estimatedBytes);
    return '$counts · ≈ ${mediaSize(bytes)} for ready files';
  }

  String? _detail(ConversionTask task, EngineInfo? capabilities) {
    if (capabilities == null || _unavailable(task) != null) return null;
    final bytes = _estimate(task, capabilities);
    return bytes == null ? null : '≈ ${mediaSize(bytes)}';
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<EngineInfo>(
    future: _capabilities,
    builder: (context, snapshot) {
      final capabilities = snapshot.data;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeading(
            widget.heading,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          ChoiceList<ConversionTask>(
            style: ChoiceStyle.action,
            onChanged: !widget.enabled || widget.session.isBusy
                ? null
                : widget.onChoose,
            items: [
              for (final task in ConversionTask.values)
                ChoiceItem(
                  value: task,
                  title: task.label,
                  description: _taskDescription(task, capabilities),
                  icon: task.icon,
                  unavailable: _taskUnavailable(task, capabilities),
                  detail: widget.batchSources.length > 1
                      ? null
                      : _detail(task, capabilities),
                ),
            ],
          ),
          ChoiceList<String>(
            style: ChoiceStyle.action,
            onChanged: !widget.enabled || widget.session.isBusy
                ? null
                : (_) => _reviewVideoEdits(),
            items: [
              ChoiceItem(
                value: 'review-video-edits',
                title: 'Trim, rotate or mute',
                description: 'Review edits, then convert to MP4 with standard quality settings.',
                icon: Icons.content_cut,
                unavailable: _unavailable(ConversionTask.video),
              ),
            ],
          ),
          if (widget.session.features.allows(AppFeature.savedPresets) ||
              widget.session.commerce != null)
            ChoiceList<String>(
              style: ChoiceStyle.action,
              onChanged:
                  _presetEntryOpen || !widget.enabled || widget.session.isBusy
                  ? null
                  : (_) => _reviewSavedPreset(),
              items: [
                ChoiceItem(
                  value: 'review-saved-preset',
                  title: widget.session.features.allows(AppFeature.savedPresets)
                      ? 'Use a saved preset'
                      : 'Use a saved preset · Pro',
                  description:
                      widget.session.features.allows(AppFeature.savedPresets)
                      ? 'Review saved settings for this file. Start only when ready.'
                      : 'Review Pro plans to save and reuse settings for this file.',
                  icon: widget.session.features.allows(AppFeature.savedPresets)
                      ? Icons.bookmark_outline
                      : Icons.lock_outline,
                ),
              ],
            ),
          if (_presetError case final error?)
            Semantics(liveRegion: true, child: Text(error)),
        ],
      );
    },
  );
}
