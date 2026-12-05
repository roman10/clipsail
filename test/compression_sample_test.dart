import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/compression_sample.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/storage/compression_sample_store.dart';

import 'video_plan_test.dart' show FakeRuntime, videoInfo;

void main() {
  test(
    'midpoint freezes reviewed bitrates, geometry, transforms and source time',
    () {
      const settings = VideoSettings(
        videoBitrate: 777777,
        audioBitrate: 96000,
        edits: MediaEdits(
          trimStart: Duration(seconds: 4),
          trimEnd: Duration(seconds: 14),
          quarterTurns: 1,
          flipHorizontal: true,
          mute: true,
        ),
      );
      const full = VideoPlan(
        width: 240,
        height: 320,
        frameRate: 24,
        videoBitrate: 777777,
        audioBitrate: 0,
        encoder: VideoEncoder.mediaCodec,
        settings: settings,
        duration: Duration(seconds: 10),
      );
      final plan = CompressionSamplePlan.fromFullPlan(full);
      expect(plan.sourceStart, const Duration(milliseconds: 7500));
      expect(plan.sourceEnd, const Duration(milliseconds: 10500));
      expect(plan.video.videoBitrate, full.videoBitrate);
      expect(plan.video.audioBitrate, 0);
      expect(plan.video.frameRate, 24);
      expect(plan.video.width, 240);
      expect(plan.video.height, 320);
      expect(plan.video.settings.edits.quarterTurns, 1);
      expect(plan.video.settings.edits.flipHorizontal, isTrue);
      expect(plan.video.settings.edits.mute, isTrue);
      expect(full.settings.edits.trimStart, const Duration(seconds: 4));
      expect(full.duration, const Duration(seconds: 10));
    },
  );
  test(
    'short interval uses entire interval and does not change full request',
    () {
      const settings = VideoSettings(
        edits: MediaEdits(
          trimStart: Duration(seconds: 1),
          trimEnd: Duration(milliseconds: 2250),
        ),
      );
      final full = VideoPlan.create(
        videoInfo(),
        settings,
        VideoEncoder.mediaCodec,
      );
      final plan = CompressionSamplePlan.fromFullPlan(full);
      expect(plan.sourceStart, const Duration(seconds: 1));
      expect(plan.duration, const Duration(milliseconds: 1250));
      expect(plan.video.settings.edits, settings.edits);
    },
  );
  test(
    'target-size requests and excessive fixed-bitrate samples never encode',
    () {
      for (final settings in [
        const VideoSettings(targetBytes: 1000000),
        const VideoSettings(videoBitrate: 100000000),
        const VideoSettings(videoBitrate: 0x7fffffffffffffff),
      ]) {
        final full = VideoPlan.create(
          videoInfo(),
          settings,
          VideoEncoder.mediaCodec,
        );
        expect(
          () => CompressionSamplePlan.fromFullPlan(full),
          throwsA(isA<MediaFailure>()),
        );
      }
    },
  );

  late Directory root;
  late File input;
  late CompressionSampleStore store;
  setUp(() async {
    final parent = await Directory('.build/sample-tests')
        .create(recursive: true);
    root = (await parent.createTemp('case-')).absolute;
    input = await File('${root.path}/source original 雪.mp4')
        .writeAsBytes([1, 2, 3]);
    store = CompressionSampleStore(root);
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'sample uses one bounded encode, probe and full decode with no receipt/job',
    () async {
      final runtime = SampleRuntime();
      final handle = await store.create();
      final full = VideoPlan.create(
        videoInfo(),
        const VideoSettings(),
        VideoEncoder.mediaCodec,
      );
      final output = await FfmpegMediaEngine(runtime: runtime)
          .generateCompressionSample(
            input: input,
            ownedDirectory: handle.directory,
            plan: CompressionSamplePlan.fromFullPlan(full),
          );
      expect(runtime.commands.length, 2);
      final encode = runtime.commands.first;
      expect(encode[encode.indexOf('-i') + 1], input.path);
      expect(encode[encode.indexOf('-fs') + 1], '16777216');
      expect(encode[encode.indexOf('-b:v') + 1], '${full.videoBitrate}');
      expect(encode[encode.indexOf('-t') + 1], '3.000000');
      expect(runtime.commands.last, contains('-xerror'));
      expect(runtime.cleared, isTrue);
      expect(output.bytes, 128);
      expect(output.sha256, await fileSha256(output.file));
      expect(
        await handle.directory
            .list()
            .map((e) => e.uri.pathSegments.last)
            .toList(),
        unorderedEquals(['owner.json', 'sample.mp4']),
      );
      await handle.close();
      expect(await handle.directory.exists(), isFalse);
      expect(await input.readAsBytes(), [1, 2, 3]);
      expect(await Directory('${root.path}/jobs').exists(), isFalse);
    },
  );

  for (final failure in [
    'overflow',
    'decode',
    'truncated',
    'missingEncoder',
    'native',
  ]) {
    test(
      '$failure never exposes a sample and recognized cleanup is safe',
      () async {
        final runtime = SampleRuntime(failure: failure);
        final handle = await store.create();
        final plan = CompressionSamplePlan.fromFullPlan(
          VideoPlan.create(
            videoInfo(),
            const VideoSettings(),
            VideoEncoder.mediaCodec,
          ),
        );
        await expectLater(
          FfmpegMediaEngine(runtime: runtime).generateCompressionSample(
            input: input,
            ownedDirectory: handle.directory,
            plan: plan,
          ),
          throwsA(isA<MediaFailure>()),
        );
        expect(
          await File('${handle.directory.path}/sample.mp4').exists(),
          isFalse,
        );
        expect(runtime.cleared, isTrue);
        if (failure == 'missingEncoder') expect(runtime.commands, isEmpty);
        if (failure == 'native') expect(runtime.commands.length, 1);
        expect(await Directory('${root.path}/jobs').exists(), isFalse);
        await handle.close();
        expect(await input.readAsBytes(), [1, 2, 3]);
      },
    );
  }

  for (final boundary in ['encode', 'decode']) {
    test(
      'native cancellation during $boundary drains execute AND clear before next owner',
      () async {
        final runtime = GatedSampleRuntime(boundary);
        final engine = FfmpegMediaEngine(runtime: runtime);
        final handle = await store.create();
        final originalSha = await fileSha256(input);
        final plan = CompressionSamplePlan.fromFullPlan(
          VideoPlan.create(
            videoInfo(),
            const VideoSettings(),
            VideoEncoder.mediaCodec,
          ),
        );
        final work = engine.generateCompressionSample(
          input: input,
          ownedDirectory: handle.directory,
          plan: plan,
        );
        var settled = false;
        work.then<void>(
          (_) {
            settled = true;
          },
          onError: (Object _) {
            settled = true;
          },
        );
        final failure = expectLater(
          work,
          throwsA(
            isA<MediaFailure>().having(
              (e) => e.code,
              'code',
              MediaError.canceled,
            ),
          ),
        );
        await runtime.entered.future;
        await engine.cancel();
        expect(runtime.cancelCount, 1);
        expect(settled, isFalse);
        expect(runtime.cleared, isFalse);
        await expectLater(
          engine.probe(input.path),
          throwsA(
            isA<MediaFailure>().having((e) => e.code, 'code', MediaError.busy),
          ),
        );
        expect(await handle.directory.exists(), isTrue);
        runtime.executeDrain.complete();
        await runtime.clearing.future;
        expect(settled, isFalse);
        await expectLater(
          engine.probe(input.path),
          throwsA(
            isA<MediaFailure>().having((e) => e.code, 'code', MediaError.busy),
          ),
        );
        runtime.clearDrain.complete();
        await failure;
        expect(runtime.cleared, isTrue);
        expect(runtime.commands.length, boundary == 'encode' ? 1 : 2);
        expect(
          await File('${handle.directory.path}/owner.json').exists(),
          isTrue,
        );
        expect(
          await File('${handle.directory.path}/sample.mp4').exists(),
          isFalse,
        );
        expect(await Directory('${root.path}/jobs').exists(), isFalse);
        expect(await fileSha256(input), originalSha);
        await handle.close();
        // clear completed and beginOperation resets cancellation for a new owner.
        expect((await engine.probe(input.path)).video!.codec, 'h264');
        expect(runtime.cancelCount, 1);
      },
    );
  }

  test(
    'cleanup rejects unknown files and links without touching outside bytes',
    () async {
      final handle = await store.create();
      final outside = await File('${root.path}/protected.txt')
          .writeAsString('keep');
      await Link('${handle.directory.path}/sample.mp4').create(outside.path);
      await expectLater(handle.close(), throwsFormatException);
      expect(await outside.readAsString(), 'keep');
      expect(
        await File('${handle.directory.path}/owner.json').exists(),
        isTrue,
      );
      await Link('${handle.directory.path}/sample.mp4').delete();
      await File('${handle.directory.path}/unknown').writeAsString('keep too');
      await expectLater(store.cleanAbandoned(), throwsFormatException);
      expect(await outside.readAsString(), 'keep');
      expect(
        await File('${handle.directory.path}/unknown').readAsString(),
        'keep too',
      );
    },
  );

  test(
    'pending-only or malformed ownership is retained without guessing',
    () async {
      await store.root.create();
      final pending = await Directory('${store.root.path}/sample-pending')
          .create();
      await File('${pending.path}/owner.pending').writeAsString('partial');
      await expectLater(store.cleanAbandoned(), throwsFormatException);
      expect(
        await File('${pending.path}/owner.pending').readAsString(),
        'partial',
      );
    },
  );

  test(
    'explicit recognized abandoned cleanup never follows linked namespace',
    () async {
      final handle = await store.create();
      await File('${handle.directory.path}/sample.partial.mp4')
          .writeAsBytes([4]);
      await store.cleanAbandoned();
      expect(await handle.directory.exists(), isFalse);
      final unrelated = await Directory('${root.path}/unrelated').create();
      await store.root.delete();
      await Link(store.root.path).create(unrelated.path);
      await expectLater(store.create(), throwsFormatException);
      expect(await unrelated.exists(), isTrue);
    },
  );
}

class SampleRuntime extends FakeRuntime {
  SampleRuntime({this.failure}) : super([128]);
  final String? failure;
  final commands = <List<String>>[];
  bool cleared = false;
  @override
  Future<EngineInfo> initialize() async => EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: {if (failure != 'missingEncoder') 'h264_mediacodec', 'aac'},
    externalLibraries: [],
  );
  @override
  Future<MediaInfo> probe(String path) async {
    if (failure == 'truncated' && path.endsWith('sample.partial.mp4')) {
      return MediaInfo(
        format: videoInfo().format,
        duration: const Duration(seconds: 1),
        streams: videoInfo().streams,
      );
    }
    return videoInfo();
  }

  @override
  Future<NativeCommandResult> execute(
    List<String> args, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    commands.add(args);
    if (args.last.endsWith('.mp4')) {
      final file = await File(args.last).open(mode: FileMode.write);
      await file.truncate(
        failure == 'overflow' ? CompressionSamplePlan.maxPayloadBytes + 1 : 128,
      );
      await file.close();
      if (failure == 'native') return const NativeCommandResult(1);
    } else if (failure == 'decode') {
      return const NativeCommandResult(1);
    }
    return const NativeCommandResult(0);
  }

  @override
  Future<void> clear() async {
    cleared = true;
  }
}

/// Holds real engine boundaries without manufacturing a lease-only mock result.
class GatedSampleRuntime extends SampleRuntime {
  GatedSampleRuntime(this.boundary);
  final String boundary;
  final entered = Completer<void>(), executeDrain = Completer<void>();
  final clearing = Completer<void>(), clearDrain = Completer<void>();
  int cancelCount = 0;
  @override
  Future<NativeCommandResult> execute(
    List<String> args, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    final result = await super.execute(
      args,
      duration: duration,
      onProgress: onProgress,
    );
    if (args.last.endsWith('.mp4') == (boundary == 'encode')) {
      entered.complete();
      await executeDrain.future;
    }
    return result;
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
  }

  @override
  Future<void> clear() async {
    if (!clearing.isCompleted) clearing.complete();
    await clearDrain.future;
    await super.clear();
  }
}
