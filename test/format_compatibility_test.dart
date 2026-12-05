import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/source_profile.dart';
import 'package:video_converter/media/launch_limits.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  test(
    'Matroska encryption tags are rejected without retaining key metadata',
    () {
      final media = MediaInfo.fromProbe({
        'format': {'format_name': 'matroska,webm', 'duration': '2'},
        'streams': [
          {
            'codec_type': 'audio',
            'codec_name': 'opus',
            'tags': {'enc_key_id': 'synthetic-key-id'},
          },
        ],
      });
      expect(media.isProtected, isTrue);
      expect(media.toJson().toString(), isNot(contains('synthetic-key-id')));
      expect(
        () => checkSourceProfile(media, bytes: 1000, audioOnly: true),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.protectedMedia,
          ),
        ),
      );
    },
  );

  MediaInfo media(String video, String audio, {String pixel = 'yuv420p'}) =>
      MediaInfo(
        format: 'matroska,webm',
        duration: const Duration(seconds: 2),
        streams: [
          MediaStreamInfo(
            type: 'video',
            codec: video,
            width: 160,
            height: 96,
            frameRate: 24,
            pixelFormat: pixel,
          ),
          MediaStreamInfo(
            type: 'audio',
            codec: audio,
            sampleRate: 48000,
            channels: 2,
          ),
        ],
      );

  test('new video/audio codecs reach preflight and the unchanged MP4 plan', () {
    for (final row in [
      ('h264', 'flac'),
      ('hevc', 'opus'),
      ('vp8', 'vorbis'),
      ('vp9', 'opus'),
      ('mpeg4', 'mp3'),
      ('mjpeg', 'pcm_s16le'),
    ]) {
      final source = media(row.$1, row.$2);
      checkSourceProfile(source, bytes: 1000);
      final plan = VideoPlan.create(
        source,
        const VideoSettings(),
        VideoEncoder.videoToolbox,
      );
      expect(plan.audioBitrate, 128000);
      expect(plan.width, 160);
      expect(plan.height, 96);
      expect(plan.frameRate, lessThanOrEqualTo(30));
      final args = videoArguments('/source.media', '/result.mp4', plan);
      expect(args, contains('h264_videotoolbox'));
      expect(args, contains('aac'));
    }
  });

  test('FLAC, Vorbis and Opus audio-only sources reach every audio target', () {
    for (final codec in ['flac', 'vorbis', 'opus']) {
      final source = MediaInfo(
        format: 'ogg',
        duration: const Duration(seconds: 2),
        streams: [
          MediaStreamInfo(
            type: 'audio',
            codec: codec,
            sampleRate: 48000,
            channels: 2,
          ),
        ],
      );
      checkSourceProfile(source, bytes: 1000, audioOnly: true);
      for (final target in AudioTarget.values) {
        final settings = AudioSettings(target: target);
        settings.validateFor(source);
        expect(
          audioArguments(
            '/source.media',
            '/result.${target.extension}',
            target,
            settings: settings,
          ),
          contains(target.encoder),
        );
      }
    }
  });

  test(
    'common MJPEG AVI chroma is converted; other codecs retain 420 policy',
    () {
      for (final pixel in ['yuvj422p', 'yuvj444p', 'yuv422p', 'yuv444p']) {
        checkSourceProfile(
          media('mjpeg', 'pcm_s16le', pixel: pixel),
          bytes: 1000,
        );
        expect(
          () => checkSourceProfile(
            media('h264', 'aac', pixel: pixel),
            bytes: 1000,
          ),
          throwsA(isA<MediaFailure>()),
        );
      }
    },
  );

  test('AV1 and unsupported audio remain actionable preflight failures', () {
    expect(
      () => checkSourceProfile(media('av1', 'opus'), bytes: 1000),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.message,
          'message',
          contains('av1'),
        ),
      ),
    );
    expect(
      () => checkSourceProfile(media('vp9', 'ac3'), bytes: 1000),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.message,
          'message',
          contains('ac3'),
        ),
      ),
    );
    expect(
      () => LaunchLimits.check(media('vp9', 'opus'), bytes: 500000001),
      throwsA(isA<MediaFailure>()),
    );
  });
}
