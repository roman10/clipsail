import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/platform/file_types.dart';

import 'video_plan_test.dart' show FakeRuntime;
import 'result_export_test.dart' show FakeResultPlatform;

void main() {
  late Directory root;
  late JobStore store;
  late File input;
  const request = JobRequest.video(VideoSettings());
  setUp(() async {
    final parent = await Directory('.build/job-recovery-tests')
        .create(recursive: true);
    root = (await parent.createTemp('case-')).absolute;
    store = JobStore(root);
    input = await File(p.join(root.path, 'inputs', 'source.mp4'))
        .create(recursive: true);
    await input.writeAsBytes([1, 2, 3, 4]);
  });
  tearDown(() => root.delete(recursive: true));

  Future<ResultArtifact> commit(JobRecord record) async {
    final engine = FfmpegMediaEngine(runtime: FakeRuntime([200000]));
    final result = await engine.convertVideo(
      input: input,
      outputDirectory: store.outputDirectory(record.id),
    );
    return ResultArtifact.read(result.file.parent);
  }

  test(
    'active work becomes interrupted; only owned partial output is removed',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.processing, runCount: 1);
      await store.save(job);
      final partial = await Directory(
        p.join(store.outputDirectory(job.id).path, 'pending-test'),
      ).create(recursive: true);
      await File(p.join(partial.path, 'result.partial.mp4')).writeAsBytes([9]);
      final recovered = (await store.recover()).single;
      expect(recovered.state, JobState.interrupted);
      expect(recovered.runCount, 1);
      expect(recovered.request.toJson(), request.toJson());
      expect(await partial.exists(), isFalse);
      expect(await input.readAsBytes(), [1, 2, 3, 4]);
      expect((await store.recover()).single.revision, recovered.revision);
    },
  );

  test(
    'committed receipt closes crash window before completed job write',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.validating, runCount: 1);
      await store.save(job);
      final artifact = await commit(job);
      final recovered = (await store.recover()).single;
      expect(recovered.state, JobState.completed);
      expect(recovered.actual!.video!.codec, 'h264');
      expect(recovered.encodeAttempts, 1);
      expect(recovered.resultSha256, artifact.resultSha256);
      expect(recovered.resultBytes, 200000);
      expect(await store.file(recovered.resultPath!).exists(), isTrue);
      expect((await store.recover()).single.revision, recovered.revision);
    },
  );

  test(
    'recovery reclaims unfinished output before allocating metadata',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.processing, runCount: 1);
      await store.save(job);
      final partial = await Directory(
        p.join(store.outputDirectory(job.id).path, 'pending-storage-full'),
      ).create(recursive: true);
      await File(p.join(partial.path, 'output.mp4')).writeAsBytes([9, 8, 7]);
      final recovering = RecoveryWriteFaultStore(root)
        ..blockedByPartial = partial;
      final recovered = (await recovering.recover()).single;
      expect(recovered.state, JobState.interrupted);
      expect(recovered.runCount, 1);
      expect(await partial.exists(), isFalse);
      expect((await store.load(job.id)).state, JobState.interrupted);
      expect(await input.readAsBytes(), [1, 2, 3, 4]);
    },
  );

  test(
    'a full metadata volume cannot hide a verified committed result',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.validating, runCount: 1);
      await store.save(job);
      final artifact = await commit(job);
      final recordFile = File(p.join(root.path, 'jobs', '${job.id}.json'));
      final before = await recordFile.readAsBytes();
      final recovering = RecoveryWriteFaultStore(root)..blockWrites = true;
      final runtime = FakeRuntime([200000]);
      final controller = JobController(
        recovering,
        FfmpegMediaEngine(runtime: runtime),
      );
      await controller.initialize();
      final recovered = controller.records.single;
      expect(recovered.state, JobState.completed);
      expect(recovered.revision, job.revision);
      expect(recovered.resultSha256, artifact.resultSha256);
      expect(await recovering.artifact(recovered), isNotNull);
      expect(await recordFile.readAsBytes(), before);
      expect(recovering.warnings, hasLength(1));
      expect(recovering.warnings.single, isNot(contains(root.path)));
      await expectLater(controller.run(job.id), throwsStateError);
      expect(runtime.encodeCount, 0);
      // A later explicit action must build on the durable revision, not a
      // revision that only existed in memory when its repair failed.
      recovering.blockWrites = false;
      await recovering.save(
        recovered.update(
          exportState: ExportState.choosing,
          exportKind: ExportKind.save,
          exportAttemptId: 'later-explicit-save',
        ),
      );
      final later = (await recovering.recover()).single;
      expect(later.state, JobState.completed);
      expect(later.exportState, ExportState.interrupted);
      expect(later.exportAttemptId, 'later-explicit-save');
      expect(recovering.warnings, isEmpty);
      expect(await input.readAsBytes(), [1, 2, 3, 4]);
      controller.dispose();
    },
  );

  test(
    'unwritable export recovery retains completion and uncertain attempt',
    () async {
      var job = await store.create(input, request);
      job = store.completed(job, await commit(job));
      await store.save(job);
      job = job.update(
        exportState: ExportState.writing,
        exportKind: ExportKind.save,
        exportAttemptId: 'interrupted-native-save',
        exportDestination: 'provider:synthetic',
      );
      await store.save(job);
      final recovering = RecoveryWriteFaultStore(root)..blockWrites = true;
      final recovered = (await recovering.recover()).single;
      expect(recovered.state, JobState.completed);
      expect(recovered.exportState, ExportState.interrupted);
      expect(recovered.exportVerified, isFalse);
      expect(recovered.exportAttemptId, job.exportAttemptId);
      expect(recovered.exportDestination, job.exportDestination);
      expect(recovered.revision, job.revision);
      expect((await store.load(job.id)).exportState, ExportState.writing);
      expect(recovering.warnings, hasLength(1));
      recovering.blockWrites = false;
      expect(
        (await recovering.recover()).single.exportState,
        ExportState.interrupted,
      );
      expect(recovering.warnings, isEmpty);
    },
  );

  test(
    'recovery accepts a revision proven committed after a write error',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.validating, runCount: 1);
      await store.save(job);
      await commit(job);
      final recovering = RecoveryWriteFaultStore(root)..writeThenFail = true;
      final recovered = (await recovering.recover()).single;
      expect(recovered.state, JobState.completed);
      expect(recovered.revision, job.revision + 1);
      expect((await store.load(job.id)).toJson(), recovered.toJson());
      expect(recovering.warnings, isEmpty);
    },
  );

  test(
    'failed recovery cannot rebase over a different durable revision',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.validating, runCount: 1);
      await store.save(job);
      final artifact = await commit(job);
      final recovering = RecoveryWriteFaultStore(root)
        ..writeThenFail = true
        ..differentCommit = true;
      expect(await recovering.recover(), isEmpty);
      expect(recovering.warnings, hasLength(1));
      final durable = await store.load(job.id);
      expect(durable.revision, job.revision + 1);
      expect(durable.runCount, 2);
      expect(durable.state, JobState.completed);
      expect(durable.resultSha256, artifact.resultSha256);
      expect(await artifact.result.file.exists(), isTrue);
    },
  );

  for (final checking in [false, true]) {
    test(
      'failed ${checking ? 'check' : 'save'} keeps receipt-backed completion when repair was deferred',
      () async {
        var job = await store.create(input, request);
        job = job.update(
          state: JobState.validating,
          runCount: 1,
          exportKind: checking ? ExportKind.save : null,
          exportState: checking ? ExportState.writing : ExportState.none,
          exportAttemptId: checking ? 'earlier-uncertain-attempt' : null,
        );
        await store.save(job);
        final artifact = await commit(job);
        final recovering = RecoveryWriteFaultStore(root)..blockWrites = true;
        final platform = FakeResultPlatform();
        final runtime = FakeRuntime([200000]);
        final controller = JobController(
          recovering,
          FfmpegMediaEngine(runtime: runtime),
          platform: platform,
        );
        await controller.initialize();
        expect(controller.records.single.state, JobState.completed);
        if (checking) {
          platform.onCheck = () async {
            recovering.blockWrites = false;
          };
          platform.checkError = FileActionError.permissionDenied;
          await expectLater(
            controller.checkSavedCopy(job.id),
            throwsA(isA<FileActionFailure>()),
          );
          expect(platform.checkCalls, 1);
        } else {
          recovering.onRejectedWrite = () {
            recovering.blockWrites = false;
          };
          await expectLater(
            controller.saveResult(job.id),
            throwsA(isA<FileActionFailure>()),
          );
          expect(platform.chooseCalls, 0);
        }
        expect(controller.records.single.state, JobState.completed);
        expect((await store.load(job.id)).state, JobState.completed);
        expect(controller.records.single.exportState, ExportState.interrupted);
        expect(controller.records.single.exportVerified, isFalse);
        expect(await fileSha256(artifact.result.file), artifact.resultSha256);
        expect(runtime.encodeCount, 0);
        expect(platform.writeCalls, 0);
        controller.dispose();
      },
    );
  }

  test('unpublished receipt does not invent completion', () async {
    var job = await store.create(input, request);
    job = job.update(state: JobState.processing);
    await store.save(job);
    final artifact = await commit(job);
    final directory = artifact.result.file.parent;
    final pending = await directory.rename(
      p.join(directory.parent.path, 'pending-uncommitted'),
    );
    expect((await store.recover()).single.state, JobState.interrupted);
    expect(await pending.exists(), isFalse);
  });

  test(
    'tampered committed output is retained but never reported completed',
    () async {
      var job = await store.create(input, request);
      final artifact = await commit(job);
      job = store.completed(job, artifact);
      await store.save(job);
      await artifact.result.file.writeAsBytes([0]);
      final recovered = (await store.recover()).single;
      expect(recovered.state, JobState.failed);
      expect(recovered.error, MediaError.validationFailed);
      expect(await artifact.result.file.exists(), isTrue);
    },
  );

  test(
    'export interruption preserves attempt; recovery never retries export',
    () async {
      var job = await store.create(input, request);
      job = store.completed(job, await commit(job));
      await store.save(job);
      job = job.update(
        exportState: ExportState.writing,
        exportAttemptId: 'attempt-synthetic-1',
        exportDestination: 'provider:synthetic',
      );
      await store.save(job);
      final recovered = (await store.recover()).single;
      expect(recovered.state, JobState.completed);
      expect(recovered.exportState, ExportState.interrupted);
      expect(recovered.exportAttemptId, 'attempt-synthetic-1');
      expect(recovered.exportDestination, 'provider:synthetic');
      expect((await store.recover()).single.revision, recovered.revision);
    },
  );

  test(
    'stale updates, changed requests and traversing references are rejected',
    () async {
      final job = await store.create(input, request);
      await store.save(job.update(state: JobState.processing));
      await expectLater(
        store.save(job.update(state: JobState.failed)),
        throwsStateError,
      );
      final changed = (await store.load(job.id)).toJson()
        ..['request'] = const JobRequest.audio(AudioTarget.mp3).toJson();
      changed['revision'] = (changed['revision'] as int) + 1;
      await expectLater(
        store.save(JobRecord.fromJson(changed)),
        throwsStateError,
      );
      expect(() => store.file('../outside.mp4'), throwsFormatException);
      expect(() => store.file('/outside.mp4'), throwsFormatException);
    },
  );

  test(
    'linked result directories never cause cleanup outside the workspace',
    () async {
      final parent = await Directory('.build/job-recovery-tests')
          .create(recursive: true);
      final outside = (await parent.createTemp('external-artifact-')).absolute;
      addTearDown(() => outside.delete(recursive: true));
      final protected = await Directory(p.join(outside.path, 'pending-keep'))
          .create();
      final job = await store.create(input, request);
      await Directory(p.join(root.path, 'results')).create();
      await Link(store.outputDirectory(job.id).path).create(outside.path);
      expect(await store.recover(), isEmpty);
      expect(store.warnings, isNotEmpty);
      expect(await protected.exists(), isTrue);
    },
  );

  test('unreadable job JSON is preserved with a safe warning', () async {
    await store.initialize();
    final damaged = File(
      p.join(store.recordsDirectory.path, 'damaged-job.json'),
    );
    await damaged.writeAsString('{');
    expect(await store.recover(), isEmpty);
    expect(await damaged.readAsString(), '{');
    expect(store.warnings.single, isNot(contains(root.path)));
  });

  test('controller persists a native contract result and reloads without rerunning', () async {
    final runtime = FakeRuntime([200000]);
    final controller = JobController(
      store,
      FfmpegMediaEngine(runtime: runtime),
    );
    await controller.initialize();
    await controller.createAndRun(input, request);
    final saved = (await store.recover()).single;
    expect(saved.state, JobState.completed);
    expect(saved.runCount, 1);
    expect(saved.request.toJson(), request.toJson());
    final reloaded = JobController(store, FfmpegMediaEngine(runtime: runtime));
    await reloaded.initialize();
    expect(reloaded.records.single.state, JobState.completed);
    expect(runtime.encodeCount, 1);
    await expectLater(reloaded.run(saved.id), throwsStateError);
    controller.dispose();
    reloaded.dispose();
  });

  test('product admission blocks a persisted restart before encode and preserves input', () async {
    var job = await store.create(input, request);
    await store.save(job.update(state: JobState.interrupted));
    final original = await input.readAsBytes();
    final runtime = FakeRuntime([200000]);
    var admissions = 0;
    final controller = JobController(
      store,
      FfmpegMediaEngine(runtime: runtime),
      admitSource: (media, bytes, request) {
        admissions++;
        expect(bytes, original.length);
        expect(media.video, isNotNull);
        throw const MediaFailure(MediaError.unsupportedProfile);
      },
    );
    await controller.initialize();
    await expectLater(controller.run(job.id), throwsA(isA<MediaFailure>()));
    expect(admissions, 1);
    expect(runtime.encodeCount, 0);
    expect(controller.records.single.error, MediaError.unsupportedProfile);
    expect(await input.readAsBytes(), original);
    controller.dispose();
  });

  test(
    'changed input cannot restart an interrupted immutable request',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.interrupted);
      await store.save(job);
      await input.writeAsBytes([8, 8, 8, 8]);
      final runtime = FakeRuntime([200000]);
      final controller = JobController(
        store,
        FfmpegMediaEngine(runtime: runtime),
      );
      await controller.initialize();
      await expectLater(controller.run(job.id), throwsA(isA<MediaFailure>()));
      expect(controller.records.single.error, MediaError.inputUnavailable);
      expect(runtime.encodeCount, 0);
      controller.dispose();
    },
  );

  test(
    'mismatched request receipt is not adopted as this job result',
    () async {
      var job = await store.create(input, request);
      job = job.update(state: JobState.processing);
      await store.save(job);
      final artifact = await commit(job);
      final receiptFile = File(
        p.join(artifact.result.file.parent.path, ResultArtifact.receiptName),
      );
      final receipt =
          jsonDecode(await receiptFile.readAsString()) as Map<String, dynamic>;
      receipt['request'] = const JobRequest.video(
        VideoSettings(targetBytes: 300000),
      ).toJson();
      await receiptFile.writeAsString(jsonEncode(receipt));
      expect((await store.recover()).single.state, JobState.interrupted);
      expect(await artifact.result.file.exists(), isTrue);
    },
  );

  test(
    'cancel during input verification never starts the native operation',
    () async {
      final runtime = FakeRuntime([200000]);
      final controller = JobController(
        store,
        FfmpegMediaEngine(runtime: runtime),
      );
      await controller.initialize();
      controller.addListener(() {
        if (controller.isRunning) controller.cancel();
      });
      await expectLater(
        controller.createAndRun(input, request),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.canceled,
          ),
        ),
      );
      expect(controller.records.single.state, JobState.canceled);
      expect(runtime.encodeCount, 0);
      controller.dispose();
    },
  );
  test(
    'late cancellation cannot delete an atomically published result',
    () async {
      final engine = FfmpegMediaEngine(runtime: FakeRuntime([200000]));
      final result = await engine.convertVideo(
        input: input,
        outputDirectory: Directory(p.join(root.path, 'results')),
        onProgress: (value) {
          if (value == 1) engine.cancel();
        },
      );
      expect(await result.file.exists(), isTrue);
      expect(
        (await ResultArtifact.read(result.file.parent)).result.bytes,
        200000,
      );
    },
  );
  test(
    'cancel while recording the input is retained before native startup',
    () async {
      final gated = GatedJobStore(root);
      final runtime = FakeRuntime([200000]);
      final controller = JobController(
        gated,
        FfmpegMediaEngine(runtime: runtime),
      );
      await controller.initialize();
      final future = controller.createAndRun(input, request);
      final assertion = expectLater(
        future,
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.canceled,
          ),
        ),
      );
      await controller.cancel();
      gated.gate.complete();
      await assertion;
      expect(controller.records.single.state, JobState.canceled);
      expect(runtime.encodeCount, 0);
      controller.dispose();
    },
  );
}

