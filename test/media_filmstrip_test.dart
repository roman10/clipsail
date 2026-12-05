import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/media_filmstrip.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';

import 'video_plan_test.dart' show FakeRuntime, videoInfo;

void main() {
  late Directory root;
  late File input;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('filmstrip-test-');
    input = await File('${root.path}/source with quotes \' 雪.mp4')
        .writeAsBytes([1, 2, 3]);
  });
  tearDown(() => root.delete(recursive: true));
  test('six bounded frames use literal source, safe names, displayed dimensions and cleanup', () async {
    final runtime = FilmstripRuntime();
    final frames = await MediaFilmstrip(runtime: runtime)
        .extract(input: input, temporaryRoot: root);
    expect(frames.length, 6);
    expect(runtime.args.length, 6);
    for (var i = 0; i < 6; i++) {
      final args = runtime.args[i];
      expect(args[args.indexOf('-i') + 1], input.path);
      expect(args.last, endsWith('/frame-$i.jpg'));
      expect(args[args.indexOf('-vf') + 1], 'scale=120:160,setsar=1');
      expect(args[args.indexOf('-frames:v') + 1], '1');
      expect(args, contains('-n'));
    }
    expect(await root.list().map((e) => e.path).toList(), [input.path]);
    expect(runtime.cleared, isTrue);
    expect(await input.readAsBytes(), [1, 2, 3]);
  });
  for (final failure in ['native', 'oversized', 'corrupt', 'unsupported']) {
    test(
      '$failure preview failure cleans partials and clears runtime',
      () async {
        final runtime = FilmstripRuntime(failure: failure);
        await expectLater(
          MediaFilmstrip(runtime: runtime)
              .extract(input: input, temporaryRoot: root),
          throwsA(isA<MediaFailure>()),
        );
        expect(await root.list().map((e) => e.path).toList(), [input.path]);
        expect(runtime.cleared, isTrue);
      },
    );
  }
}

class FilmstripRuntime extends FakeRuntime {
  FilmstripRuntime({this.failure}) : super([]);
  final String? failure;
  final args = <List<String>>[];
  bool cleared = false;
  @override
  Future<EngineInfo> initialize() async => EngineInfo(
    ffmpegVersion: 'test',
    wrapperVersion: 'test',
    encoders: {if (failure != 'unsupported') 'mjpeg'},
    externalLibraries: [],
  );
  @override
  Future<MediaInfo> probe(String path) async => videoInfo(rotation: 90);
  @override
  Future<NativeCommandResult> execute(
    List<String> arguments, {
    Duration? duration,
    void Function(double)? onProgress,
  }) async {
    args.add(arguments);
    if (failure == 'native') return const NativeCommandResult(1);
    if (failure == 'oversized') {
      final handle = await File(arguments.last).open(mode: FileMode.write);
      await handle.truncate(MediaFilmstrip.maximumFrameBytes + 100);
      await handle.close();
    } else {
      await File(arguments.last).writeAsBytes(
        failure == 'corrupt' ? [1, 2, 3] : [0xff, 0xd8, 0xff, 0xd9],
      );
    }
    return const NativeCommandResult(0);
  }

  @override
  Future<void> clear() async {
    cleared = true;
  }
}
