import 'dart:io';

import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../shared/review_page_route.dart';
import '../../shared/adaptive.dart';

import '../../shared/widgets/page_heading.dart';
import '../../app/converter_session.dart';
import '../../jobs/compression_preset.dart';
import '../../media/media_engine.dart';
import '../../shared/widgets/page_content.dart';
import 'compression_choices.dart';
import 'conversion_plan.dart';
import 'setup_bar.dart';
import 'source_summary_card.dart';
import 'setup_section.dart';
import 'output_changes.dart';
import '../../shared/media_edit_labels.dart';
import 'media_edit_controls.dart';
import 'media_preview.dart';
import 'compression_sample_page.dart';
import 'preset_actions.dart';
import 'advanced_video_controls.dart';
import '../../profiles/preset_resolver.dart';
import '../../app/feature_policy.dart';
import '../../jobs/job_record.dart';
import '../commerce/pro_entry.dart';

class ConfigurePage extends StatefulWidget {
  const ConfigurePage({
    super.key,
    required this.session,
    required this.onStart,
    this.compression = false,
    this.reviewedPreset,
  });
  final ConverterSession session;
  final bool compression;
  final PresetResolution? reviewedPreset;
  final Future<void> Function(ConversionPlan) onStart;
  @override
  State<ConfigurePage> createState() => _ConfigurePageState();
}

