import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/iso_protection.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/jobs/job_record.dart';

MediaInfo videoInfo({
  int width = 320,
  int height = 240,
  int rotation = 0,
  double sar = 1,
  bool hdr = false,
  bool audio = true,
  double fps = 30,
}) => MediaInfo(
  format: 'mov,mp4,m4a,3gp,3g2,mj2',
  duration: const Duration(seconds: 3),
  streams: [
    MediaStreamInfo(
      type: 'video',
      codec: 'h264',
      width: width,
      height: height,
      rotation: rotation,
      sampleAspectRatio: sar,
      frameRate: fps,
      pixelFormat: 'yuv420p',
      colorTransfer: hdr ? 'smpte2084' : null,
    ),
    if (audio) const MediaStreamInfo(type: 'audio', codec: 'aac'),
  ],
);
void main() {
  for (final encoder in VideoEncoder.values) {
    test(
      'persisted software-only $encoder request never starts an encode',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'unsupported-route-',
        );
        addTearDown(() => root.delete(recursive: true));
        final input = File('${root.path}/source.mp4');
        await input.writeAsBytes([1, 2, 3]);
        final request = JobRequest.fromJson(
          JobRequest.video(
            VideoSettings(encoder: encoder, softwareEncoder: true),
          ).toJson(),
        );
        final runtime = FakeRuntime([]);
        final engine = FfmpegMediaEngine(runtime: runtime);
        final output = Directory('${root.path}/output');
        await expectLater(
          engine.convertVideo(
            input: input,
            outputDirectory: output,
            settings: request.videoSettings!,
          ),
          throwsA(
            isA<MediaFailure>().having(
              (failure) => failure.code,
              'code',
              MediaError.unsupportedEncoder,
            ),
          ),
        );
        expect(runtime.encodeCount, 0);
        expect(await output.exists(), isFalse);
        expect(await input.readAsBytes(), [1, 2, 3]);
      },
    );
  }
  test('software-only requests fail instead of silently using an unqualified route', () {
    for (final encoder in VideoEncoder.values) {
      expect(
        () => VideoPlan.create(
          videoInfo(),
          const VideoSettings(softwareEncoder: true),
          encoder,
        ),
        throwsA(
          isA<MediaFailure>().having(
            (failure) => failure.code,
            'code',
            MediaError.unsupportedEncoder,
          ),
        ),
      );
    }
  });
  test('portrait, rotation, non-square pixels, odd dimensions and 4K produce even bounded display geometry', () {
    for (final source in [
      videoInfo(width: 240, height: 320),
      videoInfo(rotation: 90),
      videoInfo(sar: 4 / 3),
      videoInfo(width: 321, height: 241),
      videoInfo(width: 3840, height: 2160),
    ]) {
      final plan = VideoPlan.create(
        source,
        const VideoSettings(),
        VideoEncoder.mediaCodec,
      );
      expect(plan.width % 2, 0);
      expect(plan.height % 2, 0);
      expect(
        plan.width > plan.height ? plan.width : plan.height,
        lessThanOrEqualTo(1920),
      );
      expect(
        plan.width < plan.height ? plan.width : plan.height,
        lessThanOrEqualTo(1080),
      );
      expect(
        (plan.width / plan.height -
                source.video!.displayWidth / source.video!.displayHeight)
            .abs(),
        lessThan(.02),
      );
    }
  });
  test('4K60 and DCI 4K sources plan a 1080p30 output with scale and fps filters', () {
    for (final (w, h, fps, ow, oh) in [
      (3840, 2160, 60.0, 1920, 1080),
      (3840, 2160, 60000 / 1001, 1920, 1080),
      (2160, 3840, 60.0, 1080, 1920),
      (4096, 2160, 60.0, 1920, 1012),
    ]) {
      final plan = VideoPlan.create(
        videoInfo(width: w, height: h, fps: fps),
        const VideoSettings(),
        VideoEncoder.mediaCodec,
      );
      expect((plan.width, plan.height, plan.frameRate), (ow, oh, 30));
      final vf = videoArguments('in.mov', 'out.mp4', plan)[
        videoArguments('in.mov', 'out.mp4', plan).indexOf('-vf') + 1
      ];
      expect(vf, contains('scale=$ow:$oh:flags=lanczos'));
      expect(vf, startsWith('fps=30,'));
      expect(vf.split('fps=').length, 2);
    }
    // Output caps are not raised by the higher input limits.
    expect(
      () => VideoPlan.create(
        videoInfo(width: 3840, height: 2160, fps: 60),
        const VideoSettings(maxLongEdge: 3840, maxShortEdge: 2160),
        VideoEncoder.mediaCodec,
      ),
      throwsA(isA<MediaFailure>()),
    );
    expect(
      () => VideoPlan.create(
        videoInfo(fps: 60),
        const VideoSettings(frameRate: 60),
        VideoEncoder.mediaCodec,
      ),
      throwsA(isA<MediaFailure>()),
    );
  });
  test('HDR is planned with tone mapping; Dolby Vision profile 5 is rejected', () {
    final hdr = VideoPlan.create(
      videoInfo(hdr: true),
      const VideoSettings(),
      VideoEncoder.mediaCodec,
    );
    expect(hdr.toneMapsHdr, isTrue);
    MediaInfo dovi(Map<String, Object?> record) => MediaInfo.fromProbe({
      'format': {'format_name': 'mov', 'duration': '3'},
      'streams': [
        {
          'codec_type': 'video',
          'codec_name': 'hevc',
          'width': 320,
          'height': 240,
          'side_data_list': [
            {'side_data_type': 'DOVI configuration record', ...record},
          ],
        },
      ],
    });
    for (final metadata in [
      dovi({}),
      dovi({'dv_profile': 5, 'dv_bl_signal_compatibility_id': 0}),
    ]) {
      expect(metadata.isHdr, isTrue);
      expect(metadata.hasUnsupportedDolbyVision, isTrue);
      expect(
        () => VideoPlan.create(
          metadata,
          const VideoSettings(),
          VideoEncoder.videoToolbox,
        ),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.unsupportedHdr,
          ),
        ),
      );
    }
    final profile84 = dovi({
      'dv_profile': 8,
      'dv_bl_signal_compatibility_id': 4,
    });
    expect(profile84.hasUnsupportedDolbyVision, isFalse);
    expect(profile84.video!.hdrTransfer, 'arib-std-b67');
    expect(
      VideoPlan.create(
        profile84,
        const VideoSettings(),
        VideoEncoder.videoToolbox,
      ).toneMapsHdr,
      isTrue,
    );
  });
  test(
    'size budget uses decimal bytes plus explicit audio and container reserves',
    () {
      final plan = VideoPlan.create(
        videoInfo(),
        const VideoSettings(targetBytes: 300000),
        VideoEncoder.mediaCodec,
      );
      expect(plan.audioBytes, 48000);
      expect(plan.containerReserve, 16384);
      expect(plan.videoBitrate, 628309);
      expect(
        () => VideoPlan.create(
          videoInfo(),
          const VideoSettings(targetBytes: 1000),
          VideoEncoder.mediaCodec,
        ),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.targetTooSmall,
          ),
        ),
      );
    },
  );
  test('probed metadata round-trips without raw filenames or user tags', () {
    final source = videoInfo(rotation: 90, sar: 4 / 3);
    final json = source.toJson();
    expect(MediaInfo.fromProbe(json).video!.rotation, 90);
    expect(
      MediaInfo.fromProbe(json).video!.sampleAspectRatio,
      closeTo(4 / 3, .00001),
    );
    expect(json.toString(), isNot(contains('filename')));
  });
  test('CENC protection is detected from box structure, not arbitrary metadata words', () async {
    final root = await Directory.systemTemp.createTemp('iso-test-');
    addTearDown(() => root.delete(recursive: true));
    Uint8List box(String type, List<int> payload) {
      final b = ByteData(8 + payload.length);
      b.setUint32(0, b.lengthInBytes);
      b.buffer.asUint8List().setRange(4, 8, type.codeUnits);
      b.buffer.asUint8List().setRange(8, b.lengthInBytes, payload);
      return b.buffer.asUint8List();
    }

    final encrypted = File('${root.path}/protected.mp4');
    await encrypted.writeAsBytes(
      box(
        'moov',
        box(
          'trak',
          box(
            'mdia',
            box(
              'minf',
              box(
                'stbl',
                box('stsd', [0, 0, 0, 0, 0, 0, 0, 1, ...box('encv', [])]),
              ),
            ),
          ),
        ),
      ),
    );
    expect(await isProtectedIsoMedia(encrypted), isTrue);
    final normal = File('${root.path}/normal.mp4');
    await normal.writeAsBytes(
      box('moov', box('free', 'tenc encv pssh are only text here'.codeUnits)),
    );
    expect(await isProtectedIsoMedia(normal), isFalse);
  });
  for (final successful in [true, false]) {
    test(
      'oversized first attempt has at most one correction; over-cap output is never published ($successful)',
      () async {
        final root = await Directory.systemTemp.createTemp('cap-test-');
        addTearDown(() => root.delete(recursive: true));
        final runtime = FakeRuntime(
          successful ? [450000, 280000] : [450000, 420000],
        );
        final engine = FfmpegMediaEngine(runtime: runtime);
        final out = Directory('${root.path}/out');
        await File('${root.path}/input.mp4').writeAsBytes([1, 2, 3]);
        final pending = engine.convertVideo(
          input: File('${root.path}/input.mp4'),
          outputDirectory: out,
          settings: const VideoSettings(
            targetBytes: 300000,
            encoder: VideoEncoder.mediaCodec,
          ),
        );
        if (successful) {
          final result = await pending;
          expect(result.bytes, lessThanOrEqualTo(300000));
          expect(result.attempts, 2);
          expect(await result.file.exists(), isTrue);
        } else {
          await expectLater(
            pending,
            throwsA(
              isA<MediaFailure>().having(
                (e) => e.code,
                'code',
                MediaError.targetUnreachable,
              ),
            ),
          );
          expect(await out.list().length, 0);
        }
        expect(runtime.encodeCount, 2);
        expect(runtime.bitrates.last, lessThan(runtime.bitrates.first));
      },
    );
  }
  test(
    'cancel during validation removes even a successfully encoded candidate',
    () async {
      final root = await Directory.systemTemp.createTemp('validate-cancel-');
      addTearDown(() => root.delete(recursive: true));
      final engine = FfmpegMediaEngine(runtime: FakeRuntime([200000]));
      final out = Directory('${root.path}/out');
      await expectLater(
        engine.convertVideo(
          input: File('${root.path}/input.mp4'),
          outputDirectory: out,
          onStage: (stage) {
            if (stage == MediaStage.validating) engine.cancel();
          },
        ),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.canceled,
          ),
        ),
      );
      expect(await out.list().length, 0);
    },
  );
}

class FakeRuntime implements NativeMediaRuntime {
  FakeRuntime(this.sizes);
  final List<int> sizes;
  @override
  Future<int> availableBytes(Directory directory) async => 1 << 40;
  int encodeCount = 0;
  final bitrates = <int>[];
  @override
  void beginOperation() {}
  @override
  Future<EngineInfo> initialize() async => const EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: {'h264_mediacodec', 'h264_videotoolbox'},
    externalLibraries: [],
  );
  @override
  Future<MediaInfo> probe(String path) async => videoInfo();
  @override
  Future<NativeCommandResult> execute(
    List<String> args, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    if (args.last.endsWith('.mp4')) {
      bitrates.add(int.parse(args[args.indexOf('-b:v') + 1]));
      final f = await File(args.last).open(mode: FileMode.write);
      await f.truncate(sizes[encodeCount++]);
      await f.close();
    }
    return const NativeCommandResult(0);
  }

  @override
  Future<void> cancel() async {}
  @override
  Future<void> clear() async {}
}
