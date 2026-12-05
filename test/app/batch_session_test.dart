import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_configuration.dart';
import 'package:video_converter/features/batch/batch_plan.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/profiles/saved_preset.dart';
import 'package:video_converter/profiles/preset_resolver.dart';
import 'package:video_converter/inputs/batch_input_platform.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/ffmpeg_runtime.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/queue/queue_record.dart';

import '../support/session_fixture.dart';
import '../support/native_encoder_inventory.dart';

class TestBatchPlatform implements BatchInputPlatform {
  late TestInputPlatform input;
  int count = 3, calls = 0, cancels = 0;
  int? corruptIndex;
  final corruptIndices = <int>{};
  bool pickerCanceled = false;
  Completer<void>? gate;
  @override
  Future<BatchInputResult> acquire({
    required String batchId,
    required InputKind kind,
    required int limit,
    required void Function(InputProgress) onProgress,
  }) async {
    calls++;
    if (gate != null) await gate!.future;
    if (pickerCanceled) return const BatchInputResult([], canceled: true);
    final entries = <BatchInputEntry>[];
    for (var i = 0; i < count && i < limit; i++) {
      final attempt = 'nativebatch-$calls-$i';
      input.corrupt = corruptIndex == i || corruptIndices.contains(i);
      await input.commit(attempt, kind);
      entries.add(
        BatchInputEntry(
          index: i,
          status: BatchInputStatus.staged,
          attempt: attempt,
        ),
      );
    }
    input.corrupt = false;
    return BatchInputResult(entries);
  }

  @override
  Future<void> cancel(String batchId) async {
    cancels++;
    if (gate != null && !gate!.isCompleted) gate!.complete();
  }
}

