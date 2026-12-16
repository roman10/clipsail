import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/conversion_task.dart';
import '../../app/converter_session.dart';
import '../../app/feature_policy.dart';
import '../../media/media_engine.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_heading.dart';
import '../../shared/widgets/pro_chip.dart';
import '../configure/audio_conversion_plan.dart';
import '../configure/conversion_plan.dart';
import '../configure/preset_entry.dart';
import '../batch/batch_plan.dart';
import '../commerce/pro_entry.dart';
import '../../l10n/app_strings.dart';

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
      widget.source.media.video == null
          ? context.tr('Needs a video file')
          : null,
    ConversionTask.audio =>
      widget.source.media.hasAudio
          ? null
          : context.tr('This file has no sound'),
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
      return context.tr('File compatibility could not be checked yet');
    }
    return _batchPlans(task, capabilities).any((plan) => plan.isReady)
        ? null
        : context.tr(
            '0 ready · {0} blocked. No selected files can use this task',
            [widget.batchSources.length],
          );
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
      return context.tr(task.description);
    }
    final plans = _batchPlans(task, capabilities);
    final ready = plans.where((plan) => plan.isReady).toList();
    final counts = context.tr('{0} ready · {1} blocked', [
      ready.length,
      plans.length - ready.length,
    ]);
    if (ready.isEmpty) return counts;
    final bytes = ready.fold<int>(0, (sum, plan) => sum + plan.estimatedBytes);
    return ready.any((plan) => plan.estimatedMaxBytes > plan.estimatedBytes)
        ? context.tr('{0} · from {1} for ready files', [
            counts,
            mediaSize(bytes, context.numbers),
          ])
        : context.tr('{0} · ≈ {1} for ready files', [
            counts,
            mediaSize(bytes, context.numbers),
          ]);
  }

  String? _detail(ConversionTask task, EngineInfo? capabilities) {
    if (capabilities == null || _unavailable(task) != null) return null;
    final bytes = _estimate(task, capabilities);
    if (bytes == null) return null;
    // Video size follows the content, so the row shows only a lower bound.
    return task == ConversionTask.audio
        ? '≈ ${mediaSize(bytes, context.numbers)}'
        : context.tr('From {0}', [mediaSize(bytes, context.numbers)]);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<EngineInfo>(
    future: _capabilities,
    builder: (context, snapshot) {
      final capabilities = snapshot.data;
      final locked = !widget.enabled || widget.session.isBusy;
      final tasks = ConversionTask.values;
      final primary = tasks.cast<ConversionTask?>().firstWhere(
        (task) => _taskUnavailable(task!, capabilities) == null,
        orElse: () => null,
      );
      final presets = widget.session.features.allows(AppFeature.savedPresets);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeading(
            context.tr(widget.heading),
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          _ActionGroup(
            rows: [
              for (final task in tasks)
                _ActionRow(
                  key: ValueKey<ConversionTask>(task),
                  title: context.tr(task.label),
                  description: _taskDescription(task, capabilities),
                  icon: task.icon,
                  unavailable: _taskUnavailable(task, capabilities),
                  detail: widget.batchSources.length > 1
                      ? null
                      : _detail(task, capabilities),
                  emphasised: task == primary,
                  onTap: locked ? null : () => widget.onChoose(task),
                ),
            ],
          ),
          const SizedBox(height: 20),
          Text(
            context.tr('More'),
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          _ActionGroup(
            rows: [
              _ActionRow(
                key: const ValueKey<String>('review-video-edits'),
                title: context.tr('Trim, rotate or mute'),
                description: context.tr(
                  'Review edits, then convert to MP4 with standard quality settings.',
                ),
                icon: Icons.content_cut,
                unavailable: _unavailable(ConversionTask.video),
                onTap: locked ? null : _reviewVideoEdits,
              ),
              if (presets || widget.session.commerce != null)
                _ActionRow(
                  key: const ValueKey<String>('review-saved-preset'),
                  title: context.tr('Use a saved preset'),
                  description: presets
                      ? context.tr(
                          'Review saved settings for this file. Start only when ready.',
                        )
                      : context.tr(
                          'Review Pro plans to save and reuse settings for this file.',
                        ),
                  icon: presets ? Icons.bookmark_outline : Icons.lock_outline,
                  pro: !presets,
                  onTap: _presetEntryOpen || locked ? null : _reviewSavedPreset,
                ),
            ],
          ),
          if (_presetError case final error?)
            Semantics(liveRegion: true, child: Text(context.tr(error))),
        ],
      );
    },
  );
}

/// One rounded container holding several rows separated by hairlines.
class _ActionGroup extends StatelessWidget {
  const _ActionGroup({required this.rows});
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: scheme.outlineVariant),
            rows[i],
          ],
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    super.key,
    required this.title,
    required this.description,
    required this.icon,
    required this.onTap,
    this.detail,
    this.unavailable,
    this.emphasised = false,
    this.pro = false,
  });
  final String title, description;
  final String? detail, unavailable;
  final IconData icon;
  final bool emphasised, pro;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enabled = onTap != null && unavailable == null;
    final largeText = MediaQuery.textScalerOf(context).scale(10) > 13;
    final muted = scheme.onSurfaceVariant;
    final detailText = detail == null
        ? null
        : Text(
            detail!,
            style: theme.textTheme.labelLarge?.copyWith(
              color: emphasised ? scheme.primary : scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          );
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: enabled,
        child: LayoutBuilder(
          builder: (context, constraints) => _build(
            context,
            // On a 360 dp phone the row is about 312 px wide: a trailing
            // estimate would wrap the title, so it moves under the
            // description instead.
            stacked: largeText || constraints.maxWidth < 340,
            enabled: enabled,
            muted: muted,
            detailText: detailText,
          ),
        ),
      ),
    );
  }

  Widget _build(
    BuildContext context, {
    required bool stacked,
    required bool enabled,
    required Color muted,
    required Widget? detailText,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: enabled ? onTap : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 64),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 8, 12),
          child: Row(
            children: [
              ExcludeSemantics(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: !enabled
                        ? scheme.surfaceContainerHighest
                        : emphasised
                        ? scheme.primary
                        : scheme.secondaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox.square(
                    dimension: 40,
                    child: Icon(
                      icon,
                      color: !enabled
                          ? muted
                          : emphasised
                          ? scheme.onPrimary
                          : scheme.onSecondaryContainer,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: enabled ? scheme.onSurface : muted,
                              fontWeight: emphasised
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                            ),
                          ),
                        ),
                        if (pro) ...[const SizedBox(width: 8), const ProChip()],
                        if (!stacked && detailText != null) ...[
                          const SizedBox(width: 8),
                          detailText,
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      unavailable ?? description,
                      style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                    ),
                    if (stacked && detailText != null) detailText,
                  ],
                ),
              ),
              if (enabled) ...[
                const SizedBox(width: 4),
                ExcludeSemantics(
                  child: Icon(Icons.chevron_right, color: muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
