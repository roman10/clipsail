import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/storage/result_thumbnail_store.dart';
import 'package:video_converter/storage/cache_maintenance.dart';

import 'support/thumbnail_image.dart';

void main() {
  late Directory root;
  late ResultThumbnailStore cache;
  String digest(int n) => n.toRadixString(16).padLeft(64, '0');
  setUp(() async {
    root = await Directory.systemTemp.createTemp('thumbnail-cache-');
    cache = ResultThumbnailStore(root);
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'atomic envelopes bind digest and JPEG hash, do not touch results',
    () async {
      final original = await File('${root.path}/sentinel')
          .writeAsString('preserve');
      final jpeg = thumbnailImage();
      await cache.write(digest(1), jpeg);
      expect(await cache.read(digest(1)), jpeg);
      expect(await cache.read(digest(2)), isNull);
      final file = File('${cache.directory.path}/${digest(1)}.json');
      final inventory = await CacheMaintenance(
        root,
        isBusy: () => false,
        selectedInputs: () => [],
      ).inventory();
      expect(inventory.categories['Library previews'], await file.length());
      expect(inventory.candidates, isEmpty);
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      json['sha256'] = digest(0);
      await file.writeAsString(jsonEncode(json));
      await expectLater(cache.read(digest(1)), throwsFormatException);
      expect(await original.readAsString(), 'preserve');
    },
  );

  test('quota evicts only verified derived entries, oldest first', () async {
    for (var i = 1; i <= ResultThumbnailStore.maximumEntries; i++) {
      await cache.write(digest(i), thumbnailImage());
      await File('${cache.directory.path}/${digest(i)}.json')
          .setLastModified(DateTime.utc(2020, 1, i));
    }
    await cache.write(digest(33), thumbnailImage());
    expect(await cache.read(digest(1)), isNull);
    expect(await cache.read(digest(33)), thumbnailImage());
    expect(await cache.directory.list().length, 32);
  });

  test('unknown and linked entries retain bytes and refuse writes', () async {
    await cache.prepare(digest(1));
    final unknown = await File('${cache.directory.path}/unrecognized')
        .writeAsString('retain');
    await expectLater(
      cache.write(digest(1), thumbnailImage()),
      throwsFormatException,
    );
    expect(await unknown.readAsString(), 'retain');
    await unknown.delete();
    final target = await File('${root.path}/outside-cache')
        .writeAsString('preserve');
    await Link('${cache.directory.path}/${digest(2)}.json').create(target.path);
    await expectLater(cache.prepare(digest(3)), throwsFormatException);
    expect(await target.readAsString(), 'preserve');
  });

  test('linked cache root is never followed', () async {
    final outside = await Directory('${root.path}/elsewhere').create();
    await Link(cache.directory.path).create(outside.path);
    await expectLater(cache.read(digest(1)), throwsFormatException);
    expect(await outside.list().isEmpty, isTrue);
  });

  test(
    'bounded scratch recovery and canceled publication leave no entry',
    () async {
      await cache.prepare(digest(1));
      await cache.scratch(digest(1)).writeAsBytes([1, 2]);
      await cache.prepare(digest(2));
      expect(await cache.scratch(digest(1)).exists(), isFalse);
      await expectLater(
        cache.write(digest(2), thumbnailImage(), current: () => false),
        throwsStateError,
      );
      expect(await cache.read(digest(2)), isNull);
      expect(await cache.directory.list().isEmpty, isTrue);
    },
  );

  test('corrupt, oversized and unbounded-dimension JPEGs are refused', () {
    expect(
      () => ResultThumbnailStore.validateImage([255, 216, 255, 217]),
      throwsFormatException,
    );
    final huge = List<int>.filled(
      ResultThumbnailStore.maximumImageBytes + 1,
      0,
    );
    expect(
      () => ResultThumbnailStore.validateImage(huge),
      throwsFormatException,
    );
    final jpeg = thumbnailImage();
    final sof = List<int>.generate(
      jpeg.length - 1,
      (i) => i,
    ).firstWhere((i) => jpeg[i] == 255 && jpeg[i + 1] == 192);
    jpeg[sof + 5] = 127;
    jpeg[sof + 6] = 255;
    expect(
      () => ResultThumbnailStore.validateImage(jpeg),
      throwsFormatException,
    );
  });
}
