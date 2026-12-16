import 'dart:convert';

import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';
import '../../shared/review_page_route.dart';

import '../../app/converter_session.dart';
import '../../media/media_engine.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';
import 'audio_conversion_plan.dart';
import 'setup_bar.dart';
import 'start_reason.dart';
import 'source_summary_card.dart';
import 'setup_section.dart';
import 'choice_list.dart';
import '../../shared/media_edit_labels.dart';
import 'media_edit_controls.dart';
import 'discard_changes.dart';
import 'media_preview.dart';
import 'preset_actions.dart';
import 'advanced_audio_controls.dart';
import '../../profiles/preset_resolver.dart';
import '../../app/feature_policy.dart';
import '../commerce/pro_entry.dart';
import '../../l10n/app_strings.dart';

class AudioConfigurePage extends StatefulWidget {
  const AudioConfigurePage({
    super.key,
    required this.session,
    required this.onStart,
    this.reviewedPreset,
  });
  final ConverterSession session;
  final PresetResolution? reviewedPreset;
  final Future<void> Function(AudioConversionPlan) onStart;
  @override
  State<AudioConfigurePage> createState() => _AudioConfigurePageState();
}

class _AudioConfigurePageState extends State<AudioConfigurePage> {
  late Future<EngineInfo> _capabilities;
  late AudioTarget _target;
  MediaEdits _edits = const MediaEdits();
  SelectedSource? _editingSource;
  PresetResolution? _appliedPreset;
  AudioSettings? _audioSettings;
  String? _formatNotice;
  bool _starting = false;
  bool _confirmingDiscard = false;
  bool _discarding = false;
  String? _error;
  // Defaults the page opened with (a reviewed preset seed is not an edit).
  late AudioTarget _baselineTarget;
  MediaEdits _baselineEdits = const MediaEdits();
  String _baselineSettings = 'null';

  @override
  void initState() {
    super.initState();
    _target = widget.session.preferredAudioTarget;
    if (_target == AudioTarget.wav &&
        !widget.session.features.allows(AppFeature.wav)) {
      _target = AudioTarget.mp3;
    }
    if (_target == AudioTarget.wav) {
      _audioSettings = AudioSettings(target: _target);
    }
    _editingSource = widget.session.source;
    if (widget.reviewedPreset case final applied?) {
      if (applied.canApply && applied.request?.audioTarget != null) {
        _applyPreset(applied);
      }
    }
    _captureBaseline();
    _capabilities = _loadCapabilities();
  }

  void _captureBaseline() {
    _baselineTarget = _target;
    _baselineEdits = _edits;
    _baselineSettings = jsonEncode(_audioSettings?.toJson());
  }

