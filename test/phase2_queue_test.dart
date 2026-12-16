import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/ffmpeg_media_engine.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_controller.dart';
import 'package:video_converter/queue/queue_record.dart';
import 'package:video_converter/queue/queue_store.dart';
import 'package:video_converter/storage/application_support_root.dart';

import 'video_plan_test.dart' show FakeRuntime;

void main() {
  late Directory root;
  late JobStore jobStore;
  late FakeJobs jobs;
  late QueueStore queueStore;
  late QueueController queue;
  setUp(() async {
    root = (await Directory('.build/queue-tests').create(recursive: true))
        .absolute;
    root = await root.createTemp('case-');
    jobStore = JobStore(root);
    final input = await File('${root.path}/inputs/source.mp4')
        .create(recursive: true);
    await input.writeAsBytes([1, 2, 3]);
    for (var i = 0; i < 3; i++) {
      await jobStore.create(input, const JobRequest.video(VideoSettings()));
    }
    jobs = FakeJobs(jobStore);
    await jobs.initialize();
    queueStore = QueueStore(Directory('${root.path}/queue'));
    queue = QueueController(
      store: queueStore,
      jobs: jobs,
      features: const FeaturePolicy(internalProEnabled: true),
      canContinue: () => true,
    );
    await queue.initialize();
  });
  tearDown(() => root.delete(recursive: true));
  List<String> ids() => jobs.retainedRecords.map((j) => j.id).toList();
  test(
    'an error after atomic commit accepts only the exact durable revision',
    () async {
      final store = PostCommitQueueStore(Directory('${root.path}/post-commit'));
      queue = QueueController(
        store: store,
        jobs: jobs,
        features: const FeaturePolicy(internalProEnabled: true),
        canContinue: () => true,
      );
      await queue.initialize();
      await queue.create('batch-post-commit', ids());
      await queue.start();
      expect(jobs.order, ids());
      expect(queue.record!.count(QueueMemberState.completed), 3);
      expect((await store.load())!.toJson(), queue.record!.toJson());
    },
  );
  test('repair failure still exposes completed receipts and resumes without replay', () async {
    final runtime = FakeRuntime([10000, 10000, 10000]);
    final real = JobController(jobStore, FfmpegMediaEngine(runtime: runtime));
    await real.initialize();
    final store = OneFailureQueueStore(Directory('${root.path}/repair'));
    queue = QueueController(
      store: store,
      jobs: real,
      features: const FeaturePolicy(internalProEnabled: true),
      canContinue: () => true,
    );
    await queue.initialize();
    final members = real.records.map((j) => j.id).toList();
    await queue.create('batch-repair', members);
    final old = queue.record!;
    final running = old.update(
      members: [
        old.members.first.withState(QueueMemberState.running),
        ...old.members.skip(1),
      ],
    );
    await store.save(running, expectedRevision: old.revision);
    await real.run(members.first);
    store.failNext = true;
    await expectLater(queue.initialize(), throwsA(isA<FileSystemException>()));
    expect(queue.record!.members.first.state, QueueMemberState.completed);
    expect(queue.record!.revision, running.revision);
    expect(queue.record!.stopAfterCurrent, isTrue);
    await queue.start();
    expect(runtime.encodeCount, 3);
    expect(queue.record!.count(QueueMemberState.completed), 3);
    real.dispose();
  });
  test('canonical trusted support alias works while linked queue descendants fail closed', () async {
    final support = await Directory('${root.path}/trusted-support').create();
    final alias = await Link('${root.path}/platform-alias')
        .create(support.path);
    final canonical = (await canonicalApplicationSupportRoot(
      Directory(alias.path),
    )).path;
    final safe = QueueStore(Directory('$canonical/evidence/queue'));
    expect(await safe.load(), isNull);
    await Link('$canonical/linked-child').create('${root.path}/queue');
    final unsafe = QueueStore(Directory('$canonical/linked-child/queue'));
    await expectLater(unsafe.load(), throwsFormatException);
    expect(await Directory('${root.path}/queue/queue').exists(), isFalse);
  });
  test('a failed cancel-all journal still stops native work and never admits another job', () async {
    final flaky = OneFailureQueueStore(Directory('${root.path}/queue-failure'));
    queue = QueueController(
      store: flaky,
      jobs: jobs,
      features: const FeaturePolicy(internalProEnabled: true),
      canContinue: () => true,
    );
    await queue.initialize();
    await queue.create('batch-cancel-failure', ids());
    jobs.gate = Completer<void>();
    final running = queue.start();
    await jobs.started.future;
    flaky.failNext = true;
    await expectLater(queue.cancelAll(), throwsA(isA<FileSystemException>()));
    if (!jobs.gate!.isCompleted) jobs.gate!.complete();
    await running;
    expect(jobs.order.length, 1);
    expect(queue.record!.count(QueueMemberState.waiting), 2);
  });
  test(
    'foreground and stop intents are rechecked after the durable claim',
    () async {
      var allowed = true;
      queue = QueueController(
        store: queueStore,
        jobs: jobs,
        features: const FeaturePolicy(internalProEnabled: true),
        canContinue: () => allowed,
      );
      await queue.initialize();
      await queue.create('batch-claim-guard', ids());
      queue.addListener(() {
        if (queue.record?.count(QueueMemberState.running) == 1) allowed = false;
      });
      await queue.start();
      expect(jobs.order, isEmpty);
      expect(queue.record!.count(QueueMemberState.waiting), 3);
      expect(queue.record!.count(QueueMemberState.running), 0);
    },
  );
  test(
    'real JobController commits every result through sequential engine calls',
    () async {
      final runtime = FakeRuntime([10000, 10000, 10000]);
      final realJobs = JobController(
        jobStore,
        FfmpegMediaEngine(runtime: runtime),
      );
      await realJobs.initialize();
      queue = QueueController(
        store: queueStore,
        jobs: realJobs,
        features: const FeaturePolicy(internalProEnabled: true),
        canContinue: () => true,
      );
      await queue.initialize();
      await queue.create(
        'batch-real',
        realJobs.records.map((j) => j.id).toList(),
      );
      await queue.start();
      expect(runtime.encodeCount, 3);
      expect(
        realJobs.records.every((j) => j.state == JobState.completed),
        isTrue,
      );
      expect(queue.record!.count(QueueMemberState.completed), 3);
      final old = queue.record!;
      await queueStore.save(
        old.update(
          members: old.members
              .map((m) => m.withState(QueueMemberState.running))
              .take(1)
              .followedBy(old.members.skip(1)),
        ),
        expectedRevision: old.revision,
      );
      await queue.initialize();
      expect(queue.record!.count(QueueMemberState.completed), 3);
      expect(runtime.encodeCount, 3);
      realJobs.dispose();
    },
  );
  test(
    'cancel all records waiting cancellation without deleting source jobs',
    () async {
      await queue.create('batch-cancel', ids());
      await queue.cancelAll();
      expect(queue.record!.count(QueueMemberState.canceled), 3);
      expect((await queueStore.load())!.stopAfterCurrent, isTrue);
      await queue.start();
      expect(jobs.order, isEmpty);
      expect(jobs.records.length, 3);
      await queue.retry(ids().first);
      await queue.start();
      expect(jobs.order, [ids().first]);
    },
  );
  test('queue runs one job at a time and isolates a failed member', () async {
    jobs.failId = ids()[1];
    await queue.create('batch-one', ids());
    await queue.start();
    expect(jobs.order, ids());
    expect(jobs.maxActive, 1);
    expect(queue.record!.count(QueueMemberState.completed), 2);
    expect(queue.record!.count(QueueMemberState.failed), 1);
    expect((await queueStore.load())!.toJson(), queue.record!.toJson());
    expect(() => queue.record!.members.clear(), throwsUnsupportedError);
  });
  test(
    'stop after current persists and explicit continue resumes waiting jobs',
    () async {
      jobs.gate = Completer<void>();
      await queue.create('batch-two', ids());
      final running = queue.start();
      await jobs.started.future;
      await queue.setStopAfterCurrent(true);
      expect((await queueStore.load())!.stopAfterCurrent, isTrue);
      jobs.gate!.complete();
      await running;
      expect(jobs.order.length, 1);
      expect(queue.record!.count(QueueMemberState.waiting), 2);
      await queue.start();
      expect(jobs.order.length, 3);
    },
  );
  test(
    'cancel current isolates that member and continues the waiting jobs',
    () async {
      jobs.gate = Completer<void>();
      await queue.create('batch-cancel-one', ids());
      final running = queue.start();
      await jobs.started.future;
      await queue.cancelOne(ids().first);
      await running;
      expect(queue.record!.count(QueueMemberState.canceled), 1);
      expect(queue.record!.count(QueueMemberState.completed), 2);
      expect(jobs.maxActive, 1);
    },
  );
  test(
    'reorder and remove waiting members are durable without deleting jobs',
    () async {
      final original = ids();
      await queue.create('batch-three', original);
      await queue.reorderWaiting(original.reversed.toList());
      await queue.removeWaiting(original[1]);
      expect((await queueStore.load())!.members.first.jobId, original.last);
      await queue.start();
      expect(jobs.order, [original.last, original.first]);
      expect(jobs.retainedRecords.length, 3);
      expect(queue.record!.count(QueueMemberState.removed), 1);
    },
  );
  test(
    'restoreRemoved returns a removed member to its original place',
    () async {
      final original = ids();
      await queue.create('batch-undo', original);
      await queue.removeWaiting(original[1]);
      expect(queue.record!.count(QueueMemberState.removed), 1);
      await expectLater(
        queue.restoreRemoved(original[1], queueId: 'other-queue'),
        throwsStateError,
      );
      await queue.restoreRemoved(original[1], queueId: 'batch-undo');
      expect(queue.record!.members.map((m) => m.jobId), original);
      expect(queue.record!.count(QueueMemberState.waiting), 3);
      expect((await queueStore.load())!.toJson(), queue.record!.toJson());
      await expectLater(queue.restoreRemoved(original[1]), throwsStateError);
      await queue.start();
      expect(jobs.order, original);
    },
  );
  test('restoreRemoved refuses a completed or unknown job', () async {
    final original = ids();
    await queue.create('batch-undo-guard', original);
    await queue.start();
    await expectLater(queue.restoreRemoved(original.first), throwsStateError);
    await expectLater(queue.restoreRemoved('missing-job-id'), throwsStateError);
  });
  test(
    'clearFinished removes only the queue record and only when idle',
    () async {
      final original = ids();
      await queue.create('batch-clear', original);
      await expectLater(queue.clearFinished(), throwsStateError);
      expect(queue.record, isNotNull);
      await queue.start();
      var notified = 0;
      queue.addListener(() => notified++);
      await queue.clearFinished();
      expect(queue.record, isNull);
      expect(notified, 1);
      expect(await queueStore.load(), isNull);
      expect(jobs.retainedRecords.length, 3);
      await queue.initialize();
      expect(queue.record, isNull);
      // A new queue can be created afterwards.
      await queue.create('batch-after-clear', original);
      expect(queue.record!.revision, 0);
    },
  );
  test('restore does not restart a running member or replay any job', () async {
    await queue.create('batch-four', ids());
    final old = queue.record!;
    await queueStore.save(
      old.update(
        members: [
          old.members.first.withState(QueueMemberState.running),
          ...old.members.skip(1),
        ],
      ),
      expectedRevision: old.revision,
    );
    await queue.initialize();
    expect(jobs.order, isEmpty);
    expect(queue.record!.members.first.state, QueueMemberState.interrupted);
    expect(queue.record!.stopAfterCurrent, isTrue);
    await queue.retry(ids().first);
    await queue.start();
    expect(jobs.order.length, 3);
  });
  test('foreground admission prevents starting the next member', () async {
    var foreground = true;
    queue = QueueController(
      store: queueStore,
      jobs: jobs,
      features: const FeaturePolicy(internalProEnabled: true),
      canContinue: () => foreground,
    );
    await queue.initialize();
    await queue.create('batch-five', ids());
    jobs.afterRun = () => foreground = false;
    await queue.start();
    expect(jobs.order.length, 1);
    expect(queue.record!.count(QueueMemberState.waiting), 2);
  });
  test('stale queue writes and duplicate membership fail closed', () async {
    await queue.create('batch-six', ids());
    final before = queue.record!;
    await queue.setStopAfterCurrent(true);
    await expectLater(
      queueStore.save(before.update(), expectedRevision: before.revision),
      throwsStateError,
    );
    expect(
      () => QueueRecord.fromJson({
        ...before.toJson(),
        'members': [
          before.members.first.toJson(),
          before.members.first.toJson(),
        ],
      }),
      throwsFormatException,
    );
    expect(
      () => QueueRecord.fromJson({...before.toJson(), 'future': true}),
      throwsFormatException,
    );
  });
  test(
    'linked queue ancestry cannot allocate or read outside the workspace',
    () async {
      final outside = await Directory('${root.path}/outside').create();
      final link = await Link('${root.path}/linked').create(outside.path);
      final unsafe = QueueStore(Directory('${link.path}/nested'));
      await expectLater(unsafe.load(), throwsFormatException);
      expect(await Directory('${outside.path}/nested').exists(), isFalse);
      expect(await outside.list().toList(), isEmpty);
    },
  );
  test('Pro defaults closed and free utilities/results remain available', () {
    const policy = FeaturePolicy();
    for (final feature in FeaturePolicy.proFeatures) {
      expect(policy.allows(feature), isFalse);
    }
    for (final feature in [
      AppFeature.trim,
      AppFeature.rotate,
      AppFeature.mute,
      AppFeature.inboundShare,
      AppFeature.resultAccess,
    ]) {
      expect(policy.allows(feature), isTrue);
    }
    expect(
      () => policy.require(AppFeature.batch),
      throwsA(isA<FeatureUnavailable>()),
    );
    expect(
      () => policy.requireRequest(
        const JobRequest.video(VideoSettings(targetBytes: 500000)),
      ),
      throwsA(isA<MediaFailure>()),
    );
  });
}

