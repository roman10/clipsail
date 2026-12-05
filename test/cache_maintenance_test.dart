import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_types.dart';
import 'package:video_converter/storage/cache_maintenance.dart';
import 'package:video_converter/storage/storage_page.dart';

class InterruptedCleanup extends CacheMaintenance {
  InterruptedCleanup(super.root)
    : super(isBusy: () => false, selectedInputs: () => []);
  @override
  Future<void> afterQuarantine(String relative) async =>
      throw StateError('Process ended');
}

class PreviewMaintenance extends CacheMaintenance {
  PreviewMaintenance(super.root)
    : super(isBusy: () => false, selectedInputs: () => []);
  int cleanCalls = 0;
  final candidate = const CacheCandidate(
    'inputs/tone-reviewed',
    64,
    'known',
    'Unused generated input',
  );
  @override
  Future<int> recoverTrash() async => 0;
  @override
  Future<CacheInventory> inventory() async =>
      CacheInventory(128, cleanCalls == 0 ? [candidate] : [], []);
  @override
  Future<CacheCleanupResult> clean(
    List<CacheCandidate> reviewed, {
    DateTime? temporaryCutoff,
  }) async {
    expect(reviewed, [candidate]);
    cleanCalls++;
    return const CacheCleanupResult(1, 64, 0);
  }
}

