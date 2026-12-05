import 'dart:convert';

import 'package:flutter/material.dart';

import '../../shared/review_page_route.dart';

import '../../shared/widgets/page_heading.dart';
import '../../app/converter_session.dart';
import '../../media/media_engine.dart';
import '../../shared/media_labels.dart';
import '../../shared/widgets/page_content.dart';
import 'audio_conversion_plan.dart';
import 'setup_bar.dart';
import 'source_summary_card.dart';
import 'setup_section.dart';
import 'choice_list.dart';
import '../../shared/media_edit_labels.dart';
import 'media_edit_controls.dart';
import 'media_preview.dart';
import 'preset_actions.dart';
import 'advanced_audio_controls.dart';
import '../../profiles/preset_resolver.dart';
import '../../app/feature_policy.dart';
import '../commerce/pro_entry.dart';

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
  String? _error;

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
    _capabilities = _loadCapabilities();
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

  String _outputDescription(AudioConversionPlan plan) {
    final settings = plan.settings;
    final format = plan.target.extension.toUpperCase();
    final encoding = plan.target == AudioTarget.wav
        ? '16-bit PCM'
        : '${(settings?.bitrate ?? 128000) ~/ 1000} kb/s';
    final rate = settings?.outputSampleRate;
    final channels = settings?.outputChannels;
    return '$format · $encoding${rate == null ? '' : ' · $rate Hz'}${channels == null
        ? ''
        : channels == 1
        ? ' · mono'
        : ' · stereo'} · ${editTime(plan.edits.outputDuration(plan.source.media.duration))}';
  }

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
          title: const Text('Extract audio'),
        ),
        body: SafeArea(
          child: FutureBuilder<EngineInfo>(
            future: _capabilities,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const PageContent(
                  children: [
                    LinearProgressIndicator(
                      semanticsLabel: 'Checking audio choices',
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
                        label: _starting ? 'Starting…' : 'Extract audio',
                        summary:
                            'Estimated size: ${mediaSize(plan.estimatedBytes)}',
                        onPressed: disabled ? null : () => _start(plan!),
                      ),
                body: PageContent(
                  children: [
                    if (source != null && source.media.hasAudio) ...[
                      MediaPreview(
                        session: widget.session,
                        source: source,
                        edits: _edits,
                        enabled: !disabled,
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (source != null) ...[
                      SourceSummaryCard(
                        source: source,
                        fallbackName: 'Selected media',
                        compact: true,
                      ),
                      const SizedBox(height: 8),
                    ],
                    PageHeading(
                      'Take the sound with you.',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 16),
                    if (source != null && source.media.hasAudio) ...[
                      MediaEditControls(
                        inputAttempt: source.input.attempt,
                        duration: source.media.duration,
                        value: _edits,
                        audioOnly: true,
                        onChanged: disabled
                            ? null
                            : (edits) => _changeEdits(edits, source),
                      ),
                      const SizedBox(height: 24),
                    ],
                    if (error != null) ...[
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          error is MediaFailure ? error.message : 'Audio choices could not be checked. Try again.',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: disabled
                            ? null
                            : () => setState(
                                () => _capabilities = _loadCapabilities(),
                              ),
                        child: const Text('Check again'),
                      ),
                    ],
                    ChoiceList<AudioTarget>(
                      header: 'Format',
                      selected: _target,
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
                            title: switch (target) {
                              AudioTarget.mp3 => 'MP3 · widely supported',
                              AudioTarget.m4a => 'M4A · AAC audio',
                              AudioTarget.wav =>
                                widget.session.features.allows(AppFeature.wav)
                                    ? 'WAV · uncompressed PCM'
                                    : 'WAV · Pro',
                            },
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
                                ? 'WAV is unavailable for this file or device'
                                : null,
                            description: [
                              switch (target) {
                                AudioTarget.mp3 => 'Plays on most devices',
                                AudioTarget.m4a => 'Compact AAC audio',
                                AudioTarget.wav =>
                                  widget.session.features.allows(AppFeature.wav)
                                      ? 'Uncompressed audio'
                                      : 'Review Pro plans for uncompressed PCM audio',
                              },
                              if (target == _target && _formatNotice != null)
                                _formatNotice!,
                            ].join('\n'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Convert an audio file, or extract audio from a video.',
                    ),
                    const SizedBox(height: 24),
                    if (plan != null) ...[
                      SetupSection(
                        title: 'Output',
                        children: [
                          SetupValueRow(
                            label: 'Audio',
                            value: _outputDescription(plan),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (_appliedPreset != null &&
                          widget.session.features.allows(
                            AppFeature.savedPresets,
                          ))
                        Text('Preset: ${_appliedPreset!.preset.name}'),
                      if (widget.session.features.allows(
                            AppFeature.savedPresets,
                          ) ||
                          widget.session.features.allows(
                            AppFeature.advancedAudio,
                          ) ||
                          widget.session.commerce != null) ...[
                        SetupSection(
                          title: 'Options',
                          children: [
                            if (widget.session.features.allows(
                              AppFeature.advancedAudio,
                            ))
                              SetupActionRow(
                                label: 'Advanced audio',
                                description:
                                    'Bitrate, sample rate and channels',
                                icon: Icons.tune,
                                onPressed: disabled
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
                                onPressed: disabled
                                    ? null
                                    : () => _presets(plan!),
                              ),
                              SetupActionRow(
                                label: 'Save as preset',
                                description: 'Reuse these settings next time',
                                icon: Icons.bookmark_add_outlined,
                                onPressed: disabled
                                    ? null
                                    : () => _presets(plan!, save: true),
                              ),
                            ],
                            if (widget.session.commerce != null) ...[
                              if (!widget.session.features.allows(
                                AppFeature.advancedAudio,
                              ))
                                SetupActionRow(
                                  label: 'Advanced audio · Pro',
                                  description: 'Review plans for bitrate, sample rate and channel controls',
                                  icon: Icons.lock_outline,
                                  onPressed: disabled || !_matchesReviewed(plan)
                                      ? null
                                      : () => _reviewPro(plan!),
                                ),
                              if (!widget.session.features.allows(
                                AppFeature.savedPresets,
                              )) ...[
                                SetupActionRow(
                                  label: 'Use preset · Pro',
                                  description: 'Review plans to reuse saved audio settings',
                                  icon: Icons.lock_outline,
                                  onPressed: disabled || !_matchesReviewed(plan)
                                      ? null
                                      : () => _reviewPro(plan!),
                                ),
                                SetupActionRow(
                                  label: 'Save as preset · Pro',
                                  description: 'Review plans to save these audio settings for next time',
                                  icon: Icons.lock_outline,
                                  onPressed: disabled || !_matchesReviewed(plan)
                                      ? null
                                      : () => _reviewPro(plan!),
                                ),
                              ],
                            ],
                          ],
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (plan.target == AudioTarget.wav)
                        const Text(
                          'WAV has no lossy compression. Its PCM data can make a much larger file.',
                        ),
                      Text(
                        'Estimated size: ${mediaSize(plan.estimatedBytes)}. Actual size may differ.',
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'The selected range of the first audio track is converted. Video, cover artwork and other tracks are left out.',
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'A new audio file is kept in this app. Save to Files or share it after conversion. Your original stays unchanged.',
                      ),
                    ],
                    if (_error != null)
                      Semantics(liveRegion: true, child: Text(_error!)),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: disabled ? null : () => Navigator.pop(context),
                      child: const Text('Choose another file'),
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