void main() {
  late SessionFixture f;
  late TestBatchPlatform batch;
  var disposedOriginal = false;
  var foreground = true;
  var available = 1 << 40;
  setUp(() async {
    disposedOriginal = false;
    batch = TestBatchPlatform();
    foreground = true;
    available = 1 << 40;
    f = await SessionFixture.create(
      features: const FeaturePolicy(internalProEnabled: true),
      batchInputs: batch,
      foregroundCheck: () => foreground,
      availableBytes: () async => available,
    );
    batch.input = f.input;
  });
  tearDown(() => f.dispose(disposeSession: !disposedOriginal));
  Future<List<BatchPlan>> plans() async {
    final capabilities = await f.engine.initialize();
    return f.session.sources
        .map(
          (source) => BatchPlan.resolve(
            source: source,
            task: ConversionTask.video,
            capabilities: capabilities,
            encoder: VideoEncoder.mediaCodec,
          ),
        )
        .toList();
  }

  for (final scenario in [
    (
      count: 0,
      corrupt: <int>{},
      message: '0 files added. 0 files need attention.',
    ),
    (
      count: 1,
      corrupt: <int>{},
      message: '1 file added. 0 files need attention.',
    ),
    (
      count: 1,
      corrupt: <int>{0},
      message: '0 files added. 1 file needs attention.',
    ),
    (
      count: 2,
      corrupt: <int>{0},
      message: '1 file added. 1 file needs attention.',
    ),
    (
      count: 3,
      corrupt: <int>{1},
      message: '2 files added. 1 file needs attention.',
    ),
    (
      count: 3,
      corrupt: <int>{0, 2},
      message: '1 file added. 2 files need attention.',
    ),
    (
      count: 3,
      corrupt: <int>{},
      message: '3 files added. 0 files need attention.',
    ),
  ]) {
    test('import outcome grammar: ${scenario.message}', () async {
      batch.count = scenario.count;
      batch.corruptIndices.addAll(scenario.corrupt);
      await f.session.acquireMany(InputKind.files);
      expect(f.session.message, scenario.message);
      expect(
        f.session.sources,
        hasLength(scenario.count - scenario.corrupt.length),
      );
      expect(f.session.acquisitionIssues, hasLength(scenario.corrupt.length));
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.videoCount, 0);
      expect(f.engine.audioCount, 0);
    });
  }
  test(
    'import outcome grammar: canceled singular attention retains selection',
    () async {
      await f.session.acquire(InputKind.files);
      final selected = f.session.source;
      batch.count = 1;
      batch.gate = Completer<void>();
      final pending = f.session.acquireMany(InputKind.files);
      await f.session.cancelAcquisition();
      await pending;
      expect(
        f.session.message,
        'Import canceled. 1 file remains selected. 1 file needs attention.',
      );
      expect(f.session.source, same(selected));
      expect(f.session.acquisitionIssues, hasLength(1));
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.videoCount, 0);
    },
  );
  test('community Release admits a batch without store access', () async {
    final platform = TestBatchPlatform()..count = 2;
    const community = CommerceConfiguration(
      platform: TargetPlatform.android,
      releaseMode: true,
      communityBuild: true,
      billingEnabled: true,
    );
    final fixture = await SessionFixture.create(
      features: const FeaturePolicy(configuration: community),
      batchInputs: platform,
      availableBytes: () async => 1 << 40,
    );
    addTearDown(fixture.dispose);
    platform.input = fixture.input;
    expect(community.nativeStoreEnabled, isFalse);
    expect(fixture.session.commerce, isNull);
    expect(AppFeature.values.every(fixture.session.features.allows), isTrue);
    await fixture.session.acquireMany(InputKind.files);
    final capabilities = await fixture.engine.initialize();
    final reviewed = fixture.session.sources.map(
      (source) => BatchPlan.resolve(
        source: source,
        task: ConversionTask.video,
        capabilities: capabilities,
        encoder: VideoEncoder.mediaCodec,
      ),
    );
    await fixture.session.prepareBatch(reviewed.toList());
    expect(fixture.session.jobs.records, hasLength(2));
    for (final job in fixture.session.jobs.records) {
      final durable = await fixture.session.jobs.store.load(job.id);
      expect(
        durable.snapshots?.entitlement?.evidence,
        EntitlementEvidence.communityBuild,
      );
    }
  });

  test(
    'realistic large native capabilities admit two waiting jobs without encoding',
    () async {
      batch.count = 2;
      f.engine.encoders = FfmpegRuntime.parseEncoderListing(
        nativeEncoderListing(),
      ).toSet();
      expect(f.engine.encoders.length, greaterThan(100));
      await f.session.acquireMany(InputKind.files);
      final sources = f.session.sources.toList();
      await f.session.prepareBatch(await plans());
      expect(f.session.jobs.records, hasLength(2));
      expect(f.session.queue.record!.count(QueueMemberState.waiting), 2);
      expect(f.engine.videoCount, 0);
      expect(f.engine.audioCount, 0);
      for (final job in f.session.jobs.records) {
        expect(job.state, JobState.ready);
        expect(job.toJson()['schemaVersion'], 2);
        expect(job.snapshots!.capability!.encoders, {
          'h264_mediacodec',
          'h264_videotoolbox',
          'aac',
          'libmp3lame',
          'pcm_s16le',
        });
        final durable = await f.session.jobs.store.load(job.id);
        expect(durable.snapshots!.toJson(), job.snapshots!.toJson());
        expect(
          await File('${f.root.path}/jobs/${job.id}.json').length(),
          lessThan(65536),
        );
      }
      for (final source in sources) {
        expect(await fileSha256(source.input.file), source.input.sha256);
      }
    },
  );

  for (final missing in ['h264_mediacodec', 'aac']) {
    test(
      'fresh admission still rejects missing required $missing before creating jobs',
      () async {
        batch.count = 2;
        f.engine.encoders = FfmpegRuntime.parseEncoderListing(
          nativeEncoderListing(),
        ).toSet();
        await f.session.acquireMany(InputKind.files);
        final reviewed = await plans();
        expect(reviewed.every((plan) => plan.isReady), isTrue);
        f.engine.encoders.remove(missing);
        await expectLater(
          f.session.prepareBatch(reviewed),
          throwsA(
            isA<MediaFailure>().having(
              (failure) => failure.code,
              'code',
              MediaError.unsupportedEncoder,
            ),
          ),
        );
        expect(f.session.jobs.records, isEmpty);
        expect(f.session.queue.record, isNull);
        expect(f.engine.videoCount, 0);
        expect(f.engine.audioCount, 0);
      },
    );
  }

  test(
    'missing original replacement preserves history and waits for explicit Continue',
    () async {
      f.engine.encoders = FfmpegRuntime.parseEncoderListing(
        nativeEncoderListing(),
      ).toSet();
      await f.session.acquireMany(InputKind.files);
      await f.session.prepareBatch(await plans());
      final old = f.session.jobs.records.first;
      f.engine.onVideo = (input, output, settings) async {
        if (input.path == f.session.jobs.store.file(old.inputPath).path) {
          throw const MediaFailure(MediaError.inputUnavailable);
        }
        return f.engine.publishVideo(input, output, settings);
      };
      await f.session.startQueue();
      expect(f.session.queue.record!.count(QueueMemberState.failed), 1);
      expect(f.session.queue.record!.count(QueueMemberState.completed), 2);
      final historical = (await f.session.jobs.store.load(old.id)).toJson();
      await File(f.session.jobs.store.file(old.inputPath).path).delete();
      f.input.onAcquire = (attempt, kind, progress) async {
        await f.input.commit(attempt, kind);
        final directory = Directory(
          '${f.input.root.path}/inputs/import-$attempt',
        );
        final source = await File(
          '${directory.path}/source.media',
        ).writeAsBytes([8, 8, 8, 8]);
        final receipt = File('${directory.path}/input.json');
        final json =
            jsonDecode(await receipt.readAsString()) as Map<String, dynamic>;
        json['sha256'] = await fileSha256(source);
        await receipt.writeAsString(jsonEncode(json));
        return true;
      };
      await f.session.acquire(InputKind.files);
      final priorQueue = f.session.queue.record!.toJson();
      final priorCount = f.session.jobs.retainedRecords.length;
      await expectLater(
        f.session.replaceQueueSource(old.id, f.session.source!),
        throwsA(
          isA<QueueReselectionFailure>().having(
            (e) => e.message,
            'message',
            contains('different file'),
          ),
        ),
      );
      expect(f.session.queue.record!.toJson(), priorQueue);
      expect(f.session.jobs.retainedRecords.length, priorCount);
      f.input.onAcquire = null;
      await f.session.acquire(InputKind.files);
      final before = f.engine.videoCount;
      await f.session.replaceQueueSource(old.id, f.session.source!);
      final replacement = f.session.queue.record!.members.firstWhere(
        (m) => m.state == QueueMemberState.waiting,
      );
      expect(replacement.jobId, isNot(old.id));
      expect(f.engine.videoCount, before);
      expect((await f.session.jobs.store.load(old.id)).toJson(), historical);
      final next = await f.session.jobs.store.load(replacement.jobId);
      expect(next.request.toJson(), old.request.toJson());
      expect(next.sourceSha256, old.sourceSha256);
      expect(next.snapshots!.batch!.toJson(), old.snapshots!.batch!.toJson());
      await f.session.startQueue();
      expect(f.engine.videoCount, before + 1);
      expect(f.session.queue.record!.count(QueueMemberState.completed), 3);
      expect((await f.session.jobs.store.load(old.id)).toJson(), historical);
    },
  );
  test(
    'saved preset resolves per source and admitted snapshots survive preset deletion',
    () async {
      f.engine.encoders = FfmpegRuntime.parseEncoderListing(
        nativeEncoderListing(),
      ).toSet();
      await f.session.acquireMany(InputKind.files);
      final preset = await f.session.presetStore.create(
        'Quiet',
        const JobRequest.video(VideoSettings(edits: MediaEdits(mute: true))),
      );
      final cap = await f.engine.initialize();
      final resolved = f.session.sources
          .map(
            (source) => BatchPlan.fromPreset(
              preset: preset,
              policy: f.session.features,
              source: source,
              capabilities: cap,
              encoder: VideoEncoder.mediaCodec,
            ),
          )
          .toList();
      await f.session.prepareBatch(resolved);
      await f.session.presetStore.delete(preset);
      expect(
        f.session.jobs.records.every(
          (job) =>
              job.snapshots!.preset!.id == preset.id && job.request.edits.mute,
        ),
        isTrue,
      );
      await f.session.startQueue();
      expect(
        f.session.jobs.records.every((job) => job.state == JobState.completed),
        isTrue,
      );
    },
  );
  test(
    'single preset conversion preserves the exact resolved request and snapshot',
    () async {
      f.engine.encoders = FfmpegRuntime.parseEncoderListing(
        nativeEncoderListing(),
      ).toSet();
      await f.session.acquire(InputKind.files);
      final preset = SavedPreset.fromReviewed(
        id: 'preset-quiet-custom',
        name: 'Quiet custom',
        request: const JobRequest.video(
          VideoSettings(videoBitrate: 987000, edits: MediaEdits(mute: true)),
        ),
      );
      final cap = await f.engine.initialize();
      final resolution = PresetResolver(f.session.features).resolve(
        preset: preset,
        source: f.session.source!,
        capabilities: cap,
        encoder: VideoEncoder.mediaCodec,
      );
      final plan = ConversionPlan.fromRequest(
        source: f.session.source!,
        capabilities: cap,
        encoder: VideoEncoder.mediaCodec,
        request: resolution.request!,
        presetSnapshot: resolution.snapshot,
      );
      await f.session.convertVideo(plan);
      expect(f.session.jobs.records.single.state, JobState.completed);
      expect(f.session.jobs.records.single.snapshots!.preset!.id, preset.id);
      expect(
        f.session.jobs.records.single.request.videoSettings!.videoBitrate,
        987000,
      );
    },
  );
  test(
    'canceling multi acquisition preserves committed copies and earlier selection',
    () async {
      await f.session.acquire(InputKind.files);
      final previous = f.session.source;
      batch.gate = Completer<void>();
      final pending = f.session.acquireMany(InputKind.files);
      await f.session.cancelAcquisition();
      await pending;
      expect(batch.cancels, 1);
      expect(f.session.source, same(previous));
      expect(f.session.sources.length, 1);
      expect(f.session.acquisitionIssues.length, 3);
      expect(
        f.session.message,
        'Import canceled. 1 file remains selected. 3 files need attention.',
      );
      expect(f.engine.videoCount, 0);
      expect(
        await Directory(
          '${f.root.path}/inputs/import-nativebatch-1-0',
        ).exists(),
        isTrue,
      );
    },
  );
  test(
    'single import replaces, explicit add appends and every selected input is leased',
    () async {
      await f.session.acquire(InputKind.files);
      final first = f.session.source!;
      await f.session.acquire(InputKind.files, append: true);
      expect(f.session.sources.length, 2);
      expect(f.session.sources.first, same(first));
      expect(() => f.session.sources.clear(), throwsUnsupportedError);
      await f.session.acquire(InputKind.files);
      expect(f.session.sources.length, 1);
      expect(f.session.source, isNot(same(first)));
      expect(await first.input.file.exists(), isTrue);
    },
  );
  test(
    'multi import verifies every receipt and keeps explicit failed rows',
    () async {
      batch.corruptIndex = 1;
      await f.session.acquireMany(InputKind.files);
      expect(f.session.sources.length, 2);
      expect(f.session.acquisitionIssues.single, contains('File 2'));
      expect(f.engine.videoCount, 0);
      expect(f.session.jobs.records, isEmpty);
      expect(
        await Directory(
          '${f.root.path}/inputs/import-nativebatch-1-1',
        ).exists(),
        isTrue,
      );
    },
  );
  test(
    'batch admission snapshots requests and never starts until explicit Start',
    () async {
      await f.session.acquireMany(InputKind.files);
      await f.session.prepareBatch(await plans());
      expect(f.session.jobs.records.length, 3);
      expect(f.engine.videoCount, 0);
      expect(f.session.queue.record!.count(QueueMemberState.waiting), 3);
      for (final job in f.session.jobs.records) {
        expect(job.snapshots!.batch!.total, 3);
        expect(job.toJson()['schemaVersion'], 2);
      }
      await f.session.startQueue();
      expect(f.engine.videoCount, 3);
      expect(
        f.session.jobs.records.every((j) => j.state == JobState.completed),
        isTrue,
      );
      expect(f.session.queue.record!.count(QueueMemberState.completed), 3);
    },
  );
  test(
    'source tampering and insufficient aggregate space reject before any job',
    () async {
      await f.session.acquireMany(InputKind.files);
      final reviewed = await plans();
      available = 1;
      await expectLater(
        f.session.prepareBatch(reviewed),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.insufficientStorage,
          ),
        ),
      );
      expect(f.session.jobs.records, isEmpty);
      available = 1 << 40;
      await reviewed.last.source.input.file.writeAsBytes([8, 8, 8, 8]);
      await expectLater(
        f.session.prepareBatch(reviewed),
        throwsA(
          isA<MediaFailure>().having(
            (e) => e.code,
            'code',
            MediaError.inputUnavailable,
          ),
        ),
      );
      expect(f.session.jobs.records, isEmpty);
      expect(f.engine.videoCount, 0);
    },
  );
  test(
    'queue operation excludes imports/tools and fresh foreground stops the next encode',
    () async {
      await f.session.acquireMany(InputKind.files);
      await f.session.prepareBatch(await plans());
      final gate = Completer<void>();
      final entered = Completer<void>();
      f.engine.onVideo = (input, output, settings) async {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
        if (f.engine.videoCount == 1) foreground = false;
        return f.engine.publishVideo(input, output, settings);
      };
      final running = f.session.startQueue();
      await entered.future;
      expect(f.session.isBusy, isTrue);
      final count = f.input.acquireCount;
      await f.session.acquire(InputKind.files);
      var toolsOpened = false;
      await f.session.withAppTools(() async {
        toolsOpened = true;
      });
      expect(f.input.acquireCount, count);
      expect(toolsOpened, isFalse);
      gate.complete();
      await running;
      expect(f.engine.videoCount, 1);
      expect(f.session.queue.record!.count(QueueMemberState.waiting), 2);
      expect(f.session.queueWaitReason, contains('Keep ClipSail open'));
      foreground = true;
      await f.session.startQueue();
      expect(f.engine.videoCount, 3);
    },
  );
  test(
    'relaunch restores waiting members without encoding or provider access',
    () async {
      await f.session.acquireMany(InputKind.files);
      await f.session.prepareBatch(await plans());
      f.session.dispose();
      disposedOriginal = true;
      final restored = ConverterSession(
        inputs: InputController(InputStore(f.root), f.input),
        jobs: JobController(JobStore(f.root), f.engine),
        engine: f.engine,
        features: const FeaturePolicy(internalProEnabled: true),
        availableBytes: () async => 1 << 40,
      );
      try {
        await restored.initialize();
        expect(restored.queue.record!.count(QueueMemberState.waiting), 3);
        expect(f.engine.videoCount, 0);
        expect(batch.calls, 1);
        await restored.startQueue();
        expect(f.engine.videoCount, 3);
      } finally {
        restored.dispose();
      }
    },
  );
  test(
    'eligible subset of one is explicit and keeps unchosen sources untouched',
    () async {
      await f.session.acquireMany(InputKind.files);
      final all = await plans();
      await f.session.prepareBatch([all[1]]);
      expect(f.session.jobs.records.length, 1);
      expect(f.session.jobs.records.single.snapshots!.batch, isNull);
      expect(f.session.sources.length, 3);
      await f.session.startQueue();
      expect(f.engine.videoCount, 1);
      for (final source in f.session.sources) {
        expect(await source.input.file.readAsBytes(), [1, 2, 3, 4]);
      }
    },
  );
}
