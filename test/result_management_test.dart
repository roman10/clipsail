import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:video_converter/features/configure/audio_conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/jobs/result_deletion_store.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/file_types.dart';

import 'support/session_fixture.dart';

class FaultStore extends JobStore {
  FaultStore(super.root);
  bool failDeleted = false, failAfterCommit = false;
  @override
  Future<void> save(JobRecord record) async {
    if (failDeleted && record.state == JobState.deleted && !failAfterCommit) {
      throw const FileSystemException(
        'injected metadata write failure',
        '',
        OSError('injected', 28),
      );
    }
    await super.save(record);
    if (failDeleted && record.state == JobState.deleted) {
      throw const FileSystemException(
        'injected post-commit failure',
        '',
        OSError('injected', 28),
      );
    }
  }
}

class HeldDeletionStore extends ResultDeletionStore {
  HeldDeletionStore(super.root);
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> commit(
    ResultDeletionReview reviewed, {
    bool acknowledgeUncertainExports = false,
  }) async {
    entered.complete();
    await release.future;
    return super.commit(
      reviewed,
      acknowledgeUncertainExports: acknowledgeUncertainExports,
    );
  }
}

class HeldStore extends JobStore {
  HeldStore(super.root) {
    held = HeldDeletionStore(root);
  }
  late final HeldDeletionStore held;
  @override
  ResultDeletionStore get deletions => held;
}

