import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/completed_result_metadata_reader.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/file_types.dart';
import 'package:video_converter/queue/queue_record.dart';

import 'support/session_fixture.dart';

// Hooks surround the actual receipt parser/hash boundary; production verification
// still runs. Any accidental recovery/save is a test failure, not a mock success.
class _ReadOnlyStore extends JobStore {
  _ReadOnlyStore(super.root);
  Future<void> Function(File)? beforeHash;
  Future<void> Function()? afterArtifact;
  int saves = 0, recoveries = 0, loads = 0;

  @override
  Future<void> save(JobRecord record) async {
    saves++;
    throw StateError('Metadata reads must not save');
  }

  @override
  Future<JobRecord> recoverRecord(JobRecord record) async {
    recoveries++;
    throw StateError('Metadata reads must not recover');
  }

  @override
  Future<JobRecord> load(String id) {
    loads++;
    return super.load(id);
  }

  @override
  Future<ResultArtifact?> artifact(
    JobRecord record, {
    Future<String> Function(File)? hashFile,
    void Function()? check,
  }) async {
    final artifact = await super.artifact(
      record,
      hashFile: (file) async {
        await beforeHash?.call(file);
        return hashFile!(file);
      },
      check: check,
    );
    await afterArtifact?.call();
    return artifact;
  }
}

Future<Map<String, String>> _bytes(Directory root) async {
  final result = <String, String>{};
  await for (final entry in root.list(recursive: true, followLinks: false)) {
    if (entry is File) result[entry.path] = await fileSha256(entry);
  }
  return result;
}

Matcher _failure(FileActionError code) =>
    isA<FileActionFailure>().having((failure) => failure.code, 'code', code);

Future<(SessionFixture, JobRecord, ConversionPlan)> _completed() async {
  final f = await SessionFixture.create(
    features: const FeaturePolicy(internalProEnabled: true),
    availableBytes: () async => 1 << 40,
  );
  await f.session.acquire(InputKind.files);
  final plan = ConversionPlan.mp4(
    source: f.session.source!,
    capabilities: await f.engine.initialize(),
    encoder: VideoEncoder.mediaCodec,
  );
  await f.session.convertVideo(plan);
  return (f, f.session.currentJob!, plan);
}