class FakeJobs extends JobController {
  FakeJobs(JobStore store)
    : super(store, FfmpegMediaEngine(runtime: FakeRuntime([])));
  final order = <String>[];
  int active = 0, maxActive = 0;
  String? failId;
  bool canceled = false;
  Completer<void>? gate;
  final started = Completer<void>();
  void Function()? afterRun;
  @override
  Future<void> cancel() async {
    canceled = true;
    if (gate != null && !gate!.isCompleted) gate!.complete();
  }

  @override
  Future<ConversionResult> run(String id) async {
    canceled = false;
    active++;
    if (active > maxActive) maxActive = active;
    order.add(id);
    if (!started.isCompleted) started.complete();
    try {
      if (gate != null) await gate!.future;
      if (canceled) throw const MediaFailure(MediaError.canceled);
      if (id == failId) throw const MediaFailure(MediaError.processingFailed);
      return ConversionResult(
        file: File('/unused/result'),
        media: MediaInfo(
          format: 'mp4',
          duration: const Duration(seconds: 3),
          streams: const [],
        ),
        bytes: 1,
      );
    } finally {
      active--;
      afterRun?.call();
    }
  }
}

class OneFailureQueueStore extends QueueStore {
  OneFailureQueueStore(super.root);
  bool failNext = false;
  @override
  Future<void> save(QueueRecord next, {required int? expectedRevision}) {
    if (failNext) {
      failNext = false;
      return Future.error(
        const FileSystemException('Controlled queue metadata failure'),
      );
    }
    return super.save(next, expectedRevision: expectedRevision);
  }
}

class PostCommitQueueStore extends QueueStore {
  PostCommitQueueStore(super.root);
  @override
  Future<void> save(QueueRecord next, {required int? expectedRevision}) async {
    await super.save(next, expectedRevision: expectedRevision);
    throw const FileSystemException('Controlled post-rename failure');
  }
}