class _ConfigurePageState extends State<ConfigurePage> {
  late Future<EngineInfo> _capabilities;
  late CompressionPreset _preset;
  MediaEdits _edits = const MediaEdits();
  SelectedSource? _editingSource;
  PresetResolution? _appliedPreset;
  JobRequest? _configuredRequest;
  CompressionPreset? _configuredQuality;
  bool _starting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _preset = widget.session.preferredCompressionPreset;
    _editingSource = widget.session.source;
    if (widget.reviewedPreset case final applied?) {
      if (applied.canApply &&
          applied.request?.operation == JobOperation.video) {
        _applyPreset(applied);
      }
    }
    _capabilities = _loadCapabilities();
  }

  Future<EngineInfo> _loadCapabilities() async {
    final seed = widget.reviewedPreset;
    if (widget.session.source == null ||
        seed != null &&
            (!seed.canApply ||
                seed.request?.operation != JobOperation.video ||
                !widget.session.features.allows(AppFeature.savedPresets) ||
                !identical(seed.source, widget.session.source))) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    return widget.session.engine.initialize();
  }

  ConversionPlan _plan(EngineInfo capabilities) {
    final source = widget.session.source;
    if (source == null ||
        widget.reviewedPreset != null &&
            !identical(widget.reviewedPreset!.source, source)) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    if (!identical(_editingSource, source)) {
      _editingSource = source;
      _edits = const MediaEdits();
      _appliedPreset = null;
      _configuredRequest = null;
      _configuredQuality = null;
    }
    final encoder = Platform.isAndroid
        ? VideoEncoder.mediaCodec
        : VideoEncoder.videoToolbox;
    final configured = _configuredRequest;
    if (configured != null) {
      return ConversionPlan.fromRequest(
        source: source,
        capabilities: capabilities,
        encoder: encoder,
        request: configured,
        compressionPreset: _configuredQuality,
        presetSnapshot: _appliedPreset?.preset.builtIn == false
            ? _appliedPreset?.snapshot
            : null,
      );
    }
    if (!widget.compression) {
      return ConversionPlan.mp4(
        source: source,
        capabilities: capabilities,
        encoder: encoder,
        edits: _edits,
      );
    }
    return ConversionPlan.compress(
      source: source,
      capabilities: capabilities,
      encoder: encoder,
      edits: _edits,
      preset: _preset,
    );
  }

  bool _matchesChoice(ConversionPlan plan) {
    if (!plan.matches(widget.session.source) || plan.request.edits != _edits) {
      return false;
    }
    if (_appliedPreset == null && plan.presetSnapshot != null) return false;
    if (_configuredRequest != null) {
      return identical(plan.request, _configuredRequest);
    }
    if (!widget.compression) {
      return plan.compressionPreset == null &&
          plan.request.videoSettings!.targetBytes == null;
    }
    return plan.compressionPreset == _preset &&
        plan.request.videoSettings!.targetBytes == null;
  }

  Future<void> _previewSample(ConversionPlan reviewed) async {
    if (_starting ||
        widget.session.isBusy ||
        !widget.compression ||
        !_matchesChoice(reviewed) ||
        !widget.session.features.allows(AppFeature.compressionPreview)) {
      return;
    }
    try {
      await showCompressionSample(context, widget.session, reviewed);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is MediaFailure
              ? error.message
              : 'Compression preview is unavailable.',
        );
      }
    }
  }

  Future<void> _start(ConversionPlan plan) async {
    // The old rendered button can survive a same-frame choice/text edit.
    if (_starting || widget.session.isBusy || !_matchesChoice(plan)) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      await widget.onStart(plan);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Conversion could not start. Try again or select the file again.',
        );
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _changeEdits(MediaEdits edits, SelectedSource reviewed) {
    if (!mounted ||
        _starting ||
        widget.session.isBusy ||
        !identical(reviewed, widget.session.source)) {
      return;
    }
    setState(() {
      _edits = edits;
      if (_configuredRequest != null) {
        _configuredRequest = JobRequest.video(
          VideoSettings.fromJson({
            ..._configuredRequest!.videoSettings!.toJson(),
            'edits': edits.toJson(),
          }),
        );
      }
      _appliedPreset = null;
      _error = null;
    });
  }

  Future<void> _presets(ConversionPlan reviewed, {bool save = false}) async {
    if (_starting || widget.session.isBusy || !_matchesChoice(reviewed)) return;
    final applied = await showPresetManager(
      context,
      session: widget.session,
      reviewedRequest: reviewed.request,
      reviewedSource: reviewed.source,
      quality: reviewed.compressionPreset,
      save: save,
    );
    if (!mounted ||
        applied == null ||
        widget.session.isBusy ||
        !identical(applied.source, widget.session.source)) {
      return;
    }
    setState(() => _applyPreset(applied));
  }

  void _applyPreset(PresetResolution applied) {
    _appliedPreset = applied;
    _configuredRequest = applied.request;
    _configuredQuality = applied.preset.quality;
    _edits = applied.request!.edits;
    if (applied.preset.quality != null) _preset = applied.preset.quality!;
    _error = null;
  }

  Future<void> _advanced(ConversionPlan reviewed) async {
    if (_starting ||
        widget.session.isBusy ||
        !_matchesChoice(reviewed) ||
        !widget.session.features.allows(AppFeature.advancedVideo)) {
      return;
    }
    final settings = await showAdvancedVideoSettings(
      context,
      value: reviewed.request.videoSettings!,
    );
    if (!mounted ||
        settings == null ||
        _starting ||
        widget.session.isBusy ||
        !_matchesChoice(reviewed)) {
      return;
    }
    try {
      final capabilities = await _capabilities;
      final request = JobRequest.video(settings);
      ConversionPlan.fromRequest(
        source: reviewed.source,
        capabilities: capabilities,
        encoder: settings.encoder!,
        request: request,
      );
      if (!mounted ||
          _starting ||
          widget.session.isBusy ||
          !_matchesChoice(reviewed)) {
        return;
      }
      setState(() {
        _configuredRequest = request;
        _configuredQuality = null;
        _appliedPreset = null;
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is MediaFailure
              ? error.message
              : 'These video settings are not compatible with this file.',
        );
      }
    }
  }

  Future<void> _reviewPro(ConversionPlan reviewed) async {
    if (!mounted ||
        _starting ||
        widget.session.isBusy ||
        !_matchesChoice(reviewed)) {
      return;
    }
    await showProPlans(
      context,
      session: widget.session,
      reviewedSource: reviewed.source,
    );
  }

  void _changeQuality(CompressionPreset preset, SelectedSource reviewed) {
    if (!mounted ||
        _starting ||
        widget.session.isBusy ||
        !identical(reviewed, widget.session.source)) {
      return;
    }
    setState(() {
      _preset = preset;
      _appliedPreset = null;
      _configuredRequest = null;
      _configuredQuality = null;
      _error = null;
    });
  }

  Widget _choices(
    Map<CompressionPreset, int> estimates,
    SelectedSource reviewed,
  ) => CompressionChoices(
    inputAttempt: reviewed.input.attempt,
    value: _configuredRequest != null && _configuredQuality == null
        ? null
        : _preset,
    estimates: estimates,
    onChanged: _starting || widget.session.isBusy
        ? null
        : (preset) => _changeQuality(preset, reviewed),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) => ReviewPopScope(
      canPop: () => !(isReviewSheet(context)
          ? widget.session.isBusy
          : widget.session.isConverting),
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: isReviewSheet(context) ? 80 : null,
          leading: isReviewSheet(context)
              ? TextButton(
                  onPressed: widget.session.isBusy
                      ? null
                      : () => Navigator.maybePop(context),
                  child: const Text('Cancel'),
                )
              : null,
          title: Text(widget.compression ? 'Make smaller' : 'Convert to MP4')
              .nativeUiId(NativeUiIds.configureRoute),
        ),
        body: SafeArea(
          child: FutureBuilder<EngineInfo>(
            future: _capabilities,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const PageContent(
                  children: [
                    LinearProgressIndicator(
                      semanticsLabel: 'Checking output choices',
                    ),
                  ],
                );
              }
              ConversionPlan? plan;
              Object? error = snapshot.error;
              if (error == null) {
                try {
                  plan = _plan(snapshot.data!);
                } catch (failure) {
                  error = failure;
                }
              }
              final source = plan?.source ?? widget.session.source;
              return Scaffold(
                bottomNavigationBar: plan == null
                    ? null
                    : SetupBar(
                        actionIdentifier: NativeUiIds.input(
                          plan.source.input.attempt,
                          'start',
                        ),
                        label: _starting
                            ? 'Starting…'
                            : widget.compression
                            ? 'Make smaller'
                            : 'Convert to MP4',
                        summary: estimateSummary(
                          estimated: plan.estimatedBytes,
                          original: plan.source.input.bytes,
                        ),
                        onPressed:
                            _starting ||
                                widget.session.isBusy ||
                                !_matchesChoice(plan)
                            ? null
                            : () => _start(plan!),
                      ),
                body: PageContent(
                  children: [
                    if (error != null)
                      PageHeading(
                        'This file needs another choice.',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    if (error == null) ...[
                      MediaPreview(
                        session: widget.session,
                        source: source!,
                        edits: _edits,
                        enabled: !_starting && !widget.session.isBusy,
                      ),
                      const SizedBox(height: 8),
                      SourceSummaryCard(
                        source: source,
                        fallbackName: 'Selected video',
                        compact: true,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        widget.compression
                            ? 'Make room for more.'
                            : 'Ready to convert.',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 16),
                      MediaEditControls(
                        inputAttempt: source.input.attempt,
                        duration: source.media.duration,
                        value: _edits,
                        hasAudio: source.media.hasAudio,
                        showMute: !usesCupertino(context),
                        onChanged: _starting || widget.session.isBusy
                            ? null
                            : (edits) => _changeEdits(edits, source),
                      ),
                      const SizedBox(height: 24),
                      if (widget.compression) ...[
                        if (_configuredRequest != null &&
                            _configuredQuality == null)
                          const Text(
                            'Custom settings are active. Choose a quality to replace them.',
                          ),
                        _choices({
                          for (final quality in CompressionPreset.values)
                            quality: ConversionPlan.compress(
                              source: source,
                              capabilities: snapshot.data!,
                              encoder: Platform.isAndroid
                                  ? VideoEncoder.mediaCodec
                                  : VideoEncoder.videoToolbox,
                              preset: quality,
                              edits: _edits,
                            ).estimatedBytes,
                        }, source),
                        const SizedBox(height: 8),
                        const Text(
                          'Choose what matters: a smaller file or more detail.',
                        ),
                        const SizedBox(height: 24),
                      ],
                    ],
                    if (error != null) ...[
                      Text(
                        error is MediaFailure ? error.message : 'The conversion plan could not be prepared. Try again.',
                      ),
                      const SizedBox(height: 20),
                      OutlinedButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Choose another file'),
                      ),
                      TextButton(
                        onPressed: () =>
                            setState(() => _capabilities = _loadCapabilities()),
                        child: const Text('Check again'),
                      ),
                    ],
                    if (plan != null) ...[
                      SetupSection(
                        title: 'Output',
                        children: [
                          SetupValueRow(
                            label: 'Format',
                            value:
                                'MP4 · ${plan.video.width} × ${plan.video.height} · up to ${plan.video.frameRate} fps',
                          ),
                          if (usesCupertino(context))
                            SetupSoundRow(
                              value: source!.media.hasAudio && !_edits.mute,
                              hasAudio: source.media.hasAudio,
                              onChanged:
                                  _starting ||
                                      widget.session.isBusy ||
                                      !source.media.hasAudio
                                  ? null
                                  : (sound) => _changeEdits(
                                      MediaEdits(
                                        trimStart: _edits.trimStart,
                                        trimEnd: _edits.trimEnd,
                                        quarterTurns: _edits.quarterTurns,
                                        flipHorizontal: _edits.flipHorizontal,
                                        flipVertical: _edits.flipVertical,
                                        mute: !sound,
                                      ),
                                      source,
                                    ),
                            )
                          else
                            SetupValueRow(
                              label: 'Sound',
                              value: plan.source.media.hasAudio && !_edits.mute
                                  ? 'Original sound'
                                  : 'No audio track',
                            ),
                          SetupValueRow(
                            label: 'Duration',
                            value: editTime(
                              _edits.outputDuration(plan.source.media.duration),
                            ),
                          ),
                        ],
                      ),
                      OutputChanges(
                        source: plan.source.media.video!,
                        output: plan.video,
                        sourcePreview: true,
                      ),
                      const SizedBox(height: 24),
                      if (_appliedPreset != null &&
                          widget.session.features.allows(
                            AppFeature.savedPresets,
                          ))
                        Text('Preset: ${_appliedPreset!.preset.name}'),
                      if (widget.session.features.allows(
                            AppFeature.advancedVideo,
                          ) ||
                          widget.session.features.allows(
                            AppFeature.savedPresets,
                          ) ||
                          widget.compression &&
                              widget.session.features.allows(
                                AppFeature.compressionPreview,
                              ) ||
                          widget.session.commerce != null) ...[
                        SetupSection(
                          title: 'Options',
                          children: [
                            if (widget.session.features.allows(
                              AppFeature.advancedVideo,
                            ))
                              SetupActionRow(
                                label: 'Advanced video',
                                description:
                                    'Resolution, frame rate and bitrate',
                                icon: Icons.tune,
                                onPressed: _starting || widget.session.isBusy
                                    ? null
                                    : () => _advanced(plan!),
                              ),
                            if (widget.session.features.allows(
                              AppFeature.savedPresets,
                            )) ...[
                              SetupActionRow(
                                label: 'Use preset',
                                description:
                                    'Review saved settings for this file',
                                icon: Icons.bookmark_outline,
                                onPressed: _starting || widget.session.isBusy
                                    ? null
                                    : () => _presets(plan!),
                              ),
                              SetupActionRow(
                                label: 'Save as preset',
                                description: 'Reuse these settings next time',
                                icon: Icons.bookmark_add_outlined,
                                onPressed: _starting || widget.session.isBusy
                                    ? null
                                    : () => _presets(plan!, save: true),
                              ),
                            ],
                            if (widget.compression &&
                                widget.session.features.allows(
                                  AppFeature.compressionPreview,
                                ))
                              SetupActionRow(
                                label: 'Preview compression',
                                description:
                                    'Compare a temporary sample before Start',
                                icon: Icons.compare,
                                onPressed:
                                    _starting ||
                                        widget.session.isBusy ||
                                        !_matchesChoice(plan)
                                    ? null
                                    : () => _previewSample(plan!),
                              ).nativeUiId(
                                NativeUiIds.input(
                                  source?.input.attempt,
                                  'sample-open',
                                ),
                              ),
                            if (widget.session.commerce != null) ...[
                              if (!widget.session.features.allows(
                                AppFeature.advancedVideo,
                              ))
                                SetupActionRow(
                                  label: 'Advanced video · Pro',
                                  description: 'Review plans for resolution, frame rate and bitrate controls',
                                  icon: Icons.lock_outline,
                                  onPressed:
                                      _starting ||
                                          widget.session.isBusy ||
                                          !_matchesChoice(plan)
                                      ? null
                                      : () => _reviewPro(plan!),
                                ),
                              if (!widget.session.features.allows(
                                AppFeature.savedPresets,
                              )) ...[
                                SetupActionRow(
                                  label: 'Use preset · Pro',
                                  description:
                                      'Review plans to reuse saved settings',
                                  icon: Icons.lock_outline,
                                  onPressed:
                                      _starting ||
                                          widget.session.isBusy ||
                                          !_matchesChoice(plan)
                                      ? null
                                      : () => _reviewPro(plan!),
                                ),
                                SetupActionRow(
                                  label: 'Save as preset · Pro',
                                  description: 'Review plans to save these settings for next time',
                                  icon: Icons.lock_outline,
                                  onPressed:
                                      _starting ||
                                          widget.session.isBusy ||
                                          !_matchesChoice(plan)
                                      ? null
                                      : () => _reviewPro(plan!),
                                ),
                              ],
                              if (widget.compression &&
                                  !widget.session.features.allows(
                                    AppFeature.compressionPreview,
                                  ))
                                SetupActionRow(
                                  label: 'Preview compression · Pro',
                                  description: 'Review plans to compare a temporary sample before Start',
                                  icon: Icons.lock_outline,
                                  onPressed:
                                      _starting ||
                                          widget.session.isBusy ||
                                          !_matchesChoice(plan)
                                      ? null
                                      : () => _reviewPro(plan!),
                                ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (widget.compression &&
                          plan.estimatedBytes >= plan.source.input.bytes)
                        const Text(
                          'This video is already compact. This choice may make a larger file. Keep your original if you do not need a new copy.',
                        ),
                      const Text(
                        'This is an estimate. The actual file may be larger or smaller.',
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'Your verified result will be kept in this app. Save a copy or share it when it’s ready. Your original is unchanged.',
                      ),
                      if (!plan.matches(widget.session.source))
                        const Text(
                          'The selected file changed. Go back to review the new file.',
                        ),
                    ],
                    if (_error != null)
                      Semantics(liveRegion: true, child: Text(_error!)),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}