class GatedJobStore extends JobStore {
  GatedJobStore(super.root);
  final gate = Completer<void>();
  @override
  Future<JobRecord> create(
    File input,
    JobRequest request, {
    CompressionPreset? compressionPreset,
    JobSnapshots? snapshots,
  }) async {
    await gate.future;
    return super.create(
      input,
      request,
      compressionPreset: compressionPreset,
      snapshots: snapshots,
    );
  }
}

/// Deterministic persistence failures; real native ENOSPC is qualified by the
/// bounded-volume runner, not this unit test.
class RecoveryWriteFaultStore extends JobStore {
  RecoveryWriteFaultStore(super.root);
  bool blockWrites = false;
  bool writeThenFail = false, differentCommit = false;
  void Function()? onRejectedWrite;
  Directory? blockedByPartial;
  @override
  Future<void> save(JobRecord record) async {
    if (blockWrites ||
        (blockedByPartial != null && await blockedByPartial!.exists())) {
      onRejectedWrite?.call();
      throw const FileSystemException(
        'Synthetic metadata allocation failure',
        '',
        OSError('', 28),
      );
    }
    if (writeThenFail) {
      final value = differentCommit
          ? JobRecord.fromJson(record.toJson()..['runCount'] = 2)
          : record;
      await super.save(value);
      throw const FileSystemException('Synthetic post-write error');
    }
    await super.save(record);
  }
}
