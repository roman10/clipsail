import '../app/feature_policy.dart';
import '../features/configure/conversion_plan.dart';
import '../features/configure/audio_conversion_plan.dart';
import '../features/configure/source_profile.dart';
import '../inputs/selected_source.dart';
import '../jobs/job_record.dart';
import '../media/media_engine.dart';
import 'saved_preset.dart';

class PresetResolution {
  PresetResolution._(
    this.preset,
    this.source,
    this.request,
    this.video,
    Iterable<String> unsupported,
  ) : unsupported = List.unmodifiable(unsupported);
  final SavedPreset preset;
  final SelectedSource source;
  final JobRequest? request;
  final VideoPlan? video;
  final List<String> unsupported;
  bool get canApply => request != null && unsupported.isEmpty;
  PresetSnapshot? get snapshot => canApply ? preset.snapshot(request!) : null;
}

/// Resolve for the current input and device every time. Unsupported values are
/// returned for review; a preset is never silently clamped or auto-started.
class PresetResolver {
  const PresetResolver(this.policy);
  final FeaturePolicy policy;
  PresetResolution resolve({
    required SavedPreset preset,
    required SelectedSource source,
    required EngineInfo capabilities,
    required VideoEncoder encoder,
  }) {
    final issues = <String>[];
    if (!preset.builtIn && !policy.allows(AppFeature.savedPresets)) {
      issues.add('Saved presets are not available in this build.');
    }
    final requested = preset.request;
    if (requested.audioTarget == AudioTarget.wav &&
        !policy.allows(AppFeature.wav)) {
      issues.add('WAV output is not available in this build.');
    }
    if (requested.audioSettings != null &&
        !policy.allows(AppFeature.advancedAudio)) {
      issues.add('Advanced audio settings are not available in this build.');
    }
    if ((requested.videoSettings?.advancedControls == true ||
            requested.videoSettings?.hasCustomDimensions == true) &&
        !policy.allows(AppFeature.advancedVideo)) {
      issues.add('Advanced video settings are not available in this build.');
    }
    try {
      checkSourceProfile(
        source.media,
        bytes: source.input.bytes,
        audioOnly: requested.operation == JobOperation.audio,
      );
    } on MediaFailure catch (error) {
      issues.add(error.message);
    }
    try {
      requested.edits.validateFor(
        source.media,
        audioOnly: requested.operation == JobOperation.audio,
      );
    } on MediaFailure {
      issues.add('The saved trim range or edits do not fit this file.');
    }
    if (requested.operation == JobOperation.audio) {
      if (!source.media.hasAudio) issues.add('This file has no audio track.');
      if (!capabilities.encoders.contains(requested.audioTarget!.encoder)) {
        issues.add(
          '${requested.audioTarget!.extension.toUpperCase()} encoding is unavailable on this device.',
        );
      }
    } else {
      if (source.media.video == null) {
        issues.add('This file has no video track.');
      }
      if (!capabilities.encoders.contains(encoder.name)) {
        issues.add('Video encoding is unavailable on this device.');
      }
      if (source.media.hasAudio &&
          !requested.edits.mute &&
          !capabilities.encoders.contains('aac')) {
        issues.add('AAC audio encoding is unavailable on this device.');
      }
      if (preset.quality == null) {
        final settings = requested.videoSettings!;
        final width = settings.targetWidth, height = settings.targetHeight;
        if (width != null && width > 1920 ||
            height != null && height > 1920 ||
            width != null && height != null && width > 1080 && height > 1080) {
          issues.add(
            'Custom dimensions ${width ?? 'auto'} × ${height ?? 'auto'} exceed the qualified 1920 × 1080 bounds.',
          );
        }
        final video = source.media.video;
        if (!settings.preserveAspectRatio &&
            width != null &&
            height != null &&
            video != null) {
          final sourceWidth = requested.edits.quarterTurns.isOdd
              ? video.displayHeight
              : video.displayWidth;
          final sourceHeight = requested.edits.quarterTurns.isOdd
              ? video.displayWidth
              : video.displayHeight;
          if (width > sourceWidth || height > sourceHeight) {
            issues.add(
              'Exact dimensions would upscale this file. Choose smaller dimensions or preserve its aspect ratio.',
            );
          }
        }
        if (settings.maxLongEdge > 1920 || settings.maxShortEdge > 1080) {
          issues.add(
            'Resolution ${settings.maxLongEdge} × ${settings.maxShortEdge} exceeds the qualified 1920 × 1080 bounds.',
          );
        }
        if (settings.frameRate > 30) {
          issues.add(
            '${settings.frameRate} fps exceeds the qualified 30 fps limit.',
          );
        }
        if (settings.audioBitrate < 32000 || settings.audioBitrate > 320000) {
          issues.add('Audio bitrate ${settings.audioBitrate} is unsupported.');
        }
      }
    }
    if (issues.isNotEmpty) {
      return PresetResolution._(preset, source, null, null, issues);
    }
    try {
      if (requested.operation == JobOperation.audio) {
        final audio = AudioConversionPlan.create(
          source: source,
          capabilities: capabilities,
          target: requested.audioTarget!,
          edits: requested.edits,
          settings: requested.audioSettings,
        );
        return PresetResolution._(
          preset,
          source,
          audio.request,
          null,
          const [],
        );
      }
      if (preset.quality != null) {
        final plan = ConversionPlan.compress(
          source: source,
          capabilities: capabilities,
          encoder: encoder,
          preset: preset.quality!,
          edits: requested.edits,
        );
        return PresetResolution._(
          preset,
          source,
          plan.request,
          plan.video,
          const [],
        );
      }
      final settings = VideoSettings.fromJson({
        ...requested.videoSettings!.toJson(),
        'encoder': encoder.name,
      });
      final request = JobRequest.video(settings);
      policy.requireRequest(request);
      final video = VideoPlan.create(source.media, settings, encoder);
      return PresetResolution._(preset, source, request, video, const []);
    } on MediaFailure catch (error) {
      return PresetResolution._(preset, source, null, null, [error.message]);
    }
  }
}
