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
import 'discard_changes.dart';
import 'setup_bar.dart';
import 'start_reason.dart';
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
import '../../l10n/app_strings.dart';

/// The first Output row: source container and codec → MP4 · H.264.
/// Unknown source parts are omitted.
String outputSummaryTitle(SelectedSource source) {
  final name = source.input.displayName ?? source.input.file.path;
  final dot = name.lastIndexOf('.');
  final container = dot > 0 && dot < name.length - 1 && name.length - dot <= 6
      ? name.substring(dot + 1).toUpperCase()
      : '';
  final codec = switch (source.media.video?.codec.toLowerCase()) {
    null || '' || 'unknown' => '',
    'h264' => 'H.264',
    'hevc' || 'h265' => 'HEVC',
    'mpeg4' => 'MPEG-4',
    final other => other.toUpperCase(),
  };
  final from = [container, codec].where((part) => part.isNotEmpty).join(' · ');
  return from.isEmpty ? 'MP4 · H.264' : '$from → MP4 · H.264';
}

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
  bool _confirmingDiscard = false;
  bool _discarding = false;
  String? _error;
  // Defaults the page opened with (a reviewed preset seed is not an edit).
  late CompressionPreset _baselinePreset;
  MediaEdits _baselineEdits = const MediaEdits();
  JobRequest? _baselineRequest;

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
    _baselinePreset = _preset;
    _baselineEdits = _edits;
    _baselineRequest = _configuredRequest;
    _capabilities = _loadCapabilities();
  }

  /// Unsaved edits: trim, rotate, flip or mute differing from the opening
  /// defaults, a different quality, or an applied/advanced settings request.
  bool get _hasChanges =>
      _edits != _baselineEdits ||
      (widget.compression && _preset != _baselinePreset) ||
      !identical(_configuredRequest, _baselineRequest);

  bool get _needsDiscardConfirmation =>
      _hasChanges && !_starting && !_discarding;

  Future<void> _confirmDiscard() async {
    if (_confirmingDiscard ||
        !mounted ||
        _starting ||
        widget.session.isBusy ||
        widget.session.isConverting) {
      return;
    }
    _confirmingDiscard = true;
    try {
      final discard = await confirmDiscardSetupChanges(context);
      if (!discard || !mounted) return;
      setState(() => _discarding = true);
      Navigator.of(context).pop();
    } finally {
      _confirmingDiscard = false;
    }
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
      _baselineEdits = const MediaEdits();
      _baselineRequest = null;
      _baselinePreset = _preset;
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
              : 'The sample comparison could not open. Try again.',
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

  Future<void> _presets(ConversionPlan reviewed) async {
    if (_starting || widget.session.isBusy || !_matchesChoice(reviewed)) return;
    final applied = await showPresetManager(
      context,
      session: widget.session,
      reviewedRequest: reviewed.request,
      reviewedSource: reviewed.source,
      quality: reviewed.compressionPreset,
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
      canPop: () =>
          !(isReviewSheet(context)
              ? widget.session.isBusy
              : widget.session.isConverting) &&
          !_needsDiscardConfirmation,
      onBlocked: _confirmDiscard,
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: isReviewSheet(context) ? 80 : null,
          leading: isReviewSheet(context)
              ? TextButton(
                  onPressed: widget.session.isBusy
                      ? null
                      : () => Navigator.maybePop(context),
                  // Shrinks rather than clips at large text or in long translations.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      context.tr('Cancel'),
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
                )
              : null,
          title: Text(
            widget.compression
                ? context.tr('Make smaller')
                : context.tr('Convert to MP4'),
          ).nativeUiId(NativeUiIds.configureRoute),
        ),
        body: SafeArea(
          child: FutureBuilder<EngineInfo>(
            future: _capabilities,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return PageContent(
                  children: [
                    LinearProgressIndicator(
                      semanticsLabel: context.tr('Checking output choices'),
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
              if (plan == null) {
                return PageContent(
                  children: [
                    PageHeading(
                      context.tr('This file needs another choice.'),
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    Text(
                      error is MediaFailure
                          ? error.message
                          : context.tr(
                              'The conversion plan could not be prepared. Try again.',
                            ),
                    ),
                    const SizedBox(height: 20),
                    OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(context.tr('Choose another file')),
                    ),
                    TextButton(
                      onPressed: () =>
                          setState(() => _capabilities = _loadCapabilities()),
                      child: Text(context.tr('Check again')),
                    ),
                    if (_error != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(context.trComposed(_error!)),
                      ),
                  ],
                );
              }
              final source = plan.source;
              final disabled = _starting || widget.session.isBusy;
              final features = widget.session.features;
              final hasCommerce = widget.session.commerce != null;
              final mayGrow =
                  widget.compression &&
                  plan.estimatedBytes >= source.input.bytes;
              final sampleAllowed =
                  widget.compression &&
                  features.allows(AppFeature.compressionPreview);
              final advancedAllowed = features.allows(AppFeature.advancedVideo);
              final presetsAllowed = features.allows(AppFeature.savedPresets);
              final presetsId = NativeUiIds.input(
                source.input.attempt,
                'presets',
              );
              final reviewPro = disabled || !_matchesChoice(plan)
                  ? null
                  : () => _reviewPro(plan!);
              final notices = OutputChanges(
                source: source.media.video!,
                output: plan.video,
                sourcePreview: true,
                leading: [
                  if (mayGrow)
                    context.tr(
                      'This video is already compact. This choice may make a larger file. Keep your original if you do not need a new copy.',
                    ),
                ],
              );
              final output = SetupSection(
                title: context.tr('Output'),
                children: [
                  OutputSummaryRow(
                    title: outputSummaryTitle(source),
                    detail: [
                      '${plan.video.width} × ${plan.video.height}',
                      context.tr('up to {0} fps', [plan.video.frameRate]),
                      if (!usesCupertino(context))
                        source.media.hasAudio && !_edits.mute
                            ? context.tr('Original sound')
                            : context.tr('No audio track'),
                    ].join(' · '),
                  ),
                  if (usesCupertino(context))
                    SetupSoundRow(
                      value: source.media.hasAudio && !_edits.mute,
                      hasAudio: source.media.hasAudio,
                      onChanged: disabled || !source.media.hasAudio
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
                    ),
                  SetupValueRow(
                    label: context.tr('Duration'),
                    // m:ss like the trim strip; sub-second only below 1 s.
                    value: _outputDurationLabel(
                      _edits.outputDuration(source.media.duration),
                      context.numbers,
                    ),
                  ),
                ],
              );
              final optionRows = [
                if (advancedAllowed)
                  SetupActionRow(
                    label: context.tr('Advanced video'),
                    description: context.tr(
                      'Resolution, frame rate and bitrate',
                    ),
                    icon: Icons.tune,
                    onPressed: disabled ? null : () => _advanced(plan!),
                  )
                else if (hasCommerce)
                  SetupActionRow(
                    label: context.tr('Advanced video'),
                    description: context.tr(
                      'Resolution, frame rate and bitrate',
                    ),
                    icon: Icons.tune,
                    pro: true,
                    onPressed: reviewPro,
                  ),
                if (presetsAllowed)
                  SetupActionRow(
                    label: context.tr('Presets'),
                    description: context.tr('Use or save settings'),
                    icon: Icons.bookmark_outline,
                    identifier: presetsId,
                    onPressed: disabled ? null : () => _presets(plan!),
                  )
                else if (hasCommerce)
                  SetupActionRow(
                    label: context.tr('Presets'),
                    description: context.tr('Use or save settings'),
                    icon: Icons.bookmark_outline,
                    identifier: presetsId,
                    pro: true,
                    onPressed: reviewPro,
                  ),
              ];
              final edits = [
                PageHeading(
                  context.tr('Edit'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                MediaEditControls(
                  inputAttempt: source.input.attempt,
                  duration: source.media.duration,
                  value: _edits,
                  hasAudio: source.media.hasAudio,
                  showMute: !usesCupertino(context),
                  showTrim: false,
                  onChanged: disabled
                      ? null
                      : (edits) => _changeEdits(edits, source),
                ),
                const SizedBox(height: 24),
              ];
              return Scaffold(
                bottomNavigationBar: SetupBar(
                  actionIdentifier: NativeUiIds.input(
                    source.input.attempt,
                    'start',
                  ),
                  label: _starting
                      ? context.tr('Starting…')
                      : widget.compression
                      ? context.tr('Make smaller')
                      : context.tr('Convert to MP4'),
                  originalBytes: source.input.bytes,
                  estimatedBytes: plan.estimatedBytes,
                  estimatedMaxBytes: plan.estimatedMaxBytes,
                  detail: mayGrow
                      ? context.tr('May not get smaller · estimate')
                      : null,
                  onPressed: disabled || !_matchesChoice(plan)
                      ? null
                      : () => _start(plan!),
                  disabledReason: startDisabledReason(
                    context,
                    widget.session,
                    starting: _starting,
                  ),
                  disabledReasonIdentifier: NativeUiIds.input(
                    source.input.attempt,
                    'start-reason',
                  ),
                ),
                body: PageContent.media(
                  keepPrimaryVisible: true,
                  primary: [
                    MediaPreview(
                      session: widget.session,
                      source: source,
                      edits: _edits,
                      enabled: !disabled,
                      showTrim: true,
                      inputAttempt: source.input.attempt,
                      onEditsChanged: disabled
                          ? null
                          : (edits) => _changeEdits(edits, source),
                    ),
                    const SizedBox(height: 8),
                    SourceSummaryCard(
                      source: source,
                      fallbackName: context.tr('Selected video'),
                      compact: true,
                    ),
                    const SizedBox(height: 16),
                  ],
                  secondary: [
                    if (widget.compression) ...[
                      if (_configuredRequest != null &&
                          _configuredQuality == null)
                        Text(
                          context.tr(
                            'Custom settings are active. Choose a quality to replace them.',
                          ),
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
                      if (sampleAllowed || hasCommerce)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child:
                              TextButton.icon(
                                onPressed: sampleAllowed
                                    ? (disabled || !_matchesChoice(plan)
                                          ? null
                                          : () => _previewSample(plan!))
                                    : reviewPro,
                                icon: const Icon(Icons.compare),
                                label: Wrap(
                                  spacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(context.tr('Compare a sample')),
                                    if (!sampleAllowed) const ProBadge(),
                                  ],
                                ),
                              ).nativeUiId(
                                NativeUiIds.input(
                                  source.input.attempt,
                                  'sample-open',
                                ),
                              ),
                        ),
                      notices,
                      const SizedBox(height: 24),
                      ...edits,
                      output,
                    ] else ...[
                      output,
                      notices,
                      const SizedBox(height: 24),
                      ...edits,
                    ],
                    const SizedBox(height: 24),
                    if (_appliedPreset != null && presetsAllowed) ...[
                      Text(
                        context.tr('Preset: {0}', [
                          _appliedPreset!.preset.displayName(
                            AppStrings.of(context),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (optionRows.isNotEmpty) ...[
                      SetupSection(
                        title: context.tr('Options'),
                        children: optionRows,
                      ),
                      const SizedBox(height: 16),
                    ],
                    SetupFootnote(
                      context.tr(
                        'Your original stays unchanged. The result is kept in the app until you save or share it.',
                      ),
                    ),
                    if (!plan.matches(widget.session.source))
                      Text(
                        context.tr(
                          'The selected file changed. Go back to review the new file.',
                        ),
                      ),
                    if (_error != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(context.trComposed(_error!)),
                      ),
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

String _outputDurationLabel(Duration value, NumberStyle numbers) =>
    value < const Duration(seconds: 1)
    ? editTime(value, numbers)
    : shortTime(value);
