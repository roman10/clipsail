import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/export_name.dart';

import 'video_plan_test.dart' show videoInfo;

void main() {
  test(
    'advanced audio controls reject incompatible formats and future fields',
    () {
      for (final settings in [
        const AudioSettings(target: AudioTarget.wav, bitrate: 128000),
        const AudioSettings(
          target: AudioTarget.mp3,
          bitrate: 320000,
          sampleRate: 16000,
        ),
        const AudioSettings(target: AudioTarget.m4a, channels: 6),
        const AudioSettings(
          target: AudioTarget.m4a,
          sampleRate: 16000,
          channels: 1,
        ),
        const AudioSettings(
          target: AudioTarget.m4a,
          bitrate: 320000,
          sampleRate: 16000,
          channels: 1,
        ),
        const AudioSettings(target: AudioTarget.mp3, sampleRate: 96000),
        const AudioSettings(target: AudioTarget.mp3, bitrate: 1),
        const AudioSettings(
          target: AudioTarget.mp3,
          edits: MediaEdits(mute: true),
        ),
      ]) {
        expect(settings.validate, throwsA(isA<MediaFailure>()));
      }
      const settings = AudioSettings(
        target: AudioTarget.wav,
        sampleRate: 44100,
        channels: 1,
        edits: MediaEdits(trimStart: Duration(seconds: 1)),
      );
      expect(
        AudioSettings.fromJson(settings.toJson()).toJson(),
        settings.toJson(),
      );
      expect(
        () => AudioSettings.fromJson({...settings.toJson(), 'future': true}),
        throwsFormatException,
      );
      expect(
        () => JobRequest.fromJson({
          ...JobRequest.audio(AudioTarget.wav, settings: settings).toJson(),
          'audioTarget': 'mp3',
        }),
        throwsFormatException,
      );
      expect(settings.estimatedBitrate, 44100 * 16);
      expect(
        const AudioSettings(target: AudioTarget.wav).estimatedBitrate,
        1536000,
      );
    },
  );
  test('legacy audio snapshots retain shape while advanced and WAV use v2', () {
    const legacy = JobRequest.audio(AudioTarget.mp3);
    expect(legacy.toJson(), {
      'operation': 'audio',
      'audioTarget': 'mp3',
      'videoSettings': null,
    });
    expect(legacy.requiresV2, isFalse);
    expect(const JobRequest.audio(AudioTarget.wav).requiresV2, isTrue);
    const advanced = JobRequest.audio(
      AudioTarget.mp3,
      settings: AudioSettings(
        target: AudioTarget.mp3,
        bitrate: 192000,
        sampleRate: 44100,
        channels: 1,
      ),
    );
    expect(advanced.requiresV2, isTrue);
    expect(JobRequest.fromJson(advanced.toJson()).toJson(), advanced.toJson());
    const policy = FeaturePolicy();
    expect(
      () => policy.requireRequest(advanced),
      throwsA(isA<FeatureUnavailable>()),
    );
    expect(
      () => policy.requireRequest(const JobRequest.audio(AudioTarget.wav)),
      throwsA(isA<FeatureUnavailable>()),
    );
    policy.requireRequest(legacy);
  });
  test('video custom box preserves aspect, exact mode validates dimensions and never upscales', () {
    VideoPlan plan(VideoSettings settings, {MediaInfo? source}) =>
        VideoPlan.create(
          source ?? videoInfo(width: 1920, height: 1080),
          settings,
          VideoEncoder.mediaCodec,
        );
    final fit = plan(const VideoSettings(targetWidth: 800, targetHeight: 800));
    expect((fit.width, fit.height), (800, 450));
    final widthOnly = plan(const VideoSettings(targetWidth: 640));
    expect((widthOnly.width, widthOnly.height), (640, 360));
    final portrait = plan(
      const VideoSettings(targetWidth: 1080, targetHeight: 1920),
      source: videoInfo(width: 1080, height: 1920),
    );
    expect((portrait.width, portrait.height), (1080, 1920));
    final exact = plan(
      const VideoSettings(
        targetWidth: 640,
        targetHeight: 480,
        preserveAspectRatio: false,
      ),
    );
    expect((exact.width, exact.height), (640, 480));
    for (final settings in [
      const VideoSettings(targetWidth: 641),
      const VideoSettings(targetWidth: 3840, targetHeight: 2160),
      const VideoSettings(targetWidth: 1920, targetHeight: 1920),
      const VideoSettings(targetWidth: 640, preserveAspectRatio: false),
      const VideoSettings(
        targetWidth: 1280,
        targetHeight: 720,
        maxLongEdge: 854,
        maxShortEdge: 480,
        preserveAspectRatio: false,
      ),
    ]) {
      expect(() => plan(settings), throwsA(isA<MediaFailure>()));
    }
    expect(
      () => plan(
        const VideoSettings(
          targetWidth: 1280,
          targetHeight: 720,
          preserveAspectRatio: false,
        ),
        source: videoInfo(),
      ),
      throwsA(isA<MediaFailure>()),
    );
    const settings = VideoSettings(targetWidth: 640, advancedControls: true);
    expect(
      VideoSettings.fromJson(settings.toJson()).toJson(),
      settings.toJson(),
    );
    expect(
      () => VideoSettings.fromJson({...settings.toJson(), 'future': 1}),
      throwsFormatException,
    );
    expect(const JobRequest.video(settings).requiresV2, isTrue);
    expect(
      () => const FeaturePolicy().requireRequest(
        const JobRequest.video(settings),
      ),
      throwsA(isA<FeatureUnavailable>()),
    );
  });
  test(
    'WAV arguments and names are explicit PCM16 with no meaningless bitrate',
    () {
      final args = audioArguments(
        "/private/a '雪.wav",
        '/private/output.wav',
        AudioTarget.wav,
      );
      expect(
        args,
        containsAllInOrder([
          '-c:a',
          'pcm_s16le',
          '-ar',
          '48000',
          '-ac',
          '2',
          '-f',
          'wav',
        ]),
      );
      expect(args, isNot(contains('-b:a')));
      expect(ExportName.normalize('Edited.WAV', 'wav'), 'Edited.wav');
      expect(ExportName.normalize('../quiet.mp3', 'wav'), 'quiet.wav');
      final info = MediaInfo.fromProbe({
        'format': {'duration': '2', 'format_name': 'wav'},
        'streams': [
          {
            'codec_type': 'audio',
            'codec_name': 'pcm_s16le',
            'sample_rate': '44100',
            'channels': 1,
          },
        ],
      });
      expect(info.streams.single.sampleRate, 44100);
      expect(info.streams.single.channels, 1);
      expect(
        MediaInfo.fromProbe(info.toJson()).streams.single.sampleRate,
        44100,
      );
    },
  );
  for (final target in AudioTarget.values) {
    test(
      'advanced ${target.name} request publishes exact receipt and survives recovery',
      () async {
        final parent = await Directory('.build/advanced-media-tests')
            .create(recursive: true);
        final root = (await parent.createTemp('case-')).absolute;
        addTearDown(() => root.delete(recursive: true));
        final input = await File('${root.path}/inputs/source.wav')
            .create(recursive: true);
        await input.writeAsBytes([1, 2, 3]);
        final settings = AudioSettings(
          target: target,
          bitrate: target == AudioTarget.wav ? null : 192000,
          sampleRate: 44100,
          channels: 1,
          edits: const MediaEdits(
            trimStart: Duration(seconds: 1),
            trimEnd: Duration(seconds: 3),
          ),
        );
        final request = JobRequest.audio(target, settings: settings);
        final store = JobStore(root);
        var job = await store.create(input, request);
        job = job.update(state: JobState.validating);
        await store.save(job);
        final runtime = AdvancedAudioRuntime();
        final result = await FfmpegMediaEngine(runtime: runtime).extractAudio(
          input: input,
          outputDirectory: store.outputDirectory(job.id),
          target: target,
          settings: settings,
        );
        expect(runtime.encodingDuration, const Duration(seconds: 2));
        final receipt = await ResultArtifact.read(result.file.parent);
        expect(jsonEncode(receipt.request), jsonEncode(request.toJson()));
        expect(result.media.streams.single.sampleRate, 44100);
        expect(result.media.streams.single.channels, 1);
        final restored = (await store.recover()).single;
        expect(restored.state, JobState.completed);
        expect(restored.request.audioSettings!.toJson(), settings.toJson());
        expect(restored.toJson()['schemaVersion'], 2);
        expect(
          () => JobRecord.fromJson({...restored.toJson(), 'schemaVersion': 1}),
          throwsFormatException,
        );
        expect(await input.readAsBytes(), [1, 2, 3]);
        if (target == AudioTarget.wav) {
          final deletion = await store.deletions.review(restored);
          await store.deletions.commit(deletion);
          expect((await store.recover()).single.state, JobState.deleted);
          expect(await input.readAsBytes(), [1, 2, 3]);
        }
      },
    );
  }
  test('WAV PCM storage headroom is admitted before encode and output properties are verified', () async {
    final root = await Directory.systemTemp.createTemp('audio-space-');
    addTearDown(() => root.delete(recursive: true));
    final input = await File('${root.path}/source.wav').writeAsBytes([1]);
    final runtime = AdvancedAudioRuntime()..available = 20 * 1024 * 1024;
    final engine = FfmpegMediaEngine(runtime: runtime);
    await expectLater(
      engine.extractAudio(
        input: input,
        outputDirectory: Directory('${root.path}/output'),
        target: AudioTarget.wav,
      ),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.code,
          'code',
          MediaError.insufficientStorage,
        ),
      ),
    );
    expect(runtime.encodes, 0);
    runtime.available = 1 << 40;
    runtime.wrongChannels = true;
    await expectLater(
      engine.extractAudio(
        input: input,
        outputDirectory: Directory('${root.path}/output'),
        target: AudioTarget.wav,
      ),
      throwsA(
        isA<MediaFailure>().having(
          (e) => e.code,
          'code',
          MediaError.validationFailed,
        ),
      ),
    );
    expect(await Directory('${root.path}/output').list().toList(), isEmpty);
  });
}

