import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/platform/export_name.dart';
import 'package:video_converter/results/result_name_store.dart';

void main() {
  late Directory root;
  late ResultNameStore store;
  final sha = List.filled(64, 'a').join();
  final otherSha = List.filled(64, 'b').join();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('clipsail-result-names-');
    store = ResultNameStore(root);
  });
  tearDown(() async => root.delete(recursive: true));
  Future<ResultName> save(String name, {int? revision, String? digest}) =>
      store.rename(
        jobId: 'job-12345678',
        resultSha256: digest ?? sha,
        reviewedName: name,
        extension: 'mp4',
        expectedRevision: revision,
      );

  test(
    'name round-trips without moving result, receipt, or original',
    () async {
      final original = File('${root.path}/original.mp4');
      final receipt = File('${root.path}/artifact.json');
      await original.writeAsString('original bytes');
      await receipt.writeAsString('receipt bytes');
      final result = await save('Holiday.mp4');
      expect(result.revision, 1);
      expect(
        (await ResultNameStore(root).read('job-12345678', sha))?.name,
        'Holiday.mp4',
      );
      expect(await original.readAsString(), 'original bytes');
      expect(await receipt.readAsString(), 'receipt bytes');
      expect((await store.directory.list().toList()).length, 1);
    },
  );
  test('requires exact normalized reviewed name', () async {
    expect(ExportName.normalize('../My / film.mov', 'mp4'), 'My-film.mp4');
    await expectLater(save('../My / film.mov'), throwsFormatException);
    expect(await store.directory.exists(), isFalse);
  });
  test('stale revision cannot overwrite a later user rename', () async {
    await save('First.mp4');
    await save('Second.mp4', revision: 1);
    await expectLater(save('Stale.mp4', revision: 1), throwsStateError);
    expect((await store.read('job-12345678', sha))?.name, 'Second.mp4');
  });
  test('simultaneous stores serialize compare-and-swap', () async {
    final other = ResultNameStore(root);
    final outcomes = await Future.wait([
      save('First.mp4').then<Object>((v) => v, onError: (Object e) => e),
      other
          .rename(
            jobId: 'job-12345678',
            resultSha256: sha,
            reviewedName: 'Second.mp4',
            extension: 'mp4',
            expectedRevision: null,
          )
          .then<Object>((v) => v, onError: (Object e) => e),
    ]);
    expect(outcomes.whereType<ResultName>().length, 1);
    expect(outcomes.whereType<StateError>().length, 1);
    expect((await store.read('job-12345678', sha))?.revision, 1);
  });
  test(
    'name is bound to artifact bytes, new bytes need explicit rename',
    () async {
      await save('Old-result.mp4');
      expect(await store.read('job-12345678', otherSha), isNull);
      final revision = await store.revisionFor('job-12345678');
      await save('New-result.mp4', revision: revision, digest: otherSha);
      expect(await store.read('job-12345678', sha), isNull);
      expect(
        (await store.read('job-12345678', otherSha))?.name,
        'New-result.mp4',
      );
    },
  );
  test(
    'unknown future schema remains byte-identical after rejected rename',
    () async {
      await save('Keep.mp4');
      final file = File('${store.directory.path}/job-12345678.json');
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      json['schemaVersion'] = 2;
      await file.writeAsString(jsonEncode(json));
      final before = await file.readAsBytes();
      await expectLater(
        save('Overwrite.mp4', revision: 1),
        throwsFormatException,
      );
      expect(await file.readAsBytes(), before);
    },
  );
  test(
    'linked result-name directory cannot escape private workspace',
    () async {
      final external = await Directory.systemTemp.createTemp(
        'clipsail-external-names-',
      );
      addTearDown(() => external.delete(recursive: true));
      await Link(store.directory.path).create(external.path);
      await expectLater(
        save('Unsafe.mp4'),
        throwsA(isA<FileSystemException>()),
      );
      expect(await external.list().toList(), isEmpty);
    },
  );
  test('linked record retained and target not overwritten', () async {
    await store.directory.create();
    final external = File('${root.path}/outside.json');
    await external.writeAsString('protected');
    await Link('${store.directory.path}/job-12345678.json')
        .create(external.path);
    await expectLater(save('Unsafe.mp4'), throwsFormatException);
    expect(await external.readAsString(), 'protected');
    expect(
      await FileSystemEntity.type(
        '${store.directory.path}/job-12345678.json',
        followLinks: false,
      ),
      FileSystemEntityType.link,
    );
  });
}