void main() {
  test(
    'valid normalized receipt is read with no recovery or durable writes',
    () async {
      final (f, done, _) = await _completed();
      addTearDown(f.dispose);
      final store = _ReadOnlyStore(f.root);
      final before = await _bytes(f.root);
      final counts = (
        f.engine.probeCount,
        f.engine.videoCount,
        f.input.acquireCount,
      );
      final artifact = await CompletedResultMetadataReader(store)
          .read(done, current: () => true);
      expect(artifact.resultSha256, done.resultSha256);
      expect(
        artifact.result.media.toJson(),
        MediaInfo.fromProbe(done.actual!.toJson()).toJson(),
      );
      expect(await _bytes(f.root), before);
      expect((store.saves, store.recoveries), (0, 0));
      expect((
        f.engine.probeCount,
        f.engine.videoCount,
        f.input.acquireCount,
      ), counts);
      expect(
        (f.platform.openCount, f.platform.chooseCount, f.platform.shareCount),
        (0, 0, 0),
      );
    },
  );

  test('explicit hidden completed identity remains readable', () async {
    final (f, done, _) = await _completed();
    addTearDown(f.dispose);
    final hidden = done.update(historyRemoved: true);
    await f.session.jobs.store.save(hidden);
    final store = _ReadOnlyStore(f.root);
    final before = await _bytes(f.root);
    expect(
      (await CompletedResultMetadataReader(
        store,
      ).read(hidden, current: () => true)).resultSha256,
      hidden.resultSha256,
    );
    expect(await _bytes(f.root), before);
    expect((store.saves, store.recoveries), (0, 0));
  });

  final receiptMutations = <String, void Function(Map<String, dynamic>)>{
    'schema': (j) => j['schemaVersion'] = 2,
    'disposition': (j) => j['disposition'] = 'oversized',
    'file': (j) => j['file'] = 'result.m4a',
    'source bytes': (j) => j['sourceBytes'] = (j['sourceBytes'] as int) + 1,
    'source hash': (j) => j['sourceSha256'] = '0' * 64,
    'request': (j) => j['request'] = <String, dynamic>{'operation': 'audio'},
    'actual': (j) {
      final actual = j['actual'] as Map<String, dynamic>;
      (actual['format'] as Map<String, dynamic>)['duration'] = '999';
    },
  };
  for (final mutation in receiptMutations.entries) {
    test(
      'replacement after initial parse rejects changed ${mutation.key}',
      () async {
        final (f, done, _) = await _completed();
        addTearDown(f.dispose);
        final store = _ReadOnlyStore(f.root);
        Map<String, String>? injected;
        store.beforeHash = (file) async {
          final receipt = File('${file.parent.path}/artifact.json');
          final json =
              jsonDecode(await receipt.readAsString()) as Map<String, dynamic>;
          mutation.value(json);
          await receipt.writeAsString(jsonEncode(json));
          injected = await _bytes(f.root);
        };
        await expectLater(
          CompletedResultMetadataReader(store).read(done, current: () => true),
          throwsA(_failure(FileActionError.invalidResult)),
        );
        expect(injected, isNotNull);
        expect(await _bytes(f.root), injected);
        expect((store.saves, store.recoveries), (0, 0));
      },
    );
  }

  for (final change in ['history', 'revision', 'output', 'receipt']) {
    test('final revalidation refuses changed $change without repair', () async {
      final (f, done, _) = await _completed();
      addTearDown(f.dispose);
      final store = _ReadOnlyStore(f.root);
      Map<String, String>? injected;
      store.afterArtifact = () async {
        final output = store.file(done.resultPath!);
        if (change == 'output') {
          await output.writeAsBytes([9, 9, 9, 9]);
        } else if (change == 'receipt') {
          final file = File('${output.parent.path}/artifact.json');
          await file.writeAsString('${await file.readAsString()} ');
        } else {
          final record = File('${store.recordsDirectory.path}/${done.id}.json');
          final json =
              jsonDecode(await record.readAsString()) as Map<String, dynamic>;
          if (change == 'history') {
            json['historyRemoved'] = true;
          } else {
            json['revision'] = (json['revision'] as int) + 1;
          }
          await record.writeAsString(jsonEncode(json));
        }
        injected = await _bytes(f.root);
      };
      await expectLater(
        CompletedResultMetadataReader(store).read(done, current: () => true),
        throwsA(_failure(FileActionError.invalidResult)),
      );
      expect(await _bytes(f.root), injected);
      expect((store.saves, store.recoveries), (0, 0));
    });
  }

  test('changed output before read is refused without recovery', () async {
    final (f, done, _) = await _completed();
    addTearDown(f.dispose);
    final store = _ReadOnlyStore(f.root);
    await store.file(done.resultPath!).writeAsBytes([8, 8, 8, 8]);
    final before = await _bytes(f.root);
    await expectLater(
      CompletedResultMetadataReader(store).read(done, current: () => true),
      throwsA(_failure(FileActionError.invalidResult)),
    );
    expect(await _bytes(f.root), before);
    expect((store.saves, store.recoveries), (0, 0));
  });

  test(
    'full hash checks bytes beyond the first 64 KiB without caching',
    () async {
      final (f, done, _) = await _completed();
      addTearDown(f.dispose);
      final store = _ReadOnlyStore(f.root);
      final output = store.file(done.resultPath!);
      final bytes = List<int>.filled(128 * 1024 + 7, 3);
      await output.writeAsBytes(bytes);
      final hash = await fileSha256(output);
      final receipt = File('${output.parent.path}/artifact.json');
      final json =
          jsonDecode(await receipt.readAsString()) as Map<String, dynamic>;
      json['bytes'] = bytes.length;
      json['sha256'] = hash;
      await receipt.writeAsString(jsonEncode(json));
      final reviewed = done.update(
        resultBytes: bytes.length,
        resultSha256: hash,
      );
      await f.session.jobs.store.save(reviewed);
      final reader = CompletedResultMetadataReader(store);
      expect(
        (await reader.read(reviewed, current: () => true)).result.bytes,
        bytes.length,
      );
      bytes[bytes.length - 1] = 4;
      await output.writeAsBytes(bytes);
      final before = await _bytes(f.root);
      await expectLater(
        reader.read(reviewed, current: () => true),
        throwsA(_failure(FileActionError.invalidResult)),
      );
      expect(await _bytes(f.root), before);
      expect((store.saves, store.recoveries), (0, 0));
    },
  );

  test(
    'ambiguous second owned result cannot be hidden by verification catch',
    () async {
      final (f, done, _) = await _completed();
      addTearDown(f.dispose);
      final store = _ReadOnlyStore(f.root);
      final original = store.file(done.resultPath!).parent;
      final duplicate = await Directory(
        '${original.parent.path}/result-duplicate',
      ).create();
      for (final name in ['artifact.json', 'result.mp4']) {
        await File('${original.path}/$name').copy('${duplicate.path}/$name');
      }
      final before = await _bytes(f.root);
      await expectLater(
        CompletedResultMetadataReader(store).read(done, current: () => true),
        throwsA(_failure(FileActionError.invalidResult)),
      );
      expect(await _bytes(f.root), before);
      expect((store.saves, store.recoveries), (0, 0));
    },
  );

  for (final state in ['pending deletion', 'deleted']) {
    test('initial $state result is refused without repair', () async {
      final (f, done, _) = await _completed();
      addTearDown(f.dispose);
      final unavailable = state == 'deleted'
          ? done.update(state: JobState.deleted)
          : done.update(resultDeletionPending: true);
      await f.session.jobs.store.save(unavailable);
      final store = _ReadOnlyStore(f.root);
      final before = await _bytes(f.root);
      await expectLater(
        CompletedResultMetadataReader(store)
            .read(unavailable, current: () => true),
        throwsA(_failure(FileActionError.invalidResult)),
      );
      expect(await _bytes(f.root), before);
      expect((store.saves, store.recoveries), (0, 0));
      expect(store.loads, 0);
    });
  }

  for (final timing in ['initial', 'after artifact']) {
    test(
      '$timing durable deletion authorization refuses the read without draining',
      () async {
        final (f, done, _) = await _completed();
        addTearDown(f.dispose);
        final original = f.session.jobs.store;
        final reviewed = await original.load(done.id);
        final authorization = await original.deletions.review(reviewed);
        final store = _ReadOnlyStore(f.root);
        Map<String, String>? authorized;
        Future<void> commit() async {
          await original.deletions.commit(authorization);
          authorized = await _bytes(f.root);
        }

        if (timing == 'initial') {
          await commit();
        } else {
          store.afterArtifact = commit;
        }
        await expectLater(
          CompletedResultMetadataReader(store).read(done, current: () => true),
          throwsA(_failure(FileActionError.invalidResult)),
        );
        expect(authorized, isNotNull);
        expect(await _bytes(f.root), authorized);
        expect(await original.file(done.resultPath!).exists(), isTrue);
        expect(await original.deletions.read(done.id), isNotNull);
        expect((store.saves, store.recoveries), (0, 0));
      },
    );
  }

  test(
    'zero read deadline refuses before disk reads and leaves bytes intact',
    () async {
      final (f, done, _) = await _completed();
      addTearDown(f.dispose);
      final store = _ReadOnlyStore(f.root);
      final before = await _bytes(f.root);
      await expectLater(
        CompletedResultMetadataReader(
          store,
          deadline: Duration.zero,
        ).read(done, current: () => true),
        throwsA(_failure(FileActionError.invalidResult)),
      );
      expect(store.loads, 0);
      expect(await _bytes(f.root), before);
      expect((store.saves, store.recoveries), (0, 0));
    },
  );

  test('another queued job may advance while selected completed identity stays exact', () async {
    final (f, done, _) = await _completed();
    addTearDown(f.dispose);
    final original = f.session.jobs.store;
    final other = await original.create(
      f.session.source!.input.file,
      const JobRequest.video(VideoSettings(encoder: VideoEncoder.mediaCodec)),
    );
    final store = _ReadOnlyStore(f.root);
    Map<String, String>? advanced;
    store.afterArtifact = () async {
      await original.save(
        other.update(state: JobState.processing, runCount: 1),
      );
      advanced = await _bytes(f.root);
    };
    final artifact = await CompletedResultMetadataReader(store)
        .read(done, current: () => true);
    expect(artifact.resultSha256, done.resultSha256);
    expect((await original.load(other.id)).state, JobState.processing);
    expect(await _bytes(f.root), advanced);
    expect((store.saves, store.recoveries), (0, 0));
  });

  test(
    'caller invalidation is sticky at entry and after artifact verification',
    () async {
      final (f, done, _) = await _completed();
      addTearDown(f.dispose);
      final store = _ReadOnlyStore(f.root);
      final reader = CompletedResultMetadataReader(store);
      await expectLater(
        reader.read(done, current: () => false),
        throwsA(_failure(FileActionError.busy)),
      );
      expect(store.loads, 0);
      var current = true;
      store.afterArtifact = () async {
        current = false;
      };
      final before = await _bytes(f.root);
      await expectLater(
        reader.read(done, current: () => current),
        throwsA(_failure(FileActionError.busy)),
      );
      expect(await _bytes(f.root), before);
      expect((store.saves, store.recoveries), (0, 0));
    },
  );

  for (final invalid in ['oversized', 'invalid UTF8']) {
    test(
      'shared receipt parser rejects $invalid before hash callback',
      () async {
        final (f, done, _) = await _completed();
        addTearDown(f.dispose);
        final directory = f.session.jobs.store.file(done.resultPath!).parent;
        final receipt = File('${directory.path}/artifact.json');
        await receipt.writeAsBytes(
          invalid == 'oversized' ? List.filled(65537, 32) : [0xff],
        );
        var hashes = 0;
        await expectLater(
          ResultArtifact.read(
            directory,
            hashFile: (file) async {
              hashes++;
              return fileSha256(file);
            },
          ),
          throwsFormatException,
        );
        expect(hashes, 0);
      },
    );
  }

  test('own active Queue can read another completed result without ownership changes', () async {
    final (f, done, _) = await _completed();
    addTearDown(f.dispose);
    final waiting = await f.session.jobs.store.create(
      f.session.source!.input.file,
      const JobRequest.video(VideoSettings(encoder: VideoEncoder.mediaCodec)),
    );
    await f.session.jobs.initialize();
    await f.session.queue.store.save(
      QueueRecord(
        id: 'metadata-read',
        members: [
          QueueMember(jobId: done.id, state: QueueMemberState.completed),
          QueueMember(jobId: waiting.id),
        ],
      ),
      expectedRevision: null,
    );
    await f.session.queue.initialize();
    final entered = Completer<void>(), release = Completer<void>();
    f.engine.onVideo = (input, directory, settings) async {
      entered.complete();
      await release.future;
      return f.engine.publishVideo(input, directory, settings);
    };
    final running = f.session.startQueue();
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      // onStage replaces the in-memory record before its serialized save drains.
      // Hold the engine and observe that exact processing revision on disk before
      // attributing any subsequent whole-workspace byte change to the reader.
      final processing = f.session.jobs.retainedRecords.singleWhere(
        (job) => job.id == waiting.id,
      );
      expect(processing.state, JobState.processing);
      final activeFile = File(
        '${f.session.jobs.store.recordsDirectory.path}/${waiting.id}.json',
      );
      final processingJSON = jsonEncode(processing.toJson());
      final writeDeadline = Stopwatch()..start();
      while (await activeFile.readAsString() != processingJSON) {
        if (writeDeadline.elapsed >= const Duration(seconds: 5)) {
          fail('The exact active processing revision did not commit');
        }
      }
      expect(await activeFile.readAsString(), processingJSON);
      expect(f.session.canReadCompletedResultMetadata, isTrue);
      final before = await _bytes(f.root);
      final counts = (
        f.engine.videoCount,
        f.engine.probeCount,
        f.engine.cancelCount,
      );
      var notifications = 0;
      void changed() {
        notifications++;
      }

      f.session.jobs.addListener(changed);
      try {
        final result = await f.session.readCompletedResultMetadata(
          done.id,
          current: () => true,
        );
        expect(result.resultSha256, done.resultSha256);
        await expectLater(
          f.session.readCompletedResultMetadata(
            waiting.id,
            current: () => true,
          ),
          throwsA(_failure(FileActionError.invalidResult)),
        );
        expect(notifications, 0);
        expect(await _bytes(f.root), before);
        expect((
          f.engine.videoCount,
          f.engine.probeCount,
          f.engine.cancelCount,
        ), counts);
        expect(f.session.queue.isRunning, isTrue);
      } finally {
        f.session.jobs.removeListener(changed);
      }
    } finally {
      release.complete();
      await running;
    }
  });

  test('foreign tools owner refuses completed metadata read', () async {
    final (f, done, _) = await _completed();
    addTearDown(f.dispose);
    final release = Completer<void>();
    final tools = f.session.withAppTools(() => release.future);
    try {
      expect(f.session.canReadCompletedResultMetadata, isFalse);
      await expectLater(
        f.session.readCompletedResultMetadata(done.id, current: () => true),
        throwsA(_failure(FileActionError.busy)),
      );
    } finally {
      release.complete();
      await tools;
    }
  });

  test('standalone conversion owner refuses completed metadata read', () async {
    final (f, done, plan) = await _completed();
    addTearDown(f.dispose);
    final entered = Completer<void>(), release = Completer<void>();
    f.engine.onVideo = (input, directory, settings) async {
      entered.complete();
      await release.future;
      return f.engine.publishVideo(input, directory, settings);
    };
    final conversion = f.session.convertVideo(plan);
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      expect(f.session.canReadCompletedResultMetadata, isFalse);
      await expectLater(
        f.session.readCompletedResultMetadata(done.id, current: () => true),
        throwsA(_failure(FileActionError.busy)),
      );
    } finally {
      release.complete();
      await conversion;
    }
  });
}
