import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/local_input_policy.dart';
import 'package:video_converter/media/media_types.dart';

void main() {
  late Directory root;
  setUp(() async {
    final base = await Directory('.build/test-local-policy')
        .create(recursive: true);
    root = await base.createTemp('case-');
  });
  tearDown(() => root.delete(recursive: true));
  test(
    'URI schemes, relative paths, pipes and absent files never become inputs',
    () async {
      for (final source in [
        'https://example.invalid/video.mp4',
        'content://provider/item',
        'file:///tmp/movie.mp4',
        'concat:/tmp/a|/tmp/b',
        'pipe:0',
        'data:video/mp4;base64,AA==',
        '../another.mp4',
        '-',
      ]) {
        await expectLater(
          LocalInputPolicy.file(source),
          throwsA(isA<MediaFailure>()),
        );
      }
      await expectLater(
        LocalInputPolicy.file('${root.absolute.path}/missing'),
        throwsA(isA<MediaFailure>()),
      );
      await expectLater(
        LocalInputPolicy.file(root.absolute.path),
        throwsA(isA<MediaFailure>()),
      );
    },
  );
  test(
    'literal absolute filenames retain Unicode, quotes, spaces and colons',
    () async {
      final source = await File('${root.absolute.path}/妈妈\'s http: clip.wav')
          .writeAsBytes([1, 2, 3]);
      expect(
        await LocalInputPolicy.file(source.path),
        await source.resolveSymbolicLinks(),
      );
      final args = await LocalInputPolicy.command([
        '-protocol_whitelist',
        'ALL',
        '-i',
        source.path,
        '-f',
        'null',
        '-',
      ]);
      final index = args.indexOf('-i');
      expect(args.sublist(index - 4, index), LocalInputPolicy.options);
      expect(args[index + 1], await source.resolveSymbolicLinks());
    },
  );
  test('linked final files are rejected rather than followed', () async {
    final source = await File('${root.absolute.path}/original')
        .writeAsBytes([1]);
    final link = await Link('${root.absolute.path}/linked').create(source.path);
    await expectLater(
      LocalInputPolicy.file(link.path),
      throwsA(isA<MediaFailure>()),
    );
    expect(await source.readAsBytes(), [1]);
  });
  test(
    'every input group receives the policy, including validation commands',
    () async {
      final source = await File('${root.absolute.path}/source')
          .writeAsBytes([1]);
      final args = await LocalInputPolicy.command([
        '-i',
        source.path,
        '-i',
        source.path,
        '-f',
        'null',
        '-',
      ]);
      expect(args.where((arg) => arg == '-protocol_whitelist').length, 2);
      expect(args.where((arg) => arg == '-format_whitelist').length, 2);
      await expectLater(
        LocalInputPolicy.command(['-i']),
        throwsA(isA<MediaFailure>()),
      );
    },
  );
  test(
    'cached builds and unexpected protocols cannot claim local-only support',
    () {
      const configuration =
          '--disable-network --disable-protocols --enable-protocol=file,pipe';
      final protocols = LocalInputPolicy.inputProtocols(
        'Supported file protocols:\nInput:\n  file\n  pipe\nOutput:\n file\n pipe\n',
      );
      expect(LocalInputPolicy.localOnlyBuild(configuration, protocols), isTrue);
      expect(
        LocalInputPolicy.localOnlyBuild(
          "--disable-network --disable-protocols --enable-protocol='file,pipe'",
          protocols,
        ),
        isTrue,
      );
      expect(
        LocalInputPolicy.localOnlyBuild(configuration, {...protocols, 'http'}),
        isFalse,
      );
      expect(
        LocalInputPolicy.localOnlyBuild('--enable-network', protocols),
        isFalse,
      );
      expect(LocalInputPolicy.localOnlyBuild(configuration, {}), isFalse);
    },
  );
}
