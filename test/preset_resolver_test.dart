import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_resolver.dart';
import 'package:video_converter/profiles/saved_preset.dart';

import 'support/session_fixture.dart';

void main() {
  late SessionFixture fixture;
  setUp(() async {
    fixture = await SessionFixture.create();
    await fixture.session.acquire(InputKind.files);
  });
  tearDown(() => fixture.dispose());
  const resolver = PresetResolver(FeaturePolicy(internalProEnabled: true));
  Future<PresetResolution> resolve(
    SavedPreset preset, {
    EngineInfo? engine,
  }) async => resolver.resolve(
    preset: preset,
    source: fixture.session.source!,
    capabilities: engine ?? await fixture.engine.initialize(),
    encoder: VideoEncoder.videoToolbox,
  );

  test(
    'applying resolves current device encoder without changing saved settings',
    () async {
      final preset = SavedPreset.fromReviewed(
        id: 'preset-flip',
        name: 'Flip',
        request: const JobRequest.video(
          VideoSettings(
            encoder: VideoEncoder.mediaCodec,
            edits: MediaEdits(flipHorizontal: true),
          ),
        ),
      );
      final resolved = await resolve(preset);
      expect(resolved.canApply, isTrue);
      expect(
        resolved.request!.videoSettings!.encoder,
        VideoEncoder.videoToolbox,
      );
      expect(preset.request.videoSettings!.encoder, isNull);
      expect(resolved.snapshot!.version, 1);
      expect(resolved.snapshot!.request.edits.flipHorizontal, isTrue);
    },
  );

  test('unsupported values are listed before application and never silently changed', () async {
    final preset = SavedPreset.fromReviewed(
      id: 'preset-future',
      name: 'High quality',
      request: const JobRequest.video(
        VideoSettings(
          maxLongEdge: 3840,
          maxShortEdge: 2160,
          frameRate: 60,
          audioBitrate: 512000,
          edits: MediaEdits(trimEnd: Duration(hours: 2)),
        ),
      ),
    );
    final result = await resolve(preset);
    expect(result.canApply, isFalse);
    expect(result.request, isNull);
    expect(result.snapshot, isNull);
    expect(result.unsupported.length, 4);
    expect(result.unsupported.join(' '), contains('60 fps'));
    expect(preset.request.videoSettings!.frameRate, 60);
  });

  test(
    'quality presets resolve again for each source, not a prior source bitrate',
    () async {
      final preset = SavedPreset.fromReviewed(
        id: 'preset-small',
        name: 'For messages',
        request: const JobRequest.video(VideoSettings(videoBitrate: 999999)),
        quality: CompressionPreset.smaller,
      );
      final result = await resolve(preset);
      expect(result.canApply, isTrue);
      expect(result.request!.videoSettings!.maxShortEdge, 480);
      expect(result.request!.videoSettings!.videoBitrate, isNot(999999));
      expect(preset.request.videoSettings!.videoBitrate, 2000000);
    },
  );

  test(
    'built-ins remain free while custom preset application is gated',
    () async {
      const closed = PresetResolver(FeaturePolicy());
      final builtIn = SavedPreset.builtIns.first;
      final custom = SavedPreset.fromReviewed(
        id: 'preset-x',
        name: 'Custom',
        request: builtIn.request,
      );
      final engine = await fixture.engine.initialize();
      expect(
        closed
            .resolve(
              preset: builtIn,
              source: fixture.session.source!,
              capabilities: engine,
              encoder: VideoEncoder.mediaCodec,
            )
            .canApply,
        isTrue,
      );
      expect(
        closed
            .resolve(
              preset: custom,
              source: fixture.session.source!,
              capabilities: engine,
              encoder: VideoEncoder.mediaCodec,
            )
            .canApply,
        isFalse,
      );
      expect(fixture.engine.videoCount, 0);
    },
  );
}
