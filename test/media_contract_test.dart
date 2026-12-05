import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  MediaInfo info(
    String codec, {
    String format = 'mp3',
    int milliseconds = 3000,
  }) => MediaInfo(
    format: format,
    duration: Duration(milliseconds: milliseconds),
    streams: [MediaStreamInfo(type: 'audio', codec: codec)],
  );
  test('paths containing spaces, quotes and Unicode remain single literal arguments', () {
    const source = "/input/妈妈's clip.wav";
    const output = '/output/a b.partial.mp3';
    final args = audioArguments(source, output, AudioTarget.mp3);
    expect(args[args.indexOf('-i') + 1], source);
    expect(args.last, output);
    expect(args, contains('-n'));
    expect(args, isNot(contains('-y')));
  });
  test('unknown or non-finite duration is not a valid media result', () {
    for (final value in ['N/A', 'NaN', 'Infinity', '-1', '0']) {
      expect(
        () => MediaInfo.fromProbe({
          'format': {'duration': value},
          'streams': [
            {'codec_type': 'audio', 'codec_name': 'aac'},
          ],
        }),
        throwsA(isA<MediaFailure>()),
      );
    }
  });
  test('probe exposes only the selected metadata fields', () {
    final media = MediaInfo.fromProbe({
      'format': {
        'duration': '3.000',
        'format_name': 'wav',
        'filename': '/private/file.wav',
      },
      'streams': [
        {'codec_type': 'audio', 'codec_name': 'pcm_s16le'},
      ],
    });
    expect(media.duration, const Duration(seconds: 3));
    expect(media.hasAudio, isTrue);
    expect(media.streams.single.codec, 'pcm_s16le');
  });
  test(
    'validation rejects wrong codec, container, video, and duration drift',
    () {
      final source = info('pcm_s16le', format: 'wav');
      for (final output in [
        info('aac'),
        info('mp3', format: 'wav'),
        info('mp3', milliseconds: 4000),
        MediaInfo(
          format: 'mp3',
          duration: const Duration(seconds: 3),
          streams: [
            const MediaStreamInfo(type: 'audio', codec: 'mp3'),
            const MediaStreamInfo(type: 'video', codec: 'h264'),
          ],
        ),
      ]) {
        expect(
          () => validateAudioInfo(source, output, AudioTarget.mp3),
          throwsA(isA<MediaFailure>()),
        );
      }
    },
  );
  test('validation accepts MP3 codec delay within the explicit tolerance', () {
    validateAudioInfo(
      info('pcm_s16le', format: 'wav'),
      info('mp3', milliseconds: 3030),
      AudioTarget.mp3,
    );
  });
  test('M4A requires the expected AAC stream in the expected container', () {
    validateAudioInfo(
      info('pcm_s16le', format: 'wav'),
      info('aac', format: 'mov,mp4,m4a,3gp,3g2,mj2'),
      AudioTarget.m4a,
    );
  });
}