class AdvancedAudioRuntime implements NativeMediaRuntime {
  int available = 1 << 40, encodes = 0;
  bool wrongChannels = false;
  List<String>? encoding;
  Duration? encodingDuration;
  @override
  Future<EngineInfo> initialize() async => EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: AudioTarget.values.map((t) => t.encoder).toSet(),
    externalLibraries: [],
  );
  @override
  void beginOperation() {}
  @override
  Future<int> availableBytes(Directory directory) async => available;
  @override
  Future<MediaInfo> probe(String path) async {
    final args = encoding;
    final target = args == null
        ? AudioTarget.wav
        : AudioTarget.values.firstWhere(
            (t) => args.last.endsWith('.${t.extension}'),
          );
    int number(String flag, int fallback) => args != null && args.contains(flag)
        ? int.parse(args[args.indexOf(flag) + 1])
        : fallback;
    final duration = args == null
        ? const Duration(seconds: 10)
        : Duration(
            microseconds:
                ((args.contains('-t')
                            ? double.parse(args[args.indexOf('-t') + 1])
                            : 10) *
                        1000000)
                    .round(),
          );
    return MediaInfo(
      format: target.extension,
      duration: duration,
      streams: [
        MediaStreamInfo(
          type: 'audio',
          codec: target.codec,
          sampleRate: number('-ar', 48000),
          channels: wrongChannels ? 6 : number('-ac', 2),
        ),
      ],
    );
  }

  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    if (arguments.last != '-') {
      encodes++;
      encoding = arguments;
      encodingDuration = duration;
      await File(arguments.last).writeAsBytes([9, 8, 7]);
    }
    return const NativeCommandResult(0);
  }

  @override
  Future<void> cancel() async {}
  @override
  Future<void> clear() async {
    encoding = null;
  }
}
