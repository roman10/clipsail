import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/selected_source.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  const capabilities = EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: {'aac', 'libmp3lame'},
    externalLibraries: [],
  );
  SelectedSource source(
    List<MediaStreamInfo> streams, {
    Duration duration = const Duration(seconds: 60),
  }) => SelectedSource(
    StagedInput(
      attempt: 'test-audio',
      kind: InputKind.files,
      file: File('/private/source.media'),
      bytes: 10,
      sha256: 'a' * 64,
    ),
    MediaInfo(format: 'mov', duration: duration, streams: streams),
  );
  AudioConversionPlan plan(
    SelectedSource s, [
    AudioTarget target = AudioTarget.mp3,
  ]) => AudioConversionPlan.create(
    source: s,
    capabilities: capabilities,
    target: target,
  );
  Matcher failure(MediaError code) =>
      throwsA(isA<MediaFailure>().having((e) => e.code, 'code', code));

  test('video extraction needs only the selected audio encoder and preserves full duration', () {
    final selected = source(const [
      MediaStreamInfo(
        type: 'video',
        codec: 'hevc',
        frameRate: 30,
        pixelFormat: 'yuv420p',
        width: 1920,
        height: 1080,
      ),
      MediaStreamInfo(type: 'audio', codec: 'aac'),
    ]);
    for (final target in [AudioTarget.mp3, AudioTarget.m4a]) {
      final p = plan(selected, target);
      expect(p.request.audioTarget, target);
      expect(p.estimatedBytes, 988800);
      expect(p.matches(selected), isTrue);
      expect(p.matches(source(selected.media.streams)), isFalse);
    }
  });
  test('WAV PCM, MP3 with cover art and M4A are admitted', () {
    for (final codec in [
      'pcm_s16le',
      'pcm_s24le',
      'pcm_s32le',
      'pcm_f32le',
      'pcm_f64le',
      'mp3',
      'aac',
    ]) {
      expect(
        plan(
          source([
            MediaStreamInfo(type: 'audio', codec: codec),
            const MediaStreamInfo(
              type: 'video',
              codec: 'mjpeg',
              attachedPicture: true,
            ),
          ]),
        ).target,
        AudioTarget.mp3,
      );
    }
  });
  test('missing audio, zero duration, protection and unsupported audio are blocked; video-stream constraints do not apply', () {
    expect(
      () => plan(
        source(const [
          MediaStreamInfo(
            type: 'video',
            codec: 'h264',
            frameRate: 30,
            pixelFormat: 'yuv420p',
            width: 1920,
            height: 1080,
          ),
        ]),
      ),
      failure(MediaError.noAudio),
    );
    expect(
      () => plan(
        source(const [
          MediaStreamInfo(type: 'audio', codec: 'aac'),
        ], duration: Duration.zero),
      ),
      failure(MediaError.invalidMedia),
    );
    expect(
      () => plan(
        source(const [
          MediaStreamInfo(type: 'audio', codec: 'aac', encrypted: true),
        ]),
      ),
      failure(MediaError.protectedMedia),
    );
    // HDR / non-H.264 video streams are not decoded for audio extraction.
    for (final streams in [
      const [
        MediaStreamInfo(
          type: 'video',
          codec: 'hevc',
          frameRate: 60,
          pixelFormat: 'yuv420p10le',
          colorTransfer: 'smpte2084',
          width: 3840,
          height: 2160,
        ),
        MediaStreamInfo(type: 'audio', codec: 'aac'),
      ],
      const [
        MediaStreamInfo(type: 'video', codec: 'vp9'),
        MediaStreamInfo(type: 'audio', codec: 'aac'),
      ],
    ]) {
      expect(() => plan(source(streams)), returnsNormally);
    }
    for (final streams in [
      const [MediaStreamInfo(type: 'audio', codec: 'ac3')],
    ]) {
      expect(
        () => plan(source(streams)),
        failure(MediaError.unsupportedProfile),
      );
    }
  });
  test('missing requested encoder never silently changes the format', () {
    final s = source(const [MediaStreamInfo(type: 'audio', codec: 'aac')]);
    expect(
      () => AudioConversionPlan.create(
        source: s,
        capabilities: const EngineInfo(
          ffmpegVersion: 'test',
          wrapperVersion: 'test',
          encoders: {'aac'},
          externalLibraries: [],
        ),
        target: AudioTarget.mp3,
      ),
      failure(MediaError.unsupportedEncoder),
    );
  });
}
