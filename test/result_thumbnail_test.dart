import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/media_types.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/media/result_thumbnail.dart';
import 'package:video_converter/storage/storage_budget.dart';

import 'support/session_fixture.dart' show sampleVideo;
import 'support/thumbnail_image.dart';
import 'video_plan_test.dart' show FakeRuntime;

class ThumbnailRuntime extends FakeRuntime {
  ThumbnailRuntime() : super([]);
  List<String>? arguments;
  int clears = 0, cancels = 0, calls = 0, probes = 0, capacity = 1 << 40;
  bool badImage = false;
  final entered = Completer<void>();
  Completer<void>? release;
  @override
  Future<EngineInfo> initialize() async => const EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: {'mjpeg'},
    externalLibraries: [],
  );
  @override
  Future<MediaInfo> probe(String path) async {
    probes++;
    return sampleVideo;
  }

  @override
  Future<int> availableBytes(Directory directory) async => capacity;
  @override
  Future<NativeCommandResult> execute(
    List<String> args, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    arguments = args;
    calls++;
    if (!entered.isCompleted) entered.complete();
    await release?.future;
    await File(args.last).writeAsBytes(badImage ? [1, 2, 3] : thumbnailImage());
    return const NativeCommandResult(0);
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }

  @override
  Future<void> clear() async {
    clears++;
  }
}

void main() {
  late Directory root;
  late ResultArtifact artifact;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('thumbnail-generator-');
    final input = await File('${root.path}/result with quote \' 雪.mp4')
        .writeAsBytes([7, 8, 9]);
    artifact = ResultArtifact(
      result: ConversionResult(
        file: input,
        media: sampleVideo,
        bytes: 3,
        attempts: 1,
        encoder: 'test',
        elapsed: Duration.zero,
      ),
      request: {},
      sourceBytes: 4,
      sourceSha256: 'a' * 64,
      resultSha256: 'b' * 64,
    );
  });
  tearDown(() => root.delete(recursive: true));

  test('single bounded frame uses verified output, no original/probe, runtime drains', () async {
    final runtime = ThumbnailRuntime();
    final image = await ResultThumbnailGenerator(runtime: runtime)
        .generate(artifact, File('${root.path}/frame.jpg'), () => true);
    expect(image, thumbnailImage());
    final args = runtime.arguments!;
    expect(args[args.indexOf('-i') + 1], artifact.result.file.path);
    expect(args[args.indexOf('-frames:v') + 1], '1');
    expect(args[args.indexOf('-vf') + 1], 'scale=320:180,setsar=1');
    expect(args[args.indexOf('-fs') + 1], '65536');
    expect(args, containsAll(['-n', '-an', '-sn', '-dn']));
    expect(runtime.clears, 1);
    expect(await artifact.result.file.readAsBytes(), [7, 8, 9]);
  });

  test('staged source path probes under the same bounded runtime and uses one silent frame', () async {
    final runtime = ThumbnailRuntime();
    final image = await ResultThumbnailGenerator(runtime: runtime)
        .generateInput(
          artifact.result.file,
          File('${root.path}/source-frame.jpg'),
          () => true,
        );
    expect(image, thumbnailImage());
    expect(runtime.probes, 1);
    expect(runtime.calls, 1);
    expect(
      runtime.arguments![runtime.arguments!.indexOf('-i') + 1],
      artifact.result.file.path,
    );
    expect(
      runtime.arguments,
      containsAll(['-frames:v', '1', '-an', '-sn', '-dn', '-n']),
    );
    expect(runtime.clears, 1);
  });
  test('stale staged-source lease cannot begin probe or extraction', () async {
    final runtime = ThumbnailRuntime();
    await expectLater(
      ResultThumbnailGenerator(runtime: runtime).generateInput(
        artifact.result.file,
        File('${root.path}/stale.jpg'),
        () => false,
      ),
      throwsA(isA<MediaFailure>()),
    );
    expect(runtime.probes, 0);
    expect(runtime.calls, 0);
  });
  test(
    'cancel retains owner until actual native completion and clear',
    () async {
      final runtime = ThumbnailRuntime()..release = Completer<void>();
      final generator = ResultThumbnailGenerator(runtime: runtime);
      var finished = false;
      final work = generator.generate(
        artifact,
        File('${root.path}/frame.jpg'),
        () => true,
      );
      final expectation = expectLater(
        work,
        throwsA(isA<MediaFailure>()),
      ).whenComplete(() => finished = true);
      await runtime.entered.future;
      await generator.cancel();
      expect(finished, isFalse);
      expect(runtime.clears, 0);
      runtime.release!.complete();
      await expectation;
      expect(runtime.cancels, 1);
      expect(runtime.clears, 1);
    },
  );

  test(
    'capacity pressure cancels but does not clear an unfinished session',
    () async {
      final runtime = ThumbnailRuntime()..release = Completer<void>();
      final generator = ResultThumbnailGenerator(runtime: runtime);
      final work = expectLater(
        generator.generate(
          artifact,
          File('${root.path}/pressure.jpg'),
          () => true,
        ),
        throwsA(isA<MediaFailure>()),
      );
      await runtime.entered.future;
      runtime.capacity = 0;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(runtime.cancels, 1);
      expect(runtime.clears, 0);
      runtime.release!.complete();
      await work;
      expect(runtime.clears, 1);
    },
  );

  test('storage denial and invalid image never return preview bytes', () async {
    final denied = ThumbnailRuntime()..capacity = StorageBudget.reserveBytes;
    await expectLater(
      ResultThumbnailGenerator(runtime: denied)
          .generate(artifact, File('${root.path}/denied.jpg'), () => true),
      throwsA(isA<MediaFailure>()),
    );
    expect(denied.arguments, isNull);
    expect(denied.clears, 1);
    final bad = ThumbnailRuntime()..badImage = true;
    await expectLater(
      ResultThumbnailGenerator(runtime: bad)
          .generate(artifact, File('${root.path}/bad.jpg'), () => true),
      throwsFormatException,
    );
    expect(bad.clears, 1);
  });
}
