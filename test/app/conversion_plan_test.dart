import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  const capabilities = EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: {'h264_mediacodec', 'aac'},
    externalLibraries: [],
  );
  SelectedSource source(List<MediaStreamInfo> streams) => SelectedSource(
    StagedInput(
      attempt: 'test-source',
      kind: InputKind.files,
      file: File('/private/source.media'),
      bytes: 128000000,
      sha256: 'a' * 64,
    ),
    MediaInfo(
      format: 'mov',
      duration: const Duration(seconds: 10),
      streams: streams,
    ),
  );
  ConversionPlan plan(SelectedSource selection) => ConversionPlan.mp4(
    source: selection,
    capabilities: capabilities,
    encoder: VideoEncoder.mediaCodec,
  );

  test('portrait output preserves aspect and never upscales', () {
    final selected = source([
      const MediaStreamInfo(
        type: 'video',
        codec: 'h264',
        frameRate: 30,
        pixelFormat: 'yuv420p',
        width: 480,
        height: 640,
      ),
    ]);
    final result = plan(selected);
    expect(result.video.width, 480);
    expect(result.video.height, 640);
    expect(result.video.audioBitrate, 0);
    expect(result.matches(selected), isTrue);
    expect(result.matches(source(selected.media.streams)), isFalse);
  });
  test('HDR is tone mapped; unsupported Dolby Vision is rejected before start', () {
    expect(
      plan(
        source([
          const MediaStreamInfo(
            type: 'video',
            codec: 'hevc',
            frameRate: 30,
            pixelFormat: 'yuv420p10le',
            width: 1920,
            height: 1080,
            colorTransfer: 'smpte2084',
          ),
        ]),
      ).video.toneMapsHdr,
      isTrue,
    );
    expect(
      () => plan(
        source([
          const MediaStreamInfo(
            type: 'video',
            codec: 'hevc',
            frameRate: 30,
            pixelFormat: 'yuv420p10le',
            width: 1920,
            height: 1080,
            dolbyVision: true,
            dolbyVisionProfile: 5,
            dolbyVisionCompatibility: 0,
          ),
        ]),
      ),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.code,
          'code',
          MediaError.unsupportedHdr,
        ),
      ),
    );
  });
  test(
    'audio-only and uncertified video codecs cannot produce an MP4 plan',
    () {
      expect(
        () =>
            plan(source([const MediaStreamInfo(type: 'audio', codec: 'aac')])),
        throwsA(
          isA<MediaFailure>().having((e) => e.code, 'code', MediaError.noVideo),
        ),
      );
      expect(
        () => plan(
          source([
            const MediaStreamInfo(
              type: 'video',
              codec: 'av1',
              width: 1920,
              height: 1080,
            ),
          ]),
        ),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.unsupportedProfile,
          ),
        ),
      );
    },
  );
  test('missing audio encoder blocks a video with audio before processing', () {
    final selected = source([
      const MediaStreamInfo(
        type: 'video',
        codec: 'h264',
        frameRate: 30,
        pixelFormat: 'yuv420p',
        width: 1920,
        height: 1080,
      ),
      const MediaStreamInfo(type: 'audio', codec: 'aac'),
    ]);
    expect(
      () => ConversionPlan.mp4(
        source: selected,
        capabilities: const EngineInfo(
          ffmpegVersion: 'test',
          wrapperVersion: 'test',
          encoders: {'h264_mediacodec'},
          externalLibraries: [],
        ),
        encoder: VideoEncoder.mediaCodec,
      ),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.code,
          'code',
          MediaError.unsupportedEncoder,
        ),
      ),
    );
  });
}