void main() {
  late SessionFixture f;
  late JobRecord job;
  late File output;
  setUp(() async {
    f = await SessionFixture.create();
    await f.session.acquire(InputKind.files);
    await f.session.convertAudio(
      AudioConversionPlan.create(
        source: f.session.source!,
        capabilities: await f.engine.initialize(),
        target: AudioTarget.m4a,
      ),
    );
    job = f.session.currentJob!;
    output = f.session.result!.file;
  });
  tearDown(() => f.dispose());
  File marker() => File('${f.root.path}/result-deletions/${job.id}.json');
  JobRecord current() => f.session.jobs.retainedRecords.single;

  test('removing and restoring an entry preserves result, selected source, journals and durable ownership', () async {
    final before = await output.readAsBytes();
    final journals = await Directory('${f.root.path}/export-journal').create();
    final journal = await File('${journals.path}/retained.json')
        .writeAsString('private journal');
    await f.session.setHistoryRemoved(job.id, true);
    expect(f.session.jobs.records, isEmpty);
    expect(current().historyRemoved, isTrue);
    expect(await output.readAsBytes(), before);
    expect(await f.session.source!.input.file.readAsBytes(), [1, 2, 3, 4]);
    expect(await journal.readAsString(), 'private journal');
    final recovered = await JobStore(f.root).recover();
    expect(recovered.single.historyRemoved, isTrue);
    expect(recovered.single.state, JobState.completed);
    expect(f.session.preferredAudioTarget, AudioTarget.m4a);
    await f.session.setHistoryRemoved(job.id, false);
    expect(f.session.jobs.records.single.id, job.id);
    expect(f.engine.audioCount, 1);
  });

  test('deletion removes only the reviewed private outputs and keeps exact source and external bytes', () async {
    final external = await File('${f.root.path}/external-copy.m4a')
        .writeAsBytes(await output.readAsBytes());
    final journalDir = await Directory('${f.root.path}/export-journal')
        .create();
    final journal = await File('${journalDir.path}/verified-test.json')
        .writeAsString(
          jsonEncode({
            'source': job.resultPath,
            'attempt': 'verified-test',
            'phase': 'verified',
          }),
        );
    final journalBefore = await journal.readAsBytes();
    final review = await f.session.reviewResultDeletion(job.id);
    expect(review.bytes, greaterThan(job.resultBytes!));
    expect(review.uncertainExports, isFalse);
    await f.session.deleteResult(review);
    expect(current().state, JobState.deleted);
    expect(current().resultPath, isNull);
    expect(current().resultBytes, 4);
    expect(current().canRestart, isFalse);
    expect(current().resultDeletionPending, isFalse);
    expect(await output.exists(), isFalse);
    expect(await marker().exists(), isTrue);
    expect(await external.readAsBytes(), [9, 8, 7, 6]);
    expect(await journal.readAsBytes(), journalBefore);
    expect(await f.session.source!.input.file.readAsBytes(), [1, 2, 3, 4]);
    expect(await JobStore(f.root).artifact(current()), isNull);
    await expectLater(
      f.session.jobs.openResult(job.id),
      throwsA(isA<FileActionFailure>()),
    );
    await expectLater(f.session.jobs.run(job.id), throwsStateError);
    expect(
      f.platform.openCount +
          f.platform.writeCount +
          f.platform.shareCount +
          f.platform.checkCount,
      0,
    );
    expect(f.engine.audioCount, 1);
  });

  test(
    'a changed tree or stale durable revision rejects before authorization',
    () async {
      final review = await f.session.reviewResultDeletion(job.id);
      await output.writeAsBytes([0, 0, 0, 0]);
      await expectLater(
        f.session.deleteResult(review),
        throwsA(isA<ResultManagementFailure>()),
      );
      expect(await marker().exists(), isFalse);
      expect(await output.readAsBytes(), [0, 0, 0, 0]);
      await output.writeAsBytes([9, 8, 7, 6]);
      await f.session.setHistoryRemoved(job.id, true);
      await expectLater(
        f.session.deleteResult(review),
        throwsA(isA<ResultManagementFailure>()),
      );
      expect(await marker().exists(), isFalse);
      expect(await output.exists(), isTrue);
    },
  );

  test(
    'unknown layouts, links and another job source reference are retained',
    () async {
      final unknown = await File('${output.parent.path}/unrecognized')
          .writeAsString('keep');
      await expectLater(
        f.session.reviewResultDeletion(job.id),
        throwsFormatException,
      );
      await unknown.delete();
      final link = await Link('${output.parent.path}/result.mp3')
          .create(f.session.source!.input.file.path);
      await expectLater(
        f.session.reviewResultDeletion(job.id),
        throwsFormatException,
      );
      await link.delete();
      final other = await f.session.jobs.store.create(
        output,
        const JobRequest.audio(AudioTarget.mp3),
      );
      await f.session.jobs.store.save(
        other.update(state: JobState.failed, historyRemoved: true),
      );
      await expectLater(
        f.session.reviewResultDeletion(job.id),
        throwsA(isA<ResultManagementFailure>()),
      );
      expect(await marker().exists(), isFalse);
      expect(await f.session.source!.input.file.readAsBytes(), [1, 2, 3, 4]);
      expect(await output.exists(), isTrue);
    },
  );

  test('a malformed own source pointing into the output tree cannot authorize deletion', () async {
    final file = File('${f.root.path}/jobs/${job.id}.json');
    final value = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    value['inputPath'] = job.resultPath;
    await file.writeAsString(jsonEncode(value));
    final malformed = await f.session.jobs.store.load(job.id);
    await expectLater(
      ResultDeletionStore(f.root).review(malformed),
      throwsA(isA<ResultManagementFailure>()),
    );
    expect(await output.exists(), isTrue);
  });

  test('uncertain earlier saves require explicit acknowledgement and journals remain byte-identical', () async {
    final dir = await Directory('${f.root.path}/export-journal').create();
    final old = await File('${dir.path}/older-attempt.json').writeAsString(
      jsonEncode({
        'source': job.resultPath,
        'attempt': 'older-attempt',
        'phase': 'interrupted',
        'cleanupPending': true,
      }),
    );
    final before = await old.readAsBytes();
    final review = await f.session.reviewResultDeletion(job.id);
    expect(review.uncertainExports, isTrue);
    await expectLater(
      f.session.deleteResult(review),
      throwsA(isA<ResultManagementFailure>()),
    );
    expect(await marker().exists(), isFalse);
    await f.session.deleteResult(review, acknowledgeUncertainExports: true);
    expect(await old.readAsBytes(), before);
    expect(current().state, JobState.deleted);
    expect(
      jsonDecode(await marker().readAsString())['acknowledgedUncertainExports'],
      isTrue,
    );
    expect(f.platform.checkCount + f.platform.writeCount, 0);
  });

  test(
    'prepared external journal cannot silently count as a resolved save',
    () async {
      final dir = await Directory('${f.root.path}/export-journal').create();
      await File('${dir.path}/prepared.json').writeAsString(
        jsonEncode({
          'source': job.resultPath,
          'attempt': 'prepared-attempt',
          'phase': 'prepared',
        }),
      );
      expect(
        (await f.session.reviewResultDeletion(job.id)).uncertainExports,
        isTrue,
      );
    },
  );

  test(
    'a failed authorization write leaves completion and bytes intact',
    () async {
      final review = await f.session.reviewResultDeletion(job.id);
      await File('${f.root.path}/result-deletions')
          .writeAsString('unknown object');
      await expectLater(
        f.session.deleteResult(review),
        throwsA(isA<FileSystemException>()),
      );
      expect(await output.exists(), isTrue);
      expect(current().state, JobState.completed);
    },
  );

  test('restart drains a committed authorization before it can restore a result receipt', () async {
    final service = ResultDeletionStore(f.root);
    final review = await service.review(job);
    await service.commit(review);
    expect(await output.exists(), isTrue);
    // Crash boundary: only durable authorization and the original completed record exist.
    final restored = await JobStore(f.root).recover();
    expect(restored.single.state, JobState.deleted);
    expect(restored.single.resultDeletionPending, isFalse);
    expect(await output.exists(), isFalse);
    expect(f.engine.audioCount, 1);
    expect(f.platform.writeCount + f.platform.checkCount, 0);
  });

  test('restart drains an unchanged partial quarantine without needing the removed receipt', () async {
    final service = ResultDeletionStore(f.root);
    await service.commit(await service.review(job));
    final trashParent = await Directory('${f.root.path}/result-deletion-trash')
        .create();
    final trash = await f.session.jobs.store
        .outputDirectory(job.id)
        .rename('${trashParent.path}/${job.id}');
    final relative = p.relative(
      output.path,
      from: f.session.jobs.store.outputDirectory(job.id).path,
    );
    await File('${trash.path}/${p.dirname(relative)}/artifact.json').delete();
    final restored = await JobStore(f.root).recover();
    expect(restored.single.state, JobState.deleted);
    expect(restored.single.resultDeletionPending, isFalse);
    expect(await trash.exists(), isFalse);
    expect(await marker().exists(), isTrue);
  });

  test('changed authorized source and changed quarantine are retained with a pending warning', () async {
    final service = ResultDeletionStore(f.root);
    await service.commit(await service.review(job));
    await output.writeAsBytes([0]);
    final store = JobStore(f.root);
    var restored = (await store.recover()).single;
    expect(restored.state, JobState.deleted);
    expect(restored.resultDeletionPending, isTrue);
    expect(await output.readAsBytes(), [0]);
    expect(store.warnings, isNotEmpty);
    final parent = await Directory('${f.root.path}/result-deletion-trash')
        .create();
    final sourceRoot = store.outputDirectory(job.id);
    final relative = p.relative(output.path, from: sourceRoot.path);
    final trash = await sourceRoot.rename('${parent.path}/${job.id}');
    restored = (await store.recover()).single;
    expect(restored.resultDeletionPending, isTrue);
    expect(await File('${trash.path}/$relative').readAsBytes(), [0]);
    await File('${trash.path}/$relative').writeAsBytes([9, 8, 7, 6]);
    restored = (await store.recover()).single;
    expect(restored.resultDeletionPending, isFalse);
    expect(await trash.exists(), isFalse);
  });

  test('full metadata failure retains deletion-backed state at the real revision and can later remove the entry', () async {
    final store = FaultStore(f.root)..failDeleted = true;
    final controller = JobController(store, f.engine, platform: f.platform);
    try {
      await controller.initialize();
      await controller.deleteResult(
        await controller.reviewResultDeletion(job.id),
      );
      var record = controller.retainedRecords.single;
      expect(record.state, JobState.deleted);
      expect(record.revision, job.revision);
      expect((await store.load(job.id)).state, JobState.completed);
      expect(await output.exists(), isFalse);
      store.failDeleted = false;
      await controller.setHistoryRemoved(job.id, true);
      record = (await store.recover()).single;
      expect(record.state, JobState.deleted);
      expect(record.historyRemoved, isTrue);
      expect(controller.records, isEmpty);
    } finally {
      controller.dispose();
    }
  });

  test('post-commit metadata failure proves the committed revision', () async {
    final store = FaultStore(f.root)
      ..failDeleted = true
      ..failAfterCommit = true;
    final controller = JobController(store, f.engine);
    try {
      await controller.initialize();
      await controller.deleteResult(
        await controller.reviewResultDeletion(job.id),
      );
      expect(controller.records.single.state, JobState.deleted);
      expect(
        controller.records.single.revision,
        (await store.load(job.id)).revision,
      );
    } finally {
      controller.dispose();
    }
  });

  test(
    'an uncommitted authorization and corrupt authorization never remove bytes',
    () async {
      final dir = await Directory('${f.root.path}/result-deletions').create();
      await File('${dir.path}/${job.id}.json.tmp').writeAsString('unpublished');
      expect(
        (await JobStore(f.root).recover()).single.state,
        JobState.completed,
      );
      await marker().writeAsString('{invalid');
      final store = JobStore(f.root);
      expect(await store.recover(), isEmpty);
      expect(store.warnings, isNotEmpty);
      expect(await output.exists(), isTrue);
    },
  );

  test('earlier and current oversized alternatives are deleted without losing historic bytes', () async {
    final store = JobStore(f.root);
    const request = JobRequest.video(
      VideoSettings(
        encoder: VideoEncoder.mediaCodec,
        targetBytes: 100000,
        retainOversized: true,
      ),
    );
    final created = await store.create(f.session.source!.input.file, request);
    final run = created.update(
      state: JobState.failed,
      runCount: 1,
      error: MediaError.targetUnreachable,
    );
    await store.save(run);
    final directory = await store
        .runOutputDirectory(run)
        .create(recursive: true);
    final pending = await directory.createTemp('pending-');
    final payload = await File('${pending.path}/result.mp4')
        .writeAsBytes(List.filled(420000, 1));
    final published = await ResultArtifact.publish(
      pending: pending,
      file: payload,
      source: f.session.source!.input.file,
      request: request.toJson(),
      media: sampleVideo,
      bytes: 420000,
      attempts: 1,
      encoder: 'h264_mediacodec',
      elapsed: Duration.zero,
      checkCanceled: () {},
      disposition: ArtifactDisposition.oversized,
    );
    await store.save(
      run.update(
        oversizedPath: store.relative(published.file.path),
        oversizedBytes: 420000,
      ),
    );
    final retry = (await store.load(created.id))
        .update(runCount: 2, clearOversized: true);
    await store.save(retry);
    final current = await Directory(
      '${store.runOutputDirectory(retry).path}/result-retried',
    ).create(recursive: true);
    final retried = await published.file.copy('${current.path}/result.mp4');
    await File('${published.file.parent.path}/oversized.json')
        .copy('${current.path}/oversized.json');
    await store.save(
      retry.update(
        oversizedPath: store.relative(retried.path),
        oversizedBytes: 420000,
      ),
    );
    final controller = JobController(store, f.engine);
    try {
      await controller.initialize();
      await controller.deleteResult(
        await controller.reviewResultDeletion(created.id),
      );
      final deleted = (await store.recover()).firstWhere(
        (r) => r.id == created.id,
      );
      expect(deleted.state, JobState.deleted);
      expect(deleted.resultBytes, 420000);
      expect(deleted.oversizedPath, isNull);
      expect(await published.file.exists(), isFalse);
      expect(await retried.exists(), isFalse);
      expect(await f.session.source!.input.file.readAsBytes(), [1, 2, 3, 4]);
    } finally {
      controller.dispose();
    }
  });

  test('a changed durable writer after authorization is retained and never overwritten', () async {
    final store = JobStore(f.root);
    await store.deletions.commit(await store.deletions.review(job));
    await store.save(job.update(state: JobState.failed, runCount: 99));
    expect(await store.recover(), isEmpty);
    expect((await store.load(job.id)).runCount, 99);
    expect(await output.exists(), isTrue);
  });

  test(
    'unknown quarantine additions and links retain every remaining file',
    () async {
      final store = JobStore(f.root);
      await store.deletions.commit(await store.deletions.review(job));
      final parent = await Directory('${f.root.path}/result-deletion-trash')
          .create();
      final trash = await store
          .outputDirectory(job.id)
          .rename('${parent.path}/${job.id}');
      final unknown = await File('${trash.path}/unknown').writeAsString('keep');
      expect((await store.recover()).single.resultDeletionPending, isTrue);
      expect(await unknown.readAsString(), 'keep');
      await unknown.delete();
      final link = await Link('${trash.path}/result-unrecognized')
          .create(f.session.source!.input.file.absolute.path);
      expect((await store.recover()).single.resultDeletionPending, isTrue);
      expect(await f.session.source!.input.file.readAsBytes(), [1, 2, 3, 4]);
      await link.delete();
      expect((await store.recover()).single.resultDeletionPending, isFalse);
    },
  );

  test('an output and quarantine conflict preserves both trees', () async {
    final store = JobStore(f.root);
    await store.deletions.commit(await store.deletions.review(job));
    final trash = await Directory(
      '${f.root.path}/result-deletion-trash/${job.id}',
    ).create(recursive: true);
    final sentinel = await File('${trash.path}/keep').writeAsString('conflict');
    expect((await store.recover()).single.resultDeletionPending, isTrue);
    expect(await output.exists(), isTrue);
    expect(await sentinel.readAsString(), 'conflict');
  });

  test(
    'the quarantine parent cannot redirect deletion through a link',
    () async {
      final store = JobStore(f.root);
      await store.deletions.commit(await store.deletions.review(job));
      final outside = await Directory('${f.root.path}/unrelated').create();
      final sentinel = await File('${outside.path}/keep')
          .writeAsString('preserve');
      final link = await Link('${f.root.path}/result-deletion-trash')
          .create(outside.absolute.path);
      expect((await store.recover()).single.resultDeletionPending, isTrue);
      expect(await output.exists(), isTrue);
      expect(await sentinel.readAsString(), 'preserve');
      await link.delete();
    },
  );

  test(
    'a deletion authorization prevents a stale restart from encoding',
    () async {
      final store = JobStore(f.root);
      final original = store.outputDirectory(job.id);
      final held = await original.rename('${f.root.path}/held-output');
      await store.save(job.update(state: JobState.interrupted));
      final controller = JobController(store, f.engine);
      try {
        await controller.initialize();
        await held.rename(original.path);
        final record = controller.records.single;
        await store.deletions.commit(await store.deletions.review(record));
        await expectLater(
          controller.run(job.id),
          throwsA(isA<ResultManagementFailure>()),
        );
        expect(controller.records.single.state, JobState.deleted);
        expect((await store.load(job.id)).state, JobState.deleted);
        expect(f.engine.audioCount, 1);
      } finally {
        controller.dispose();
      }
    },
  );

  test('management owns the operation until commit drains, excluding encoding, export and recovery', () async {
    final store = HeldStore(f.root);
    final controller = JobController(store, f.engine, platform: f.platform);
    try {
      await controller.initialize();
      final review = await controller.reviewResultDeletion(job.id);
      final deleting = controller.deleteResult(review);
      await store.held.entered.future;
      expect(controller.isRunning, isTrue);
      var idle = false;
      final drain = controller.whenIdle().then((_) => idle = true);
      await expectLater(controller.initialize(), throwsA(isA<MediaFailure>()));
      await expectLater(
        controller.shareResult(job.id),
        throwsA(isA<FileActionFailure>()),
      );
      await expectLater(
        controller.createAndRun(
          f.session.source!.input.file,
          const JobRequest.audio(AudioTarget.mp3),
        ),
        throwsA(isA<MediaFailure>()),
      );
      expect(idle, isFalse);
      store.held.release.complete();
      await deleting;
      await drain;
      expect(idle, isTrue);
      expect(controller.records.single.state, JobState.deleted);
      expect(f.engine.audioCount, 1);
      expect(f.platform.shareCount, 0);
    } finally {
      controller.dispose();
    }
  });
}
