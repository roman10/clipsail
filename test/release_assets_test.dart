import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../scripts/prepare_release_assets.dart';

void main() {
  late Directory parent, root;
  const codec = StandardMessageCodec();
  const kept = {
    'assets/licenses/条款.txt': [
      {'asset': 'assets/licenses/条款.txt'},
    ],
    'assets/art/logo.png': [
      {'asset': 'assets/art/2.0x/logo.png', 'dpr': 2.0},
    ],
  };
  final manifest = {
    ...kept,
    'assets/fixtures/private-test.mp4': [
      {'asset': 'assets/fixtures/private-test.mp4'},
    ],
  };
  late File binary;
  setUp(() async {
    parent = await Directory('.build/release-asset-tests')
        .create(recursive: true);
    parent = await parent.createTemp('filter-');
    root = await Directory('${parent.path}/flutter_assets').create();
    binary = File('${root.path}/AssetManifest.bin');
    final bytes = codec.encodeMessage(manifest)!;
    await binary.writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    final notice = File('${root.path}/assets/licenses/条款.txt');
    await notice.parent.create(recursive: true);
    await notice.writeAsString('keep exactly');
  });
  tearDown(() => parent.delete(recursive: true));

  test('store bundle retains Unicode and variants readable by Flutter while excluding fixture bytes', () async {
    final fixture = File('${root.path}/assets/fixtures/private-test.mp4');
    await fixture.parent.create(recursive: true);
    await fixture.writeAsBytes([1, 2, 3]);
    final legacy = File('${root.path}/AssetManifest.json');
    await legacy.writeAsString(jsonEncode(manifest));
    expect(prepareReleaseAssets(root), 1);
    expect(
      codec.decodeMessage(ByteData.sublistView(await binary.readAsBytes())),
      kept,
    );
    expect(jsonDecode(await legacy.readAsString()), kept);
    expect(
      await File('${root.path}/assets/licenses/条款.txt').readAsString(),
      'keep exactly',
    );
    expect(await fixture.parent.exists(), isFalse);
    expect(prepareReleaseAssets(root), 0);
  });

  test('linked fixture layout is rejected before changing either manifest or external bytes', () async {
    final outside = await Directory('${parent.path}/outside').create();
    final untouched = await File('${outside.path}/original')
        .writeAsBytes([7, 8]);
    await Link('${root.path}/assets/fixtures').create(outside.absolute.path);
    final before = await binary.readAsBytes();
    expect(() => prepareReleaseAssets(root), throwsFormatException);
    expect(await binary.readAsBytes(), before);
    expect(await untouched.readAsBytes(), [7, 8]);
  });

  test('linked legacy manifest cannot authorize changes to the build manifest or target', () async {
    final outside = await File('${parent.path}/legacy.json')
        .writeAsString('{}');
    await Link('${root.path}/AssetManifest.json').create(outside.absolute.path);
    final before = await binary.readAsBytes();
    expect(() => prepareReleaseAssets(root), throwsFormatException);
    expect(await binary.readAsBytes(), before);
    expect(await outside.readAsString(), '{}');
  });

  test(
    'unexpected root or malformed manifest cannot remove fixture files',
    () async {
      final fixture = File('${root.path}/assets/fixtures/private-test.mp4');
      await fixture.parent.create(recursive: true);
      await fixture.writeAsBytes([9]);
      expect(() => prepareReleaseAssets(parent), throwsFormatException);
      await binary.writeAsBytes([0]);
      expect(() => prepareReleaseAssets(root), throwsFormatException);
      expect(await fixture.readAsBytes(), [9]);
    },
  );
}
