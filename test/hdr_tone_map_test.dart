import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/hdr_tone_map.dart';
import 'package:video_converter/media/launch_limits.dart';
import 'package:video_converter/media/media_engine.dart';

Map<String, Object?> _stream({
  String pixel = 'yuv420p10le',
  String? transfer,
  String? primaries = 'bt2020',
  Map<String, Object?>? dovi,
  String type = 'video',
  String fps = '30/1',
}) => {
  'codec_type': type,
  'codec_name': type == 'video' ? 'hevc' : 'aac',
  if (type == 'video') ...{
    'width': 1920,
    'height': 1080,
    'avg_frame_rate': fps,
    'r_frame_rate': fps,
    'pix_fmt': pixel,
    'color_transfer': transfer,
    'color_primaries': primaries,
  },
  'side_data_list': [
    if (dovi != null) {'side_data_type': 'DOVI configuration record', ...dovi},
  ],
};

MediaInfo _media(Map<String, Object?> video, {bool audio = true}) =>
    MediaInfo.fromProbe({
      'format': {'format_name': 'mov,mp4,m4a,3gp,3g2,mj2', 'duration': '3'},
      'streams': [video, if (audio) _stream(type: 'audio')],
    });

MediaInfo _output({
  String? transfer = 'bt709',
  String? primaries = 'bt709',
  String pixel = 'yuv420p',
}) => MediaInfo(
  format: 'mov,mp4,m4a,3gp,3g2,mj2',
  duration: const Duration(seconds: 3),
  streams: [
    MediaStreamInfo(
      type: 'video',
      codec: 'h264',
      width: 1920,
      height: 1080,
      frameRate: 30,
      pixelFormat: pixel,
      colorTransfer: transfer,
      colorPrimaries: primaries,
    ),
    const MediaStreamInfo(type: 'audio', codec: 'aac'),
  ],
);

final _hlg = _media(_stream(transfer: 'arib-std-b67'));
final _pq = _media(_stream(transfer: 'smpte2084'));
// iPhone HDR: Dolby Vision 8.4 with an HLG-tagged HEVC base layer.
final _iphoneDolbyVision = _media(
  _stream(
    transfer: 'arib-std-b67',
    dovi: {'dv_profile': 8, 'dv_level': 4, 'dv_bl_signal_compatibility_id': 4},
  ),
);
const _toneMap =
    'scale=in_transfer=%s:out_transfer=bt709:out_primaries=bt709'
    ':out_color_matrix=bt709:out_range=tv:intent=perceptual';

