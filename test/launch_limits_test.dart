import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/launch_limits.dart';
import 'package:video_converter/media/media_types.dart';

void main() {
  MediaInfo media({
    int width = 1920,
    int height = 1080,
    double? fps = 30,
    double? nominal,
    double sar = 1,
    int rotation = 0,
    Duration duration = const Duration(minutes: 10),
    String? pixel = 'yuv420p',
    String? transfer,
    bool dolbyVision = false,
  }) => MediaInfo(
    format: 'mov',
    duration: duration,
    streams: [
      MediaStreamInfo(
        type: 'video',
        codec: 'h264',
        width: width,
        height: height,
        frameRate: fps,
        nominalFrameRate: nominal,
        pixelFormat: pixel,
        sampleAspectRatio: sar,
        rotation: rotation,
        colorTransfer: transfer,
        dolbyVision: dolbyVision,
      ),
      const MediaStreamInfo(type: 'audio', codec: 'aac'),
    ],
  );
  Matcher failure(MediaError code) =>
      throwsA(isA<MediaFailure>().having((e) => e.code, 'code', code));

  test('exact size/duration and portrait/landscape bounds are inclusive', () {
    for (final input in [
      media(),
      media(width: 1080, height: 1920),
      media(rotation: 90),
      media(fps: 30000 / 1001),
      media(width: 3840, height: 2160, fps: 60),
      media(width: 4096, height: 2160, fps: 60000 / 1001),
      media(width: 2160, height: 4096),
      media(width: 2160, height: 3840, nominal: 60, fps: 30),
      media(width: 3840, height: 2160, rotation: 90),
    ]) {
      expect(
        () => LaunchLimits.check(input, bytes: 500000000),
        returnsNormally,
      );
    }
    expect(
      () => LaunchLimits.check(media(), bytes: 500000001),
      failure(MediaError.inputTooLarge),
    );
    expect(
      () => LaunchLimits.check(
        media(duration: const Duration(minutes: 10, microseconds: 1)),
        bytes: 1,
      ),
      failure(MediaError.durationTooLong),
    );
  });

  test('HDR and 10-bit 4:2:0 video are admitted for SDR conversion', () {
    for (final input in [
      media(transfer: 'smpte2084', pixel: 'yuv420p10le'),
      media(transfer: 'arib-std-b67', pixel: 'yuv420p10le'),
      media(transfer: 'arib-std-b67', pixel: 'p010le'),
      media(pixel: 'yuv420p10le'),
    ]) {
      expect(() => LaunchLimits.check(input, bytes: 1), returnsNormally);
    }
    expect(
      () => LaunchLimits.check(media(dolbyVision: true), bytes: 1),
      failure(MediaError.unsupportedHdr),
    );
  });

  test('rejects beyond-4K, excess short edge, high/unknown rates and unsupported pixel profiles', () {
    for (final input in [
      media(width: 7680, height: 4320),
      media(width: 4097, height: 2160),
      media(width: 4096, height: 2161),
      media(width: 2161, height: 4096),
      media(fps: 61),
      media(fps: 120),
      media(fps: null),
      media(fps: double.nan),
      media(nominal: 120),
      media(pixel: 'yuv422p10le'),
      media(pixel: null),
      media(sar: 4),
      media(sar: double.infinity),
      media(rotation: 45),
    ]) {
      expect(
        () => LaunchLimits.check(input, bytes: 1),
        failure(MediaError.unsupportedProfile),
      );
    }
  });

  test('nominal high rate cannot hide behind a lower average probe rate', () {
    final parsed = MediaInfo.fromProbe({
      'format': {'format_name': 'mov', 'duration': '30'},
      'streams': [
        {
          'codec_type': 'video',
          'codec_name': 'h264',
          'width': 1920,
          'height': 1080,
          'pix_fmt': 'yuv420p',
          'avg_frame_rate': '30/1',
          'r_frame_rate': '120/1',
        },
      ],
    });
    expect(parsed.video!.nominalFrameRate, 120);
    expect(MediaInfo.fromProbe(parsed.toJson()).video!.nominalFrameRate, 120);
    expect(
      () => LaunchLimits.check(parsed, bytes: 1),
      failure(MediaError.unsupportedProfile),
    );
    final unknownAverage = MediaInfo.fromProbe({
      'format': {'format_name': 'mov', 'duration': '30'},
      'streams': [
        {
          'codec_type': 'video',
          'codec_name': 'h264',
          'width': 1920,
          'height': 1080,
          'pix_fmt': 'yuv420p',
          'avg_frame_rate': '0/0',
          'r_frame_rate': '30/1',
        },
      ],
    });
    expect(unknownAverage.video!.frameRate, isNull);
    expect(
      () => LaunchLimits.check(unknownAverage, bytes: 1),
      failure(MediaError.unsupportedProfile),
    );
  });

  test('audio-only duration is bounded; cover art is not a video profile', () {
    final audio = MediaInfo(
      format: 'mp3',
      duration: const Duration(minutes: 10),
      streams: const [
        MediaStreamInfo(type: 'audio', codec: 'mp3'),
        MediaStreamInfo(type: 'video', codec: 'mjpeg', attachedPicture: true),
      ],
    );
    expect(() => LaunchLimits.check(audio, bytes: 1), returnsNormally);
    expect(
      () => LaunchLimits.check(audio, bytes: 0),
      failure(MediaError.invalidMedia),
    );
  });

  test('audio-only jobs ignore video constraints but keep other limits', () {
    for (final input in [
      media(width: 7680, height: 4320),
      media(fps: 120),
      media(fps: null),
      media(nominal: 120),
      media(pixel: 'yuv422p10le'),
      media(transfer: 'smpte2084', width: 7680, height: 4320, fps: 120),
      media(rotation: 45),
    ]) {
      expect(
        () => LaunchLimits.check(input, bytes: 1, audioOnly: true),
        returnsNormally,
      );
      expect(
        () => LaunchLimits.check(input, bytes: 1),
        throwsA(isA<MediaFailure>()),
      );
    }
    expect(
      () => LaunchLimits.check(media(), bytes: 500000001, audioOnly: true),
      failure(MediaError.inputTooLarge),
    );
    expect(
      () => LaunchLimits.check(
        media(duration: const Duration(minutes: 11)),
        bytes: 1,
        audioOnly: true,
      ),
      failure(MediaError.durationTooLong),
    );
  });

  test('rejections name the failed limit and a next step', () {
    String message(MediaInfo input) {
      try {
        LaunchLimits.check(input, bytes: 1);
      } on MediaFailure catch (e) {
        return e.message;
      }
      fail('expected rejection');
    }

    expect(message(media(width: 7680, height: 4320)), contains('7680×4320'));
    expect(message(media(width: 7680, height: 4320)), contains('4096×2160'));
    expect(message(media(width: 7680, height: 4320)), contains('extract its audio'));
    expect(message(media(fps: 120)), contains('120 fps'));
    expect(message(media(fps: 120)), contains('up to 60 fps'));
    expect(message(media(dolbyVision: true)), contains('Dolby Vision'));
    expect(message(media(dolbyVision: true)), contains('extract its audio'));
    expect(message(media(pixel: 'yuv444p')), contains('8-bit or 10-bit 4:2:0'));
    expect(
      message(media(duration: const Duration(minutes: 12, seconds: 5))),
      contains('12 min 5 s'),
    );
  });
}
