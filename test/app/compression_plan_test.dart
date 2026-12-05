import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/selected_source.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';

const _capabilities = EngineInfo(
  ffmpegVersion: 'test',
  wrapperVersion: 'test',
  encoders: {'h264_mediacodec', 'h264_videotoolbox', 'aac'},
  externalLibraries: [],
);

SelectedSource _source({
  int bytes = 20000000,
  int width = 1920,
  int height = 1080,
  int rotation = 0,
  double sar = 1,
  double fps = 30,
  bool audio = true,
  bool hdr = false,
  bool dolbyVision = false,
  Duration duration = const Duration(seconds: 20),
}) => SelectedSource(
  StagedInput(
    attempt: 'test-compression',
    kind: InputKind.files,
    file: File('/private/source.media'),
    bytes: bytes,
    sha256: 'a' * 64,
  ),
  MediaInfo(
    format: 'mp4',
    duration: duration,
    streams: [
      MediaStreamInfo(
        type: 'video',
        codec: 'h264',
        pixelFormat: 'yuv420p',
        width: width,
        height: height,
        rotation: rotation,
        sampleAspectRatio: sar,
        frameRate: fps,
        colorTransfer: hdr ? 'smpte2084' : null,
        dolbyVision: dolbyVision,
      ),
      if (audio) const MediaStreamInfo(type: 'audio', codec: 'aac'),
    ],
  ),
);

ConversionPlan _plan(SelectedSource source, CompressionPreset preset) =>
    ConversionPlan.compress(
      source: source,
      capabilities: _capabilities,
      encoder: VideoEncoder.mediaCodec,
      preset: preset,
    );

void main() {
  test('presets offer ordered output bounds and estimates without changing normal MP4 settings', () {
    final source = _source();
    final plans = CompressionPreset.values
        .map((preset) => _plan(source, preset))
        .toList();
    expect(plans.map((p) => p.video.height), [480, 720, 1080]);
    expect(plans[0].video.videoBitrate, lessThan(plans[1].video.videoBitrate));
    expect(plans[1].video.videoBitrate, lessThan(plans[2].video.videoBitrate));
    expect(plans[0].estimatedBytes, lessThan(plans[1].estimatedBytes));
    expect(plans[1].estimatedBytes, lessThan(plans[2].estimatedBytes));
    expect(
      plans.every(
        (p) =>
            p.video.settings.targetBytes == null &&
            !p.video.settings.softwareEncoder,
      ),
      isTrue,
    );
    final normal = ConversionPlan.mp4(
      source: source,
      capabilities: _capabilities,
      encoder: VideoEncoder.mediaCodec,
    );
    expect(normal.video.videoBitrate, 2000000);
    expect(normal.compressionPreset, isNull);
  });

  test(
    'rotation and anamorphic display geometry retain aspect and never upscale',
    () {
      for (final preset in CompressionPreset.values) {
        final portrait = _plan(_source(rotation: 90), preset).video;
        expect(portrait.height, greaterThan(portrait.width));
        expect(portrait.width / portrait.height, closeTo(9 / 16, .003));
        final anamorphic = _plan(
          _source(width: 720, height: 576, sar: 16 / 15),
          preset,
        ).video;
        expect(anamorphic.width / anamorphic.height, closeTo(4 / 3, .003));
        expect(anamorphic.width, lessThanOrEqualTo(768));
        expect(anamorphic.height, lessThanOrEqualTo(576));
        final small = _plan(
          _source(width: 320, height: 240, fps: 15),
          preset,
        ).video;
        expect((small.width, small.height, small.frameRate), (320, 240, 15));
      }
    },
  );

  test(
    'source bitrate budget avoids a fixed high rate and omits absent audio',
    () {
      final source = _source(bytes: 1000000, audio: false);
      final smaller = _plan(source, CompressionPreset.smaller);
      final higher = _plan(source, CompressionPreset.higherQuality);
      expect(smaller.video.audioBitrate, 0);
      expect(smaller.estimatedBytes, lessThan(source.input.bytes));
      expect(higher.estimatedBytes, lessThan(source.input.bytes));
      expect(smaller.estimatedBytes, lessThan(higher.estimatedBytes));
      expect(smaller.matches(source), isTrue);
      expect(smaller.matches(_source(bytes: 1000000, audio: false)), isFalse);
    },
  );

  test('compact inputs respect the encoding floor rather than promise impossible reduction', () {
    final source = _source(bytes: 100, width: 16, height: 16);
    final plan = _plan(source, CompressionPreset.smaller);
    expect(plan.video.videoBitrate, VideoPlan.minimumVideoBitrate);
    expect(plan.estimatedBytes, greaterThan(source.input.bytes));
  });

  test(
    'invalid duration and unsupported Dolby Vision fail before a compression request can start',
    () {
      expect(
        () =>
            _plan(_source(duration: Duration.zero), CompressionPreset.balanced),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.invalidMedia,
          ),
        ),
      );
      expect(
        () => _plan(_source(dolbyVision: true), CompressionPreset.balanced),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.unsupportedHdr,
          ),
        ),
      );
      expect(
        _plan(
          _source(hdr: true),
          CompressionPreset.balanced,
        ).video.toneMapsHdr,
        isTrue,
      );
    },
  );
}
