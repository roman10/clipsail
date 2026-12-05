import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/media/result_thumbnail_verifier.dart';

void main() {
  late Directory root;
  late File file;
  final bytes = List<int>.filled(1024 * 1024, 17);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('thumbnail-verifier-');
    file = await File('${root.path}/output.mp4').writeAsBytes(bytes);
  });
  tearDown(() => root.delete(recursive: true));

  test('unchanged checks hash once per owner, native work forces a fresh full hash', () async {
    final verifier = ResultThumbnailVerifier(check: () {});
    final expected = sha256.convert(bytes).toString();
    expect(await verifier.hash(file), expected);
    expect(await verifier.hash(file), expected);
    expect(verifier.fullHashes, 1);
    expect(verifier.bytesRead, bytes.length);
    verifier.nativeReadCompleted();
    expect(await verifier.hash(file), expected);
    expect(verifier.fullHashes, 2);
    expect(verifier.bytesRead, bytes.length * 2);
  });

  test(
    'same-length mutation cannot reuse a memo even with restored mtime',
    () async {
      final verifier = ResultThumbnailVerifier(check: () {});
      final before = await verifier.hash(file);
      final modified = (await file.stat()).modified;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await file.writeAsBytes(List<int>.filled(bytes.length, 23));
      await file.setLastModified(modified);
      expect(await verifier.hash(file), isNot(before));
      expect(verifier.fullHashes, 2);
    },
  );

  test('cancellation stops after a 64 KiB chunk instead of hashing the whole result', () async {
    late ResultThumbnailVerifier verifier;
    verifier = ResultThumbnailVerifier(
      check: () {
        if (verifier.bytesRead >= ResultThumbnailVerifier.chunkBytes) {
          throw StateError('canceled');
        }
      },
    );
    await expectLater(verifier.hash(file), throwsStateError);
    expect(verifier.bytesRead, ResultThumbnailVerifier.chunkBytes);
    expect(verifier.bytesRead, lessThan(bytes.length));
  });

  test('deadline applies before any result verification read', () async {
    final verifier = ResultThumbnailVerifier(
      check: () {},
      deadline: Duration.zero,
    );
    await expectLater(verifier.hash(file), throwsFormatException);
    expect(verifier.bytesRead, 0);
    expect(verifier.fullHashes, 0);
  });

  test('linked result path is refused without reading its target', () async {
    final link = Link('${root.path}/linked.mp4');
    await link.create(file.path);
    final verifier = ResultThumbnailVerifier(check: () {});
    await expectLater(verifier.hash(File(link.path)), throwsFormatException);
    expect(verifier.bytesRead, 0);
  });
}