void main() {
  test('HDR transfer and Dolby Vision base layer are classified', () {
    expect(_hlg.video!.hdrTransfer, 'arib-std-b67');
    expect(_pq.video!.hdrTransfer, 'smpte2084');
    expect(_iphoneDolbyVision.video!.hdrTransfer, 'arib-std-b67');
    expect(_iphoneDolbyVision.hasUnsupportedDolbyVision, isFalse);
    final untaggedHdr10Base = _media(
      _stream(
        primaries: null,
        dovi: {'dv_profile': 8, 'dv_bl_signal_compatibility_id': 1},
      ),
    );
    expect(untaggedHdr10Base.video!.hdrTransfer, 'smpte2084');
    expect(
      HdrToneMap.filters(untaggedHdr10Base.video!).last,
      contains('in_transfer=smpte2084:in_primaries=bt2020:'
          'in_color_matrix=bt2020nc:'),
    );
    final sdrBase = _media(
      _stream(
        transfer: 'bt709',
        primaries: 'bt709',
        pixel: 'yuv420p',
        dovi: {'dv_profile': 9, 'dv_bl_signal_compatibility_id': 2},
      ),
    );
    expect(sdrBase.hasUnsupportedDolbyVision, isFalse);
    expect(sdrBase.video!.hdrTransfer, isNull);
    expect(HdrToneMap.filters(sdrBase.video!), isEmpty);
    for (final record in [
      {'dv_profile': 5, 'dv_bl_signal_compatibility_id': 0},
      {'dv_profile': 5},
      <String, Object?>{},
    ]) {
      expect(_media(_stream(dovi: record)).hasUnsupportedDolbyVision, isTrue);
    }
    expect(_media(_stream(pixel: 'yuv420p')).video!.hdrTransfer, isNull);
  });

  test('Dolby Vision fields survive a persisted metadata round trip', () {
    final json = _iphoneDolbyVision.toJson();
    final restored = MediaInfo.fromProbe(json);
    expect(restored.video!.dolbyVisionProfile, 8);
    expect(restored.video!.dolbyVisionCompatibility, 4);
    expect(restored.hasUnsupportedDolbyVision, isFalse);
    // Records saved before these fields existed stay conservative.
    final legacy = MediaInfo.fromProbe({
      'format': {'format_name': 'mov', 'duration': '3'},
      'streams': [
        {
          'codec_type': 'video',
          'codec_name': 'hevc',
          'side_data_list': [
            {'side_data_type': 'DOVI configuration record'},
          ],
        },
      ],
    });
    expect(legacy.hasUnsupportedDolbyVision, isTrue);
  });

  test('launch limits admit 10-bit HDR video and reject unsupported Dolby Vision', () {
    for (final media in [_hlg, _pq, _iphoneDolbyVision]) {
      LaunchLimits.check(media, bytes: 1000);
    }
    LaunchLimits.check(
      _media(_stream(pixel: 'p010le', transfer: 'smpte2084')),
      bytes: 1000,
    );
    final profile5 = _media(
      _stream(dovi: {'dv_profile': 5, 'dv_bl_signal_compatibility_id': 0}),
    );
    expect(
      () => LaunchLimits.check(profile5, bytes: 1000),
      throwsA(
        isA<MediaFailure>()
            .having((e) => e.code, 'code', MediaError.unsupportedHdr)
            .having((e) => e.message, 'message', contains('Dolby Vision')),
      ),
    );
    LaunchLimits.check(profile5, bytes: 1000, audioOnly: true);
    expect(
      () => LaunchLimits.check(
        _media(_stream(pixel: 'yuv422p10le')),
        bytes: 1000,
      ),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.message,
          'message',
          contains('8-bit or 10-bit 4:2:0'),
        ),
      ),
    );
  });

  for (final (name, source, transfer) in [
    ('HLG', _hlg, 'arib-std-b67'),
    ('PQ', _pq, 'smpte2084'),
    ('Dolby Vision 8.4', _iphoneDolbyVision, 'arib-std-b67'),
  ]) {
    test('$name video arguments tone map after resizing to tagged BT.709', () {
      for (final encoder in VideoEncoder.values) {
        final plan = VideoPlan.create(
          source,
          const VideoSettings(
            edits: MediaEdits(quarterTurns: 1),
            maxLongEdge: 1280,
            maxShortEdge: 720,
          ),
          encoder,
        );
        final args = videoArguments('in.mp4', 'out.mp4', plan);
        expect(args[args.indexOf('-vf') + 1], [
          'transpose=clock',
          'scale=720:1280:flags=lanczos',
          'format=yuv420p10le',
          _toneMap.replaceFirst('%s', transfer),
          'setsar=1',
          'fps=30',
          'format=nv12',
        ].join(','));
        final tags = args.indexOf('-color_primaries');
        expect(args.sublist(tags, tags + 6), HdrToneMap.outputColorArguments);
        expect(args.indexOf('-c:v'), lessThan(tags));
        expect(args.last, 'out.mp4');
      }
    });
  }

  test('faster sources drop frames before resizing and tone mapping', () {
    String vf(MediaInfo source, {int turns = 0}) {
      final plan = VideoPlan.create(
        source,
        VideoSettings(edits: MediaEdits(quarterTurns: turns)),
        VideoEncoder.mediaCodec,
      );
      final args = videoArguments('in.mp4', 'out.mp4', plan);
      return args[args.indexOf('-vf') + 1];
    }

    final hlg60 = _media(_stream(transfer: 'arib-std-b67', fps: '60/1'));
    expect(
      vf(hlg60, turns: 1),
      [
        'fps=30',
        'transpose=clock',
        'scale=1080:1920:flags=lanczos',
        'format=yuv420p10le',
        _toneMap.replaceFirst('%s', 'arib-std-b67'),
        'setsar=1',
        'format=nv12',
      ].join(','),
    );
    expect(
      vf(_media(_stream(pixel: 'yuv420p', transfer: 'bt709', fps: '60/1'))),
      'fps=30,scale=1920:1080:flags=lanczos,setsar=1,format=nv12',
    );
    // Slower sources keep fps last so frames are not duplicated before the
    // expensive per-pixel work.
    expect(
      vf(_media(_stream(transfer: 'smpte2084', fps: '24/1'))),
      [
        'scale=1920:1080:flags=lanczos',
        'format=yuv420p10le',
        _toneMap.replaceFirst('%s', 'smpte2084'),
        'setsar=1',
        'fps=30',
        'format=nv12',
      ].join(','),
    );
  });

  test('SDR video arguments are unchanged by HDR support', () {
    final source = _media(
      _stream(pixel: 'yuv420p', transfer: 'bt709', primaries: 'bt709'),
    );
    final plan = VideoPlan.create(
      source,
      const VideoSettings(),
      VideoEncoder.mediaCodec,
    );
    expect(plan.toneMapsHdr, isFalse);
    final args = videoArguments('in.mp4', 'out.mp4', plan);
    expect(
      args[args.indexOf('-vf') + 1],
      'scale=1920:1080:flags=lanczos,setsar=1,fps=30,format=nv12',
    );
    expect(args, isNot(contains('-color_trc')));
    validateVideoInfo(source, _output(transfer: null, primaries: null), plan);
  });

  test('tone-mapped output must validate as 8-bit BT.709 SDR', () {
    final plan = VideoPlan.create(
      _hlg,
      const VideoSettings(),
      VideoEncoder.videoToolbox,
    );
    validateVideoInfo(_hlg, _output(), plan);
    // Some platform encoders omit color signaling; untagged 8-bit is SDR.
    validateVideoInfo(_hlg, _output(transfer: null, primaries: null), plan);
    for (final output in [
      _output(transfer: 'arib-std-b67'),
      _output(transfer: 'smpte2084', primaries: 'bt2020'),
      _output(primaries: 'bt2020'),
      _output(pixel: 'yuv420p10le'),
    ]) {
      expect(
        () => validateVideoInfo(_hlg, output, plan),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.validationFailed,
          ),
        ),
      );
    }
  });
}
