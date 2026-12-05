import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_controller.dart';
import 'package:video_converter/queue/queue_record.dart';
import 'package:video_converter/queue/queue_store.dart';

import 'phase2_queue_test.dart' show FakeJobs;

class AdmissionClaimStore extends QueueStore {
  AdmissionClaimStore(super.root);
  final claim = Completer<void>(), release = Completer<void>();
  bool held = false;
  @override
  Future<void> save(QueueRecord next, {required int? expectedRevision}) async {
    if (!held && next.members.any((m) => m.state == QueueMemberState.running)) {
      held = true;
      claim.complete();
      await release.future;
    }
    await super.save(next, expectedRevision: expectedRevision);
  }
}

class AdmissionStopStore extends QueueStore {
  AdmissionStopStore(super.root);
  final entered = Completer<void>(), release = Completer<void>();
  final secondEntered = Completer<void>(), secondRelease = Completer<void>();
  bool hold = false;
  @override
  Future<void> save(QueueRecord next, {required int? expectedRevision}) async {
    if (hold) {
      if (next.stopAfterCurrent) {
        entered.complete();
        await release.future;
      } else {
        secondEntered.complete();
        await secondRelease.future;
      }
    }
    await super.save(next, expectedRevision: expectedRevision);
  }
}

void main() {
  for (final paidSingle in [false, true]) {
    test(
      '${paidSingle ? 'WAV' : 'free'} single permit cannot authorize a batch',
      () async {
        final parent = await Directory('.build/queue-admission-races')
            .create(recursive: true);
        final root = (await parent.createTemp('scope-')).absolute;
        final source = await File('${root.path}/inputs/source.mp4')
            .create(recursive: true);
        await source.writeAsBytes([1, 2, 3]);
        final store = JobStore(root);
        final request = paidSingle
            ? const JobRequest.audio(AudioTarget.wav)
            : const JobRequest.video(VideoSettings());
        final record = await store.create(source, request);
        final jobs = FakeJobs(store);
        await jobs.initialize();
        final single = jobs.captureAdmission(
          request,
          sourceBytes: record.sourceBytes,
          sourceSha256: record.sourceSha256,
          paid: paidSingle,
        );
        jobs.rememberAdmission(record, single);
        final queueStore = QueueStore(Directory('${root.path}/queue'));
        final queue = QueueController(
          store: queueStore,
          jobs: jobs,
          features: FeaturePolicy(currentVerifiedPro: () => true),
          canContinue: () => true,
        );
        try {
          await queue.initialize();
          expect(jobs.hasCurrentAdmission(record.id), isTrue);
          expect(jobs.hasCurrentBatchAdmission(record.id), isFalse);
          await expectLater(
            queue.create('scope', [record.id]),
            throwsA(isA<FeatureUnavailable>()),
          );
          expect(queue.record, isNull);
          await queueStore.save(
            QueueRecord(
              id: 'retained-scope',
              members: [QueueMember(jobId: record.id)],
            ),
            expectedRevision: null,
          );
          await queue.initialize();
          await expectLater(queue.start(), throwsA(isA<FeatureUnavailable>()));
          expect(jobs.order, isEmpty);
          expect(queue.record!.members.single.state, QueueMemberState.waiting);
          expect((await store.load(record.id)).state, JobState.ready);
          expect(await source.readAsBytes(), [1, 2, 3]);
        } finally {
          queue.dispose();
          jobs.dispose();
          await root.delete(recursive: true);
        }
      },
    );
  }

  test('metadata settlement waits for a held revocation stop write', () async {
    final parent = await Directory('.build/queue-admission-races')
        .create(recursive: true);
    final root = (await parent.createTemp('settlement-')).absolute;
    final source = await File('${root.path}/inputs/source.mp4')
        .create(recursive: true);
    await source.writeAsBytes([1, 2, 3]);
    final jobs = FakeJobs(JobStore(root));
    final job = await jobs.store.create(
      source,
      const JobRequest.video(VideoSettings()),
    );
    await jobs.initialize();
    final store = AdmissionStopStore(Directory('${root.path}/queue'));
    final queue = QueueController(
      store: store,
      jobs: jobs,
      features: const FeaturePolicy(internalProEnabled: true),
      canContinue: () => true,
    );
    try {
      await queue.initialize();
      await queue.create('settlement', [job.id]);
      store.hold = true;
      final write = queue.setStopAfterCurrent(true);
      await store.entered.future;
      final queued = queue.setStopAfterCurrent(false);
      var settled = false;
      final drain = queue.whenSettled().then((_) => settled = true);
      await Future<void>.value();
      expect(settled, isFalse);
      expect(queue.record!.stopAfterCurrent, isFalse);
      store.release.complete();
      await write;
      await store.secondEntered.future;
      expect(settled, isFalse);
      expect((await store.load())!.stopAfterCurrent, isTrue);
      store.secondRelease.complete();
      await queued;
      await drain;
      expect(settled, isTrue);
      expect((await store.load())!.stopAfterCurrent, isFalse);
    } finally {
      queue.dispose();
      jobs.dispose();
      await root.delete(recursive: true);
    }
  });
  test(
    'revocation during awaited claim cannot start a basic paid batch member',
    () async {
      final parent = await Directory('.build/queue-admission-races')
          .create(recursive: true);
      final root = (await parent.createTemp('case-')).absolute;
      final source = await File('${root.path}/inputs/source.mp4')
          .create(recursive: true);
      await source.writeAsBytes([1, 2, 3]);
      final store = JobStore(root);
      final record = await store.create(
        source,
        const JobRequest.video(VideoSettings()),
      );
      final jobs = FakeJobs(store);
      await jobs.initialize();
      final queueStore = AdmissionClaimStore(Directory('${root.path}/queue'));
      final queue = QueueController(
        store: queueStore,
        jobs: jobs,
        features: const FeaturePolicy(internalProEnabled: true),
        canContinue: () => true,
      );
      try {
        await queue.initialize();
        await queue.create('race', [record.id]);
        expect(jobs.hasCurrentAdmission(record.id), isTrue);
        final start = queue.start();
        await queueStore.claim.future;
        await expectLater(queue.start(), throwsA(isA<MediaFailure>()));
        jobs.invalidatePaidAdmissions();
        expect(jobs.hasCurrentAdmission(record.id), isFalse);
        queueStore.release.complete();
        await start;
        expect(jobs.order, isEmpty);
        expect(queue.record!.members.single.state, QueueMemberState.waiting);
        expect((await store.load(record.id)).state, JobState.ready);
        expect(await source.readAsBytes(), [1, 2, 3]);
      } finally {
        queue.dispose();
        jobs.dispose();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'a relaunched basic queue requires fresh admission despite stored evidence',
    () async {
      final parent = await Directory('.build/queue-admission-races')
          .create(recursive: true);
      final root = (await parent.createTemp('relaunch-')).absolute;
      final source = await File('${root.path}/inputs/source.mp4')
          .create(recursive: true);
      await source.writeAsBytes([1, 2, 3]);
      final store = JobStore(root);
      final now = DateTime.now().toUtc();
      final record = await store.create(
        source,
        const JobRequest.video(VideoSettings()),
        snapshots: JobSnapshots(
          entitlement: EntitlementSnapshot(
            evidence: EntitlementEvidence.verifiedStore,
            admittedAt: now.subtract(const Duration(days: 2)),
            expiresAt: now.subtract(const Duration(days: 1)),
          ),
        ),
      );
      final first = FakeJobs(store);
      await first.initialize();
      final queueStore = QueueStore(Directory('${root.path}/queue'));
      final oldQueue = QueueController(
        store: queueStore,
        jobs: first,
        features: const FeaturePolicy(internalProEnabled: true),
        canContinue: () => true,
      );
      await oldQueue.initialize();
      await oldQueue.create('relaunch', [record.id]);
      oldQueue.dispose();
      first.dispose();
      final jobs = FakeJobs(store);
      await jobs.initialize();
      final queue = QueueController(
        store: queueStore,
        jobs: jobs,
        features: FeaturePolicy(currentVerifiedPro: () => true),
        canContinue: () => true,
      );
      try {
        await queue.initialize();
        expect(jobs.hasCurrentAdmission(record.id), isFalse);
        await expectLater(queue.start(), throwsA(isA<FeatureUnavailable>()));
        expect(jobs.order, isEmpty);
        expect(queue.record!.members.single.state, QueueMemberState.waiting);
        expect(await source.readAsBytes(), [1, 2, 3]);
      } finally {
        queue.dispose();
        jobs.dispose();
        await root.delete(recursive: true);
      }
    },
  );
}
