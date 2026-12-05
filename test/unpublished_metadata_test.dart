import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_types.dart';

void main() {
  late Directory root;
  late JobStore store;
  late File source;
  setUp(() async {
    final parent = await Directory('.build/unpublished-metadata-tests')
        .create(recursive: true);
    root = (await parent.createTemp('case-')).absolute;
    store = JobStore(root);
    source = await File(p.join(root.path, 'inputs', 'source.media'))
        .create(recursive: true);
    await source.writeAsBytes([1, 2, 3, 4]);
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  test('an unpublished completed/export revision cannot replace the committed request', () async {
    final job = await store.create(
      source,
      const JobRequest.audio(AudioTarget.mp3),
    );
    final original = File(p.join(root.path, 'jobs', '${job.id}.json'));
    final bytes = await original.readAsBytes();
    final temp = File('${original.path}.tmp');
    await temp.writeAsString(
      jsonEncode(
        job
            .update(
              state: JobState.completed,
              runCount: 99,
              exportState: ExportState.writing,
              exportAttemptId: 'never-committed-attempt',
            )
            .toJson(),
      ),
      flush: true,
    );
    final recovered = (await store.recover()).single;
    expect(recovered.state, JobState.ready);
    expect(recovered.runCount, 0);
    expect(recovered.exportState, ExportState.none);
    expect(await temp.exists(), isFalse);
    expect(await original.readAsBytes(), bytes);
    expect(await source.readAsBytes(), [1, 2, 3, 4]);
  });
  test('orphan first-write metadata is discarded; unknown layouts and linked originals are retained', () async {
    await store.initialize();
    final orphan = File(
      p.join(root.path, 'jobs', 'orphan-first-write.json.tmp'),
    );
    await orphan.writeAsString('{incomplete');
    final unknown = File(p.join(root.path, 'jobs', 'unknown.tmp'));
    await unknown.writeAsString('keep');
    final link = Link(
      p.join(root.path, 'jobs', 'linked-original-file.json.tmp'),
    );
    await link.create(source.path);
    expect(await store.recover(), isEmpty);
    expect(await orphan.exists(), isFalse);
    expect(await unknown.readAsString(), 'keep');
    expect(await link.exists(), isTrue);
    expect(store.warnings, isNotEmpty);
    expect(await source.readAsBytes(), [1, 2, 3, 4]);
  });
  test('failed writes preserve the old revision and cannot remove an unexpected temporary directory', () async {
    final job = await store.create(
      source,
      const JobRequest.audio(AudioTarget.mp3),
    );
    final original = File(p.join(root.path, 'jobs', '${job.id}.json'));
    final before = await original.readAsBytes();
    final directory = await Directory('${original.path}.tmp').create();
    final retained = await File(p.join(directory.path, 'retained'))
        .writeAsString('keep');
    await expectLater(
      store.save(job.update(state: JobState.processing)),
      throwsA(isA<FileSystemException>()),
    );
    expect(await retained.readAsString(), 'keep');
    expect(await original.readAsBytes(), before);
    expect((await store.recover()).single.state, JobState.ready);
    expect(await retained.exists(), isTrue);
    expect(store.warnings, isNotEmpty);
  });
}