  /// Unsaved edits: a trim range or output format differing from the opening
  /// defaults, or changed/applied audio settings.
  bool get _hasChanges =>
      _edits != _baselineEdits ||
      _target != _baselineTarget ||
      jsonEncode(_audioSettings?.toJson()) != _baselineSettings;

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
                seed.request?.audioTarget == null ||
                !widget.session.features.allows(AppFeature.savedPresets) ||
                !identical(seed.source, widget.session.source))) {
      throw const MediaFailure(MediaError.inputUnavailable);
    }
    return widget.session.engine.initialize();
  }

  bool _matchesPreset(AudioConversionPlan plan) {
    final applied = _appliedPreset?.preset;
    if (applied == null || applied.builtIn) return plan.presetSnapshot == null;
    return plan.presetSnapshot?.id == applied.id &&
        plan.presetSnapshot?.version == applied.version;
  }

  bool _matchesReviewed(AudioConversionPlan plan) =>
      plan.matches(widget.session.source) &&
      plan.target == _target &&
      plan.edits == _edits &&
      _matchesPreset(plan) &&
      jsonEncode(plan.settings?.toJson()) ==
          jsonEncode(_audioSettings?.toJson());

  Future<void> _start(AudioConversionPlan plan) async {
    // A rendered button can survive a same-frame source or format change.
    if (_starting || widget.session.isBusy || !_matchesReviewed(plan)) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      await widget.onStart(plan);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Audio conversion could not start. Try again or choose another file.',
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
      if (_audioSettings != null) {
        _audioSettings = AudioSettings.fromJson({
          ..._audioSettings!.toJson(),
          'edits': edits.toJson(),
        });
      }
      _appliedPreset = null;
      _error = null;
    });
  }

  Future<void> _presets(
    AudioConversionPlan reviewed, {
    bool save = false,
  }) async {
    if (_starting || widget.session.isBusy || !_matchesReviewed(reviewed)) {
      return;
    }
    final applied = await showPresetManager(
      context,
      session: widget.session,
      reviewedRequest: reviewed.request,
      reviewedSource: reviewed.source,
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
    _audioSettings = applied.request!.audioSettings;
    _edits = applied.request!.edits;
    _target = applied.request!.audioTarget!;
    _error = null;
  }

  Future<void> _reviewPro(AudioConversionPlan reviewed) async {
    if (!mounted ||
        _starting ||
        widget.session.isBusy ||
        !_matchesReviewed(reviewed)) {
      return;
    }
    await showProPlans(
      context,
      session: widget.session,
      reviewedSource: reviewed.source,
    );
  }

  void _changeTarget(AudioTarget target, SelectedSource reviewed) {
    if (!mounted ||
        _starting ||
        widget.session.isBusy ||
        !identical(reviewed, widget.session.source) ||
        (target == AudioTarget.wav &&
            !widget.session.features.allows(AppFeature.wav)) ||
        target == _target) {
      return;
    }
    setState(() {
      final previous = _audioSettings;
      var bitrate = previous?.bitrate;
      var sampleRate = previous?.sampleRate;
      _formatNotice = null;
      if (target == AudioTarget.wav) {
        bitrate = null;
        _formatNotice =
            'WAV uses 16-bit PCM. Bitrate does not apply and was cleared.';
      } else if (_target == AudioTarget.wav) {
        bitrate = 128000;
        _formatNotice =
            'Lossy audio bitrate reset to 128 kb/s for ${target.extension.toUpperCase()}.';
      } else if (target == AudioTarget.mp3 &&
          previous?.sampleRate != null &&
          previous!.sampleRate! <= 24000 &&
          (bitrate ?? 128000) > 160000) {
        bitrate = 128000;
        _formatNotice = 'Bitrate reset to 128 kb/s for this MP3 sample rate.';
      }
      if (target == AudioTarget.m4a && bitrate != null) {
        final sourceAudio = widget.session.source?.media.streams
            .where((s) => s.type == 'audio')
            .firstOrNull;
        var rate = sampleRate ?? sourceAudio?.sampleRate;
        final channels = previous?.channels ?? sourceAudio?.channels;
        if (rate != null &&
            channels != null &&
            channels > 0 &&
            bitrate > rate * channels * 6) {
          if (rate * channels * 6 < 64000) {
            sampleRate = 16000;
            rate = 16000;
          }
          final compatible =
              AudioSettings.bitrates
                  .where((b) => b <= rate! * channels * 6)
                  .toList()
                ..sort();
          bitrate = compatible.contains(128000) ? 128000 : compatible.last;
          _formatNotice =
              'AAC bitrate reset to ${bitrate ~/ 1000} kb/s${sampleRate != previous?.sampleRate ? ' and sample rate to $sampleRate Hz' : ''} for compatible audio settings.';
        }
      }
      _audioSettings = previous == null && target != AudioTarget.wav
          ? null
          : AudioSettings(
              target: target,
              bitrate: bitrate,
              sampleRate: sampleRate,
              channels: previous?.channels,
              edits: _edits,
            );
      _target = target;
      _appliedPreset = null;
      _error = null;
    });
  }

  Future<void> _advanced(AudioConversionPlan reviewed) async {
    if (_starting ||
        widget.session.isBusy ||
        !_matchesReviewed(reviewed) ||
        !widget.session.features.allows(AppFeature.advancedAudio)) {
      return;
    }
    final settings = await showAdvancedAudioSettings(
      context,
      value: _audioSettings ?? AudioSettings(target: _target, edits: _edits),
      source: reviewed.source.media,
    );
    if (!mounted ||
        settings == null ||
        _starting ||
        widget.session.isBusy ||
        !_matchesReviewed(reviewed)) {
      return;
    }
    try {
      final capabilities = await _capabilities;
      if (!mounted ||
          _starting ||
          widget.session.isBusy ||
          !_matchesReviewed(reviewed)) {
        return;
      }
      AudioConversionPlan.create(
        source: reviewed.source,
        capabilities: capabilities,
        target: reviewed.target,
        settings: settings,
      );
      if (!mounted ||
          _starting ||
          widget.session.isBusy ||
          !_matchesReviewed(reviewed)) {
        return;
      }
      setState(() {
        _audioSettings = settings;
        _appliedPreset = null;
        _error = null;
        _formatNotice = null;
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is MediaFailure
              ? error.message
              : 'These audio settings are not compatible with this file.',
        );
      }
    }
  }

  /// "≈ 3.1 MB · MP3 · 128 kb/s · 3:12": exactly what Start produces. The
  /// sample rate and channel layout appear only when Advanced audio or a
  /// preset sets them, not for WAV's built-in 48 kHz stereo default.
  String _barSummary(AudioConversionPlan plan) {
    final settings = plan.settings;
    final encoding = plan.target == AudioTarget.wav
        ? context.tr('16-bit PCM')
        : '${(settings?.bitrate ?? AudioConversionPlan.bitrate) ~/ 1000} kb/s';
    final rate = settings?.sampleRate;
    final channels = settings?.channels;
    return [
      '≈ ${mediaSize(plan.estimatedBytes, context.numbers)}',
      plan.target.extension.toUpperCase(),
      encoding,
      if (rate != null) '$rate Hz',
      if (channels != null) channels == 1 ? 'mono' : 'stereo',
      shortTime(plan.edits.outputDuration(plan.source.media.duration)),
    ].join(' · ');
  }

  /// Each format's estimate, computed the same way as the reviewed plan.
  /// Rows whose plan cannot be built show no estimate.
  String? _estimate(
    AudioTarget target,
    AudioConversionPlan? plan,
    SelectedSource? source,
    EngineInfo? capabilities,
  ) {
    if (plan != null && plan.target == target) {
      return '≈ ${mediaSize(plan.estimatedBytes, context.numbers)}';
    }
    if (source == null || capabilities == null) return null;
    try {
      final estimate = AudioConversionPlan.create(
        source: source,
        capabilities: capabilities,
        target: target,
        edits: _edits,
      );
      return '≈ ${mediaSize(estimate.estimatedBytes, context.numbers)}';
    } catch (_) {
      return null;
    }
  }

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
          title: Text(context.tr('Extract audio'))
              .nativeUiId(NativeUiIds.audioConfigureRoute),
        ),
        body: SafeArea(
          child: FutureBuilder<EngineInfo>(
            future: _capabilities,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return PageContent(
                  children: [
                    LinearProgressIndicator(
                      semanticsLabel: context.tr('Checking audio choices'),
                    ),
                  ],
                );
              }
              AudioConversionPlan? plan;
              Object? error = snapshot.error;
              if (error == null) {
                try {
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
                    _audioSettings = _target == AudioTarget.wav
                        ? AudioSettings(target: _target)
                        : null;
                    _formatNotice = null;
                    _captureBaseline();
                  }
                  plan = AudioConversionPlan.create(
                    source: source,
                    capabilities: snapshot.data!,
                    target: _target,
                    edits: _edits,
                    settings: _audioSettings,
                    presetSnapshot: _appliedPreset?.preset.builtIn == false
                        ? _appliedPreset?.snapshot
                        : null,
                  );
                } catch (failure) {
                  error = failure;
                }
              }
              final source = widget.session.source;
              final disabled = _starting || widget.session.isBusy;
              return Scaffold(
                bottomNavigationBar: plan == null
                    ? null
                    : SetupBar(
                        actionIdentifier: NativeUiIds.input(
                          plan.source.input.attempt,
                          'start',
                        ),
                        label: _starting
                            ? context.tr('Starting…')
                            : context.tr('Extract audio'),
                        summary: _barSummary(plan),
                        onPressed: disabled ? null : () => _start(plan!),
                        disabledReason: startDisabledReason(
                          context,
                          widget.session,
                          starting: _starting,
                        ),
                        disabledReasonIdentifier: NativeUiIds.input(
                          plan.source.input.attempt,
                          'start-reason',
                        ),
                      ),
                body: PageContent.media(
                  primary: [
                    if (source != null && source.media.hasAudio) ...[
                      // The result has no picture: a compact player and the
                      // trim strip replace the video frame.
                      MediaPreview(
                        session: widget.session,
                        source: source,
                        edits: _edits,
                        enabled: !disabled,
                        audioOnly: true,
                        showTrim: true,
                        inputAttempt: source.input.attempt,
                        onEditsChanged: disabled
                            ? null
                            : (edits) => _changeEdits(edits, source),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (source != null) ...[
                      SourceSummaryCard(
                        source: source,
                        fallbackName: context.tr('Selected media'),
                        compact: true,
                      ),
                    ],
                    if (source != null && source.media.hasAudio)
                      MediaEditControls(
                        inputAttempt: source.input.attempt,
                        duration: source.media.duration,
                        value: _edits,
                        audioOnly: true,
                        showTrim: false,
                        onChanged: disabled
                            ? null
                            : (edits) => _changeEdits(edits, source),
                      ),
                    const SizedBox(height: 16),
                  ],
                  secondary: [
                    if (error != null) ...[
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          error is MediaFailure
                              ? error.message
                              : context.tr(
                                  'Audio choices could not be checked. Try again.',
                                ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: disabled
                            ? null
                            : () => setState(
                                () => _capabilities = _loadCapabilities(),
                              ),
                        child: Text(context.tr('Check again')),
                      ),
                    ],
                    ChoiceList<AudioTarget>(
                      header: context.tr('Format'),
                      selected: _target,
                      identifierFor: source == null
                          ? null
                          : (target) => NativeUiIds.inputFormat(
                              source.input.attempt,
                              target.name,
                            ),
                      onChanged: disabled || source == null
                          ? null
                          : (target) {
                              if (target == AudioTarget.wav &&
                                  !widget.session.features.allows(
                                    AppFeature.wav,
                                  )) {
                                final reviewed = plan;
                                if (reviewed != null &&
                                    snapshot.data?.encoders.contains(
                                          target.encoder,
                                        ) ==
                                        true) {
                                  _reviewPro(reviewed);
                                }
                                return;
                              }
                              _changeTarget(target, source);
                            },
                      items: [
                        for (final target in AudioTarget.values.where(
                          (target) =>
                              target != AudioTarget.wav ||
                              widget.session.features.allows(AppFeature.wav) ||
                              widget.session.commerce != null,
                        ))
                          ChoiceItem(
                            value: target,
                            title: target.extension.toUpperCase(),
                            detail: _estimate(
                              target,
                              plan,
                              source,
                              snapshot.data,
                            ),
                            icon:
                                target == AudioTarget.wav &&
                                    !widget.session.features.allows(
                                      AppFeature.wav,
                                    )
                                ? Icons.lock_outline
                                : null,
                            unavailable:
                                target == AudioTarget.wav &&
                                    !widget.session.features.allows(
                                      AppFeature.wav,
                                    ) &&
                                    (plan == null ||
                                        snapshot.data?.encoders.contains(
                                              target.encoder,
                                            ) !=
                                            true)
                                ? context.tr(
                                    'WAV is unavailable for this file or device',
                                  )
                                : null,
                            badge: switch (target) {
                              AudioTarget.mp3 => ChoiceBadge.recommended,
                              // A locked WAV row is sold only where this file
                              // and device could actually produce it.
                              AudioTarget.wav
                                  when !widget.session.features.allows(
                                        AppFeature.wav,
                                      ) &&
                                      plan != null &&
                                      snapshot.data?.encoders.contains(
                                            target.encoder,
                                          ) ==
                                          true =>
                                ChoiceBadge.pro,
                              _ => null,
                            },
                            description: [
                              switch (target) {
                                AudioTarget.mp3 => context.tr(
                                  'Plays everywhere',
                                ),
                                AudioTarget.m4a => context.tr(
                                  'AAC, great on Apple devices',
                                ),
                                AudioTarget.wav => context.tr(
                                  'Uncompressed, for editing',
                                ),
                              },
                              if (target == _target && _formatNotice != null)
                                context.trComposed(_formatNotice!),
                            ].join('\n'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (plan != null) ...[
                      if (_appliedPreset != null &&
                          widget.session.features.allows(
                            AppFeature.savedPresets,
                          ))
                        Text(
                          context.tr('Preset: {0}', [
                            _appliedPreset!.preset.displayName(
                              AppStrings.of(context),
                            ),
                          ]),
                        ),
                      if (widget.session.features.allows(
                            AppFeature.savedPresets,
                          ) ||
                          widget.session.features.allows(
                            AppFeature.advancedAudio,
                          ) ||
                          widget.session.commerce != null) ...[
                        SetupSection(
                          title: context.tr('Options'),
                          children: [
                            if (widget.session.features.allows(
                              AppFeature.advancedAudio,
                            ))
                              SetupActionRow(
                                label: context.tr('Advanced audio'),
                                description: context.tr(
                                  'Bitrate, sample rate, channels',
                                ),
                                icon: Icons.tune,
                                onPressed: disabled
                                    ? null
                                    : () => _advanced(plan!),
                              )
                            else if (widget.session.commerce != null)
                              SetupActionRow(
                                label: context.tr('Advanced audio'),
                                description: context.tr(
                                  'Bitrate, sample rate, channels',
                                ),
                                icon: Icons.tune,
                                pro: true,
                                onPressed: disabled || !_matchesReviewed(plan)
                                    ? null
                                    : () => _reviewPro(plan!),
                              ),
                            // One row: the presets page both applies a saved
                            // preset and saves the reviewed settings.
                            if (widget.session.features.allows(
                              AppFeature.savedPresets,
                            ))
                              SetupActionRow(
                                label: context.tr('Presets'),
                                description: context.tr('Use or save settings'),
                                icon: Icons.bookmark_outline,
                                identifier: NativeUiIds.input(
                                  plan.source.input.attempt,
                                  'presets',
                                ),
                                onPressed: disabled
                                    ? null
                                    : () => _presets(plan!),
                              )
                            else if (widget.session.commerce != null)
                              SetupActionRow(
                                label: context.tr('Presets'),
                                description: context.tr('Use or save settings'),
                                icon: Icons.bookmark_outline,
                                identifier: NativeUiIds.input(
                                  plan.source.input.attempt,
                                  'presets',
                                ),
                                pro: true,
                                onPressed: disabled || !_matchesReviewed(plan)
                                    ? null
                                    : () => _reviewPro(plan!),
                              ),
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (plan.target == AudioTarget.wav) ...[
                        _Note(
                          icon: Icons.warning_amber_rounded,
                          text: context.tr(
                            'WAV is uncompressed, so the file is much larger.',
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      _Note(
                        icon: Icons.info_outline,
                        text: context.tr(
                          'Only the sound is kept, no video or cover art. Your original stays unchanged.',
                        ),
                      ),
                    ],
                    if (_error != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(context.trComposed(_error!)),
                      ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: disabled
                            ? null
                            : () => Navigator.pop(context),
                        child: Text(context.tr('Choose another file')),
                      ),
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

/// A short muted line with a leading icon, used for the page's footnotes.
class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return MergeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(child: Icon(icon, size: 18, color: color)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
