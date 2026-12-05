import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';

void main() {
  test(
    'typed admission snapshots round trip under v2 and stay immutable',
    () async {
      final root = await (await Directory(
        '.build/snapshot-tests',
      ).create(recursive: true)).createTemp('case-');
      addTearDown(() => root.delete(recursive: true));
      final store = JobStore(root.absolute);
      final input = await File('${root.path}/inputs/source.mp4')
          .create(recursive: true);
      await input.writeAsBytes([1, 2, 3]);
      const request = JobRequest.video(
        VideoSettings(edits: MediaEdits(mute: true)),
      );
      final snapshots = JobSnapshots(
        batch: const BatchSnapshot(id: 'batch-one', position: 0, total: 2),
        preset: const PresetSnapshot(
          id: 'profile-one',
          version: 1,
          name: 'Quiet',
          request: request,
        ),
        capability: CapabilitySnapshot(
          encoders: ['h264_mediacodec'],
          maxLongEdge: 1920,
          maxShortEdge: 1080,
          maxFrameRate: 30,
        ),
        entitlement: EntitlementSnapshot(
          evidence: EntitlementEvidence.internalPreview,
          admittedAt: DateTime.utc(2026, 10, 17),
        ),
      );
      final job = await store.create(
        input.absolute,
        request,
        snapshots: snapshots,
      );
      expect(job.toJson()['schemaVersion'], 2);
      expect(
        (await store.load(job.id)).snapshots!.toJson(),
        snapshots.toJson(),
      );
      await store.save(job.update(state: JobState.interrupted));
      final current = await store.load(job.id);
      final json = current.update(state: JobState.failed).toJson();
      final changed = JobRecord.fromJson({
        ...json,
        'snapshots': const JobSnapshots(
          batch: BatchSnapshot(id: 'another', position: 0, total: 2),
        ).toJson(),
      });
      await expectLater(store.save(changed), throwsStateError);
      expect(
        () => snapshots.capability!.encoders.add('future'),
        throwsUnsupportedError,
      );
      expect(
        () => JobSnapshots.fromJson({...snapshots.toJson(), 'future': true}),
        throwsFormatException,
      );
      expect(
        () =>
            BatchSnapshot.fromJson({'id': 'batch', 'position': 2, 'total': 2}),
        throwsFormatException,
      );
      expect(
        () => CapabilitySnapshot.fromJson({
          ...snapshots.capability!.toJson(),
          'maxLongEdge': 0,
        }),
        throwsFormatException,
      );
      expect(
        (await store.load(job.id)).snapshots!.preset!.request.edits.mute,
        isTrue,
      );
    },
  );
  test('v1 identity jobs keep their exact serialization without snapshot placeholders', () {
    final now = DateTime.utc(2026, 10, 17);
    final legacy = JobRecord(
      id: 'legacy-job',
      createdAt: now,
      updatedAt: now,
      request: const JobRequest.audio(AudioTarget.mp3),
      inputPath: 'inputs/source.mp4',
      sourceBytes: 3,
      sourceSha256: 'a' * 64,
    );
    expect(legacy.toJson()['schemaVersion'], 1);
    expect(legacy.toJson().containsKey('snapshots'), isFalse);
    expect(JobRecord.fromJson(legacy.toJson()).toJson(), legacy.toJson());
  });
}