void main() {
  late Directory root;
  late List<String> selected;
  late bool busy;
  late CacheMaintenance maintenance;
  File file(String relative) => File(p.join(root.path, relative));
  Future<File> write(String relative, [String body = 'synthetic']) async {
    final value = file(relative);
    await value.parent.create(recursive: true);
    return value.writeAsString(body, flush: true);
  }

  Future<File> generated(String name) =>
      write('inputs/tone-$name/synthetic tone.wav');
  Future<JobRecord> job(File source, {JobState state = JobState.ready}) async {
    final store = JobStore(root);
    var record = await store.create(
      source,
      const JobRequest.audio(AudioTarget.mp3),
    );
    if (state != JobState.ready) {
      record = record.update(state: state);
      await store.save(record);
    }
    return record;
  }

  Future<void> imported(String id) async {
    final body = utf8.encode('synthetic-import-$id');
    final dir = 'inputs/import-$id';
    await write('$dir/source.media', utf8.decode(body));
    await write(
      '$dir/input.json',
      jsonEncode({
        'schemaVersion': 1,
        'attempt': id,
        'kind': 'files',
        'file': 'source.media',
        'bytes': body.length,
        'sha256': sha256.convert(body).toString(),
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
  }

  setUp(() async {
    final fixtures = await Directory('.build/cache-maintenance-tests')
        .create(recursive: true);
    root = (await fixtures.createTemp('cache-contract-')).absolute;
    selected = [];
    busy = false;
    maintenance = CacheMaintenance(
      root,
      isBusy: () => busy,
      selectedInputs: () => selected,
    );
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('every saved job and current selection lease inputs; results/reports/journals never candidates', () async {
    for (final state in [
      JobState.ready,
      JobState.completed,
      JobState.failed,
      JobState.interrupted,
      JobState.canceled,
    ]) {
      await job(await generated(state.name), state: state);
    }
    final shared = await generated('shared');
    await job(shared);
    await job(shared);
    selected.add((await generated('selected')).path);
    await generated('unused');
    await imported('unused-import-01');
    await write('results/retained-job-01/result-12345678/result.mp3');
    await write('diagnostics/report-12345678/diagnostics.json', '{}');
    await write('export-journal/12345678.json', '{"phase":"interrupted"}');
    final before = await maintenance.inventory();
    expect(before.candidates.map((e) => e.path).toSet(), {
      'inputs/tone-unused',
      'inputs/import-unused-import-01',
    });
    expect(before.bytes, greaterThan(before.reclaimableBytes));
    final result = await maintenance.clean(before.candidates);
    expect(result.removed, 2);
    expect(result.skipped, 0);
    expect(await shared.exists(), isTrue);
    expect(await File(selected.single).exists(), isTrue);
    expect(
      await file('input-attempts/unused-import-01.json').exists(),
      isFalse,
    );
    expect(
      await file('results/retained-job-01/result-12345678/result.mp3')
          .readAsString(),
      'synthetic',
    );
    expect(
      await file('diagnostics/report-12345678/diagnostics.json').readAsString(),
      '{}',
    );
    expect(
      await file('export-journal/12345678.json').readAsString(),
      '{"phase":"interrupted"}',
    );
  });

  test('reviewed cleanup skips new references and same-length byte changes; no newly eligible additions', () async {
    final referenced = await generated('referenced');
    final changed = await generated('changed');
    final eligible = await generated('eligible');
    final reviewed = (await maintenance.inventory()).candidates;
    await job(referenced);
    await changed.writeAsString('SYNTHETIC'); // same byte count
    final later = await generated('later');
    final result = await maintenance.clean(reviewed);
    expect(result.removed, 1);
    expect(result.skipped, 2);
    expect(await eligible.exists(), isFalse);
    expect(await referenced.exists(), isTrue);
    expect(await changed.readAsString(), 'SYNTHETIC');
    expect(await later.exists(), isTrue);
  });

  test('busy owners and changing selection prevent cleanup', () async {
    final source = await generated('new-selection');
    final reviewed = (await maintenance.inventory()).candidates;
    busy = true;
    await expectLater(maintenance.clean(reviewed), throwsStateError);
    await expectLater(maintenance.recoverTrash(), throwsStateError);
    busy = false;
    selected.add(source.path);
    expect((await maintenance.clean(reviewed)).skipped, 1);
    expect(await source.exists(), isTrue);
  });

  test('unknown or active job references retain all caches; unpublished work clears only after references are known', () async {
    final source = await generated('retained');
    await write('jobs/12345678.json', '{broken');
    await write('results/12345678/pending-12345678/result.mp4');
    await write('diagnostics/pending-12345678/diagnostics.json', '{}');
    var value = await maintenance.inventory();
    expect(value.warnings, isNotEmpty);
    expect(value.candidates, isEmpty);
    await file('jobs/12345678.json').delete();
    value = await maintenance.inventory();
    expect(
      value.candidates.map((e) => e.path),
      contains('diagnostics/pending-12345678'),
    );
    await maintenance.clean(
      value.candidates.where((e) => e.path.startsWith('diagnostics/')).toList(),
    );
    await job(source, state: JobState.processing);
    value = await maintenance.inventory();
    expect(value.candidates, isEmpty);
    expect(value.warnings, isNotEmpty);
    expect(await source.exists(), isTrue);
  });

  test('linked input trees and sidecar parents never cause reads/deletion outside the workspace', () async {
    final externalFixtures = await Directory(
      '.build/cache-maintenance-external-tests',
    ).create(recursive: true);
    final outside = (await externalFixtures.createTemp('cache-external-'))
        .absolute;
    try {
      final original = await File(p.join(outside.path, 'original'))
          .writeAsString('ORIGINAL');
      final source = await generated('linked');
      await Link(p.join(source.parent.path, 'nested')).create(outside.path);
      await imported('linked-record-01');
      await Directory(p.join(root.path, 'input-attempts'))
          .delete(recursive: true);
      await Link(p.join(root.path, 'input-attempts')).create(outside.path);
      final value = await maintenance.inventory();
      expect(value.candidates, isEmpty);
      expect(value.warnings, isNotEmpty);
      expect(await original.readAsString(), 'ORIGINAL');
      await maintenance.clean(value.candidates);
      expect(await original.readAsString(), 'ORIGINAL');
    } finally {
      await outside.delete(recursive: true);
    }
  });

  test('committed quarantine resumes before import recovery, without provider access', () async {
    await imported('interrupted-import-01');
    final reviewed = (await maintenance.inventory()).candidates;
    await expectLater(
      InterruptedCleanup(root).clean(reviewed),
      throwsStateError,
    );
    expect(
      await file('inputs/import-interrupted-import-01/source.media').exists(),
      isFalse,
    );
    expect(
      await file('input-attempts/interrupted-import-01.json').exists(),
      isTrue,
    );
    final fresh = CacheMaintenance(
      root,
      isBusy: () => false,
      selectedInputs: () => [],
    );
    expect(await fresh.recoverTrash(), 0);
    expect(
      await file('input-attempts/interrupted-import-01.json').exists(),
      isFalse,
    );
    expect(await fresh.trash.list().toList(), isEmpty);
  });

  test('partial deletion resumes; conflicting originals, unknown trash and links remain retained', () async {
    await imported('partial-import-01');
    final reviewed = (await maintenance.inventory()).candidates;
    await expectLater(
      InterruptedCleanup(root).clean(reviewed),
      throwsStateError,
    );
    final quarantined =
        (await maintenance.trash.list().toList()).single as Directory;
    await file('input-attempts/partial-import-01.json').delete();
    await File(p.join(quarantined.path, 'input.json')).delete();
    expect(await maintenance.recoverTrash(), 0);
    final generatedInput = await generated('conflict');
    await expectLater(
      InterruptedCleanup(root)
          .clean((await maintenance.inventory()).candidates),
      throwsStateError,
    );
    await generatedInput.parent.create();
    await generatedInput.writeAsString('new copy');
    await Directory(p.join(maintenance.trash.path, 'unknown')).create();
    expect(await maintenance.recoverTrash(), 2);
    expect(await generatedInput.readAsString(), 'new copy');
  });

  test('pending conversion cleanup leaves committed siblings and unknown layouts unchanged', () async {
    final output = await Directory(p.join(root.path, 'results/12345678'))
        .create(recursive: true);
    final pending = await output.createTemp('pending-');
    await File(p.join(pending.path, 'result.mp4')).writeAsString('partial');
    await write('results/12345678/result-12345678/result.mp4', 'committed');
    await write('inputs/unknown-user-folder/keep.media');
    final value = await maintenance.inventory();
    expect(value.candidates.map((e) => e.path), [
      p.relative(pending.path, from: root.path),
    ]);
    await maintenance.clean(value.candidates);
    expect(await pending.exists(), isFalse);
    expect(
      await file('results/12345678/result-12345678/result.mp4').readAsString(),
      'committed',
    );
    expect(
      await file('inputs/unknown-user-folder/keep.media').exists(),
      isTrue,
    );
  });

  test('automatic temp cleanup observes 24 hours, excludes staged inputs and committed results, and skips renewed files', () async {
    final at = DateTime.now().toUtc();
    await write('results/test-job-0001/pending-abcdef/chunk', 'old temp');
    await write('results/test-job-0001/result-abcdef/result.mp4', 'committed');
    await write(
      'diagnostics/pending-test-report-0001/report',
      'temporary report',
    );
    await generated('old-unreferenced');
    expect(
      (await maintenance.expireTemporary(at.add(const Duration(hours: 23))))
          .removed,
      0,
    );
    await file('results/test-job-0001/pending-abcdef/chunk')
        .setLastModified(at.add(const Duration(hours: 24)));
    expect(
      (await maintenance.expireTemporary(at.add(const Duration(hours: 25))))
          .removed,
      1,
    );
    expect(
      await file('results/test-job-0001/pending-abcdef/chunk').exists(),
      isTrue,
    );
    expect(
      await file('diagnostics/pending-test-report-0001/report').exists(),
      isFalse,
    );
    expect(
      await file('results/test-job-0001/result-abcdef/result.mp4')
          .readAsString(),
      'committed',
    );
    expect(
      await file('inputs/tone-old-unreferenced/synthetic tone.wav').exists(),
      isTrue,
    );
    expect(
      (await maintenance.expireTemporary(at.add(const Duration(hours: 49))))
          .removed,
      1,
    );
  });

  test('category totals include retained output and recovery data without changing cleanup authority', () async {
    await write('inputs/tone-unused/file.wav', '123');
    await write('results/retained-result/output.mp4', '12345');
    await write('export-journal/retained.json', '12');
    await write('diagnostics/committed/report.txt', '1234');
    final value = await maintenance.inventory();
    expect(value.bytes, 14);
    expect(value.categories, {
      'Staged inputs': 3,
      'Results and conversion work': 5,
      'Job records and recovery data': 2,
      'Support reports': 4,
    });
    expect(value.categories.values.fold<int>(0, (a, b) => a + b), value.bytes);
    expect(value.candidates.map((c) => c.path), ['inputs/tone-unused']);
    await maintenance.clean(value.candidates);
    expect(
      await file('results/retained-result/output.mp4').readAsString(),
      '12345',
    );
    expect(await file('export-journal/retained.json').readAsString(), '12');
    expect(
      await file('diagnostics/committed/report.txt').readAsString(),
      '1234',
    );
  });

  testWidgets(
    'storage confirmation stays reachable on a small phone at 200 percent text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final preview = PreviewMaintenance(root);
      await tester.pumpWidget(
        MaterialApp(home: StoragePage(maintenance: preview)),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Clear unused temporary copies'),
        180,
      );
      await tester.tap(find.text('Clear unused temporary copies'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Keep copies'));
      await tester.tap(find.text('Keep copies'));
      await tester.pumpAndSettle();
      expect(preview.cleanCalls, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'storage review explains scope; cancel keeps files and explicit confirmation clears reviewed copies',
    (tester) async {
      final preview = PreviewMaintenance(root);
      await tester.pumpWidget(
        MaterialApp(home: StoragePage(maintenance: preview)),
      );
      await tester.pumpAndSettle();
      final action = find.text('Clear unused temporary copies');
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Originals, saved jobs, completed results'),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep copies'));
      await tester.pumpAndSettle();
      expect(preview.cleanCalls, 0);
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear copies'));
      await tester.pumpAndSettle();
      expect(preview.cleanCalls, 1);
      expect(find.textContaining('Cleared 1 temporary copies'), findsOneWidget);
    },
  );
}
