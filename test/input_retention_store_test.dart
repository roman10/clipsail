import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_types.dart';
import 'package:video_converter/storage/input_retention_store.dart';

class InterruptedRetention extends InputRetentionStore {
  InterruptedRetention(
    super.root, {
    required super.isBusy,
    required super.selectedInputs,
    required super.clock,
    this.quarantine = false,
  });
  final bool quarantine;
  @override
  Future<void> afterAuthorization(String id) async {
    if (!quarantine) throw StateError('Process ended after authorization');
  }

  @override
  Future<void> afterQuarantine(String id) async {
    if (quarantine) throw StateError('Process ended after quarantine');
  }
}

void main() {
  late Directory root;
  late DateTime now;
  late List<String> selected;
  late bool busy;
  late InputRetentionStore retention;
  const id = 'synthetic-input-0001';
  File file(String path) => File('${root.path}/$path');
  Future<void> write(String path, String text) async {
    final target = file(path);
    await target.parent.create(recursive: true);
    await target.writeAsString(text, flush: true);
  }

  Future<StagedInput> input() async {
    const bytes = 'synthetic source bytes';
    await write('inputs/import-$id/source.media', bytes);
    await write(
      'inputs/import-$id/input.json',
      jsonEncode({
        'schemaVersion': 1,
        'attempt': id,
        'kind': 'files',
        'file': 'source.media',
        'bytes': bytes.length,
        'sha256': sha256.convert(utf8.encode(bytes)).toString(),
      }),
    );
    await write(
      'input-attempts/$id.json',
      jsonEncode({
        'schemaVersion': 1,
        'attempt': id,
        'kind': 'files',
        'phase': 'staged',
      }),
    );
    return InputStore(root).read(id);
  }

  Future<JobRecord> job(
    StagedInput input, {
    JobState state = JobState.interrupted,
  }) async {
    final store = JobStore(root);
    final record = (await store.create(
      input.file,
      const JobRequest.audio(AudioTarget.mp3),
    )).update(state: state);
    await store.save(record);
    return record;
  }

  setUp(() async {
    root = await Directory('.build/test-retention')
        .create(recursive: true)
        .then((d) => d.createTemp('retention-'));
    now = DateTime.now().toUtc();
    selected = [];
    busy = false;
    retention = InputRetentionStore(
      root,
      isBusy: () => busy,
      selectedInputs: () => selected,
      clock: () => now,
    );
  });
  tearDown(() => root.delete(recursive: true));

  test('first observation grants seven days; exact expiry removes only committed input bytes and attempt', () async {
    final source = await input();
    await retention.track(source);
    final deadline = now.add(const Duration(days: 7));
    expect((await retention.status(id))!.expiresAt, deadline);
    now = deadline.subtract(const Duration(microseconds: 1));
    expect((await retention.sweep()).expired, 0);
    expect(await source.file.exists(), isTrue);
    now = deadline;
    expect((await retention.sweep()).expired, 1);
    expect(await source.file.exists(), isFalse);
    expect(await file('input-attempts/$id.json').exists(), isFalse);
    expect((await retention.status(id))!.expired, isTrue);
    expect((await retention.recover()).retained, 0);
    await expectLater(retention.track(source), throwsFormatException);
  });

  test('expiry preserves completed output, job/history metadata and resolved export journal byte for byte', () async {
    final source = await input();
    await retention.track(source);
    final record = await job(source, state: JobState.completed);
    await write(
      'results/${record.id}/result-preserved/output.mp3',
      'retained result',
    );
    final journal = jsonEncode({
      'source': 'results/${record.id}/result-preserved/output.mp3',
      'phase': 'verified',
      'cleanupPending': false,
    });
    await write('export-journal/save-resolved.json', journal);
    final before = await file('jobs/${record.id}.json').readAsString();
    now = now.add(const Duration(days: 8));
    expect((await retention.sweep()).expired, 1);
    expect(await file('jobs/${record.id}.json').readAsString(), before);
    expect(
      await file('results/${record.id}/result-preserved/output.mp3')
          .readAsString(),
      'retained result',
    );
    expect(
      await file('export-journal/save-resolved.json').readAsString(),
      journal,
    );
  });

  test('current selection and active operation protect overdue input; rollback never advances expiry', () async {
    final source = await input();
    await retention.track(source);
    final started = now;
    now = now.add(const Duration(days: 8));
    selected = [source.file.path];
    expect((await retention.sweep()).expired, 0);
    selected = [];
    busy = true;
    await expectLater(retention.sweep(), throwsStateError);
    busy = false;
    now = started.subtract(const Duration(days: 1));
    expect((await retention.sweep()).expired, 0);
    expect(await source.file.exists(), isTrue);
  });

  test('a newer shared job extends protection without history metadata renewing it', () async {
    final source = await input();
    await retention.track(source);
    final record = await job(source);
    // Give the shared owner a later creation time, as a second user job would.
    final data = record.toJson();
    final later = now.add(const Duration(days: 5));
    data['createdAt'] = later.toIso8601String();
    await write('jobs/${record.id}.json', jsonEncode(data));
    now = now.add(const Duration(days: 8));
    expect((await retention.sweep()).expired, 0);
    expect(
      (await retention.status(id))!.expiresAt,
      later.add(const Duration(days: 7)),
    );
    final updated = JobRecord.fromJson(data).update(historyRemoved: true);
    await JobStore(root).save(updated);
    now = later.add(const Duration(days: 7));
    expect((await retention.sweep()).expired, 1);
    expect((await JobStore(root).load(record.id)).historyRemoved, isTrue);
  });

  for (final phase in ['writing', 'failed', 'interrupted']) {
    test(
      'historical uncertain $phase save protects overdue shared input',
      () async {
        final source = await input();
        await retention.track(source);
        final record = await job(source);
        await write(
          'export-journal/older-save.json',
          jsonEncode({
            'source': 'results/${record.id}/result-old/output.mp3',
            'phase': phase,
          }),
        );
        now = now.add(const Duration(days: 8));
        expect((await retention.sweep()).expired, 0);
        expect(await source.file.exists(), isTrue);
      },
    );
  }

  test('active, corrupt or unpublished job metadata and corrupt journal cannot authorize expiry', () async {
    final source = await input();
    await retention.track(source);
    final record = await job(source, state: JobState.processing);
    now = now.add(const Duration(days: 8));
    await expectLater(retention.sweep(), throwsFormatException);
    await write('jobs/${record.id}.json', 'broken');
    await expectLater(retention.sweep(), throwsFormatException);
    await file('jobs/${record.id}.json').delete();
    await write('jobs/unknown.tmp', 'pending');
    await expectLater(retention.sweep(), throwsFormatException);
    await file('jobs/unknown.tmp').delete();
    await write('export-journal/unknown.json', 'broken');
    expect((await retention.sweep()).retained, 1);
    expect(await source.file.exists(), isTrue);
  });

  for (final quarantine in [false, true]) {
    test(
      'committed expiry recovers after ${quarantine ? 'quarantine' : 'authorization'} before native import recovery',
      () async {
        final source = await input();
        await retention.track(source);
        await job(source);
        now = now.add(const Duration(days: 8));
        final interrupted = InterruptedRetention(
          root,
          isBusy: () => busy,
          selectedInputs: () => selected,
          clock: () => now,
          quarantine: quarantine,
        );
        expect((await interrupted.sweep()).retained, 1);
        expect((await retention.status(id))!.expired, isTrue);
        expect((await retention.recover()).retained, 0);
        expect(await source.file.exists(), isFalse);
        expect(await file('input-attempts/$id.json').exists(), isFalse);
      },
    );
  }

  test('an unchanged partial quarantine resumes after the native attempt was already removed', () async {
    final source = await input();
    await retention.track(source);
    now = now.add(const Duration(days: 8));
    final interrupted = InterruptedRetention(
      root,
      isBusy: () => busy,
      selectedInputs: () => selected,
      clock: () => now,
      quarantine: true,
    );
    await interrupted.sweep();
    await file('input-retention-trash/$id/source.media').delete();
    await file('input-attempts/$id.json').delete();
    expect((await retention.recover()).retained, 0);
    expect(
      await Directory('${root.path}/input-retention-trash/$id').exists(),
      isFalse,
    );
    expect((await retention.status(id))!.expired, isTrue);
  });

  test(
    'an expired source recreated at its original path cannot be admitted again',
    () async {
      final source = await input();
      await retention.track(source);
      now = now.add(const Duration(days: 8));
      await retention.sweep();
      await expectLater(input(), throwsFormatException);
      await expectLater(InputStore(root).read(id), throwsFormatException);
      expect((await retention.recover()).retained, 1);
      expect(await source.file.exists(), isTrue);
    },
  );

  test(
    'a newly selected input after authorization prevents the quarantine move',
    () async {
      final source = await input();
      await retention.track(source);
      now = now.add(const Duration(days: 8));
      final interrupted = InterruptedRetention(
        root,
        isBusy: () => busy,
        selectedInputs: () => selected,
        clock: () => now,
      );
      await interrupted.sweep();
      selected = [source.file.path];
      expect((await retention.recover()).retained, 1);
      expect(await source.file.exists(), isTrue);
      selected = [];
      expect((await retention.recover()).retained, 0);
    },
  );

  test('a partial unchanged quarantine drains; unknown or changed bytes and new references are retained', () async {
    final source = await input();
    await retention.track(source);
    now = now.add(const Duration(days: 8));
    final interrupted = InterruptedRetention(
      root,
      isBusy: () => busy,
      selectedInputs: () => selected,
      clock: () => now,
      quarantine: true,
    );
    await interrupted.sweep();
    final trash = 'input-retention-trash/$id';
    await file('$trash/source.media').delete();
    await write('$trash/input.json', 'changed');
    expect((await retention.recover()).retained, 1);
    // The ledger manifest binds the remaining receipt; restore only the exact test bytes.
    final ledger = jsonDecode(
      await file('input-retention/$id.json').readAsString(),
    ) as Map;
    expect(ledger['manifest']['source.media']['sha256'], source.sha256);
    expect(await file('input-attempts/$id.json').exists(), isTrue);
  });

  test('unknown input layouts, linked files, changed source and invalid native attempt remain intact', () async {
    final source = await input();
    await retention.track(source);
    now = now.add(const Duration(days: 8));
    await write('inputs/import-$id/unknown', 'keep');
    expect((await retention.sweep()).retained, 1);
    await file('inputs/import-$id/unknown').delete();
    await Link('${root.path}/inputs/import-$id/unknown')
        .create(source.file.path);
    expect((await retention.sweep()).retained, 1);
    await Link('${root.path}/inputs/import-$id/unknown').delete();
    await write('input-attempts/$id.json.tmp', 'pending');
    expect((await retention.sweep()).retained, 1);
    await file('input-attempts/$id.json.tmp').delete();
    await source.file.writeAsString('changed source');
    expect((await retention.sweep()).retained, 1);
    expect((await retention.status(id))!.expired, isFalse);
  });

  test(
    'unpublished or malformed expiry metadata never authorizes deletion',
    () async {
      final source = await input();
      await retention.track(source);
      now = now.add(const Duration(days: 8));
      final ledger = file('input-retention/$id.json');
      await ledger.rename('${ledger.path}.tmp');
      expect((await retention.recover()).retained, 1);
      expect((await retention.sweep()).retained, 1);
      expect(await source.file.exists(), isTrue);
      await write(
        'input-retention/$id.json',
        jsonEncode({'schemaVersion': 1, 'attempt': id, 'expired': true}),
      );
      expect((await retention.recover()).retained, 2);
      expect(await source.file.exists(), isTrue);
    },
  );
}
