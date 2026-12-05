import 'dart:io';

import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/conversion_task.dart';
import '../../app/converter_session.dart';
import '../../jobs/compression_preset.dart';
import '../../media/media_engine.dart';
import '../../profiles/preset_store.dart';
import '../../profiles/saved_preset.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';
import '../configure/media_edit_controls.dart';
import '../queue/queue_page.dart';
import 'batch_plan.dart';
import '../configure/output_changes.dart';

class BatchReviewPage extends StatefulWidget {
  const BatchReviewPage({super.key, required this.session, required this.task});
  final ConverterSession session;
  final ConversionTask task;
  @override
  State<BatchReviewPage> createState() => _BatchReviewPageState();
}

class _BatchReviewPageState extends State<BatchReviewPage> {
  late final List<SelectedSource> _sources;
  late final Future<EngineInfo> _capabilities;
  late final Future<int> _space;
  late final Future<PresetCatalog> _catalog;
  SavedPreset? _preset;
  final _selected = <String>{};
  final _edits = <String, MediaEdits>{};
  CompressionPreset _quality = CompressionPreset.balanced;
  AudioTarget _target = AudioTarget.mp3;
  bool _initializedSelection = false, _preparing = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _sources = widget.session.sources;
    _capabilities = widget.session.engine.initialize();
    _space = widget.session.batchAvailableBytes();
    _catalog = widget.session.presetStore.load();
  }

  List<BatchPlan> _plans(EngineInfo capabilities) => _sources
      .map(
        (source) => _preset != null
            ? BatchPlan.fromPreset(
                preset: _preset!,
                policy: widget.session.features,
                source: source,
                capabilities: capabilities,
                encoder: Platform.isAndroid
                    ? VideoEncoder.mediaCodec
                    : VideoEncoder.videoToolbox,
              )
            : BatchPlan.resolve(
                source: source,
                task: widget.task,
                capabilities: capabilities,
                encoder: Platform.isAndroid
                    ? VideoEncoder.mediaCodec
                    : VideoEncoder.videoToolbox,
                edits: _edits[source.input.attempt] ?? const MediaEdits(),
                quality: _quality,
                audioTarget: _target,
              ),
      )
      .toList();
  Future<void> _prepare(List<BatchPlan> selected) async {
    setState(() {
      _preparing = true;
      _error = null;
    });
    try {
      await widget.session.prepareBatch(selected);
      if (mounted) {
        await Navigator.of(context).pushReplacement<void, void>(
          MaterialPageRoute(builder: (_) => QueuePage(session: widget.session)),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is MediaFailure ? error.message : 'This batch could not be queued. Your selections and files were retained.',
        );
      }
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_preparing,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Review batch')
            .nativeUiId(NativeUiIds.batchReviewRoute),
      ),
      body: SafeArea(
        child: FutureBuilder<EngineInfo>(
          future: _capabilities,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Center(
                child: Text(
                  'Conversion capabilities could not be checked. Go back and try again.',
                ),
              );
            }
            if (!snapshot.hasData) {
              return const Center(
                child: CircularProgressIndicator(
                  semanticsLabel: 'Checking batch compatibility',
                ),
              );
            }
            final plans = _plans(snapshot.requireData);
            if (!_initializedSelection) {
              _selected.addAll(
                plans
                    .where((p) => p.isReady)
                    .map((p) => p.source.input.attempt),
              );
              _initializedSelection = true;
            }
            final selected = plans
                .where((p) => _selected.contains(p.source.input.attempt))
                .toList();
            final ready =
                selected.isNotEmpty && selected.every((p) => p.isReady);
            final total = selected.fold(0, (sum, p) => sum + p.estimatedBytes);
            return PageContent(
              children: [
                Text(
                  'Review every file.',
                  style: Theme.of(context).textTheme.headlineLarge,
                ),
                Text(
                  _preset == null
                      ? widget.task.label
                      : 'Use preset ${_preset!.name}',
                ),
                const Text(
                  'Only checked, ready files are queued. Blocked files stay visible. Your originals remain unchanged.',
                ),
                const SizedBox(height: 12),
                FutureBuilder<PresetCatalog>(
                  future: _catalog,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return const Text(
                        'Saved presets could not be read. The task settings remain available.',
                      );
                    }
                    if (!snapshot.hasData ||
                        snapshot.requireData.presets.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    return DropdownButtonFormField<String>(
                      initialValue: _preset?.id ?? '',
                      decoration: const InputDecoration(
                        labelText: 'Use a saved preset for this batch',
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('Task settings'),
                        ),
                        ...snapshot.requireData.presets.map(
                          (preset) => DropdownMenuItem(
                            value: preset.id,
                            child: Text(preset.name),
                          ),
                        ),
                      ],
                      onChanged: _preparing
                          ? null
                          : (id) => setState(() {
                              _preset = snapshot.requireData.presets
                                  .where((preset) => preset.id == id)
                                  .firstOrNull;
                            }),
                    );
                  },
                ),
                if (_preset != null)
                  Text(
                    'Preset: ${_preset!.name}. Its requested settings are checked for each file. Choose Task settings to edit individual files.',
                  ),
                if (_preset == null && widget.task == ConversionTask.compress)
                  DropdownButtonFormField<CompressionPreset>(
                    initialValue: _quality,
                    decoration: const InputDecoration(
                      labelText: 'Quality for selected videos',
                    ),
                    items: CompressionPreset.values
                        .map(
                          (p) =>
                              DropdownMenuItem(value: p, child: Text(p.name)),
                        )
                        .toList(),
                    onChanged: _preparing
                        ? null
                        : (value) => setState(() => _quality = value!),
                  ),
                if (_preset == null && widget.task == ConversionTask.audio)
                  DropdownButtonFormField<AudioTarget>(
                    initialValue: _target,
                    decoration: const InputDecoration(
                      labelText: 'Audio format',
                    ),
                    items: AudioTarget.values
                        .map(
                          (target) => DropdownMenuItem(
                            value: target,
                            child: Text(target.name.toUpperCase()),
                          ),
                        )
                        .toList(),
                    onChanged: _preparing
                        ? null
                        : (value) => setState(() => _target = value!),
                  ),
                for (final plan in plans)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              plan.source.input.displayName ??
                                  'File ${plans.indexOf(plan) + 1}',
                            ),
                            subtitle: Text(
                              plan.isReady
                                  ? 'Ready · about ${mediaSize(plan.estimatedBytes)}'
                                  : 'Blocked · ${plan.blockedReason}',
                            ),
                            value: _selected.contains(
                              plan.source.input.attempt,
                            ),
                            onChanged:
                                _preparing ||
                                    !plan.isReady &&
                                        !_selected.contains(
                                          plan.source.input.attempt,
                                        )
                                ? null
                                : (value) => setState(() {
                                    if (value == true) {
                                      _selected.add(plan.source.input.attempt);
                                    } else {
                                      _selected.remove(
                                        plan.source.input.attempt,
                                      );
                                    }
                                  }),
                          ),
                          Text(
                            mediaSummary(
                              plan.source.media,
                              plan.source.input.bytes,
                            ),
                          ),
                          if (plan.video case final video?)
                            OutputChanges(
                              source: plan.source.media.video!,
                              output: video,
                            ),
                          if (_preset == null)
                            ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              title: const Text('Edits for this file'),
                              children: [
                                MediaEditControls(
                                  inputAttempt: plan.source.input.attempt,
                                  duration: plan.source.media.duration,
                                  value:
                                      _edits[plan.source.input.attempt] ??
                                      const MediaEdits(),
                                  audioOnly:
                                      widget.task == ConversionTask.audio,
                                  hasAudio: plan.source.media.hasAudio,
                                  onChanged: _preparing
                                      ? null
                                      : (edits) => setState(
                                          () =>
                                              _edits[plan
                                                      .source
                                                      .input
                                                      .attempt] =
                                                  edits,
                                        ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                for (final issue in widget.session.acquisitionIssues)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: const Text('Import needs attention'),
                    subtitle: Text(issue),
                  ),
                const SizedBox(height: 16),
                Text(
                  '${selected.length} selected · estimated results ${mediaSize(total)}',
                ),
                Text(
                  'Allow about ${mediaSize(BatchPlan.requiredSpace(selected))} of private space for retained results, temporary work and safety headroom.',
                ),
                FutureBuilder<int>(
                  future: _space,
                  builder: (context, capacity) => Text(
                    capacity.hasData
                        ? '${mediaSize(capacity.requireData)} available when review opened. Space is checked again before admission and each encode.'
                        : 'Available space will be checked before these jobs are admitted.',
                  ),
                ),
                if (!ready)
                  const Text(
                    'Select at least one ready file and uncheck any blocked file before continuing.',
                  ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: !ready || _preparing
                      ? null
                      : () => _prepare(selected),
                  child: Text(
                    _preparing
                        ? 'Preparing queue…'
                        : 'Add ${selected.length} to queue',
                  ),
                ).nativeUiId(NativeUiIds.batchAddToQueue),
                const Text(
                  'You will tap Start on the queue. Reviewing or importing never starts a conversion.',
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
