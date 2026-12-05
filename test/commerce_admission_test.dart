import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/inputs/batch_input_platform.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/commerce/entitlement_verifier.dart';
import 'package:video_converter/commerce/store_contract.dart';
import 'package:video_converter/features/batch/batch_plan.dart';
import 'package:video_converter/app/conversion_task.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/configure/compression_sample_lease.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/queue/queue_record.dart';

import 'support/session_fixture.dart';
import 'support/compression_sample_fixture.dart';

class AdmissionStore implements StoreGateway {
  final events = StreamController<StorePurchaseUpdate>.broadcast(sync: true);
  @override
  Stream<StorePurchaseUpdate> get updates => events.stream;
  @override
  Future<StoreCatalog> loadCatalog() async =>
      StoreCatalog(StoreAvailability.available, const []);
  @override
  Future<StorePurchaseUpdate> purchase(
    StorePurchaseSelection selection,
  ) async => const StorePurchaseUpdate(PurchaseStatus.unavailable);
  @override
  Future<StoreOwnershipQuery> queryCurrentPurchases() async =>
      StoreOwnershipQuery(StoreAvailability.available, const []);
  @override
  Future<List<StorePurchaseUpdate>> restore() async => const [];
  @override
  Future<void> completeDelivery(StoreDeliveryCompletion completion) async =>
      throw StateError('No purchase is performed by admission tests');
}

class AdmissionBatchPlatform implements BatchInputPlatform {
  int calls = 0, cancels = 0;
  @override
  Future<BatchInputResult> acquire({
    required String batchId,
    required InputKind kind,
    required int limit,
    required void Function(InputProgress) onProgress,
  }) async {
    calls++;
    return const BatchInputResult([], canceled: true);
  }

  @override
  Future<void> cancel(String batchId) async {
    cancels++;
  }
}

class AdmissionVerifier implements EntitlementVerifier {
  AdmissionVerifier(this.clock)
    : expiry = clock().add(const Duration(hours: 1));
  final DateTime Function() clock;
  EntitlementStatus status = EntitlementStatus.active;
  StorePlatform platform = StorePlatform.apple;
  DateTime? expiry;
  bool fail = false;
  int calls = 0;
  Completer<void>? barrier;
  Completer<void>? entered;
  Future<EntitlementVerification> result() async {
    calls++;
    entered?.complete();
    if (barrier != null) await barrier!.future;
    if (fail) throw StateError('Controlled current-query outage');
    return EntitlementVerification(
      status: status,
      source: status == EntitlementStatus.unavailable
          ? EntitlementSource.unavailable
          : EntitlementSource.platformCurrent,
      checkedAt: clock(),
      platform: platform,
      kind: StoreProductKind.subscription,
      storeExpiresAt: expiry,
      subscriptionState: platform == StorePlatform.apple
          ? StoreSubscriptionState.subscribed
          : null,
    );
  }

  @override
  Future<EntitlementVerification> refresh() => result();
  @override
  Future<EntitlementVerification> verify(StorePurchaseUpdate update) =>
      result();
}

class AdmissionFixture {
  DateTime now = DateTime.utc(2026, 10, 22);
  final store = AdmissionStore();
  final batch = AdmissionBatchPlatform();
  late final AdmissionVerifier verifier = AdmissionVerifier(() => now);
  late final CommerceController commerce = CommerceController(
    store: store,
    verifier: verifier,
  );
  late final SessionFixture base;
  static Future<AdmissionFixture> create() async {
    final f = AdmissionFixture();
    f.base = await SessionFixture.create(
      commerce: f.commerce,
      batchInputs: f.batch,
      clock: () => f.now,
      availableBytes: () async => 1 << 40,
    );
    while (f.commerce.busy) {
      await Future<void>.delayed(Duration.zero);
    }
    return f;
  }

  Future<void> dispose() async {
    await base.dispose();
    await store.events.close();
  }

  Future<ConversionPlan> paidPlan() async => ConversionPlan.fromRequest(
    source: base.session.source!,
    capabilities: await base.engine.initialize(),
    encoder: VideoEncoder.mediaCodec,
    request: const JobRequest.video(
      VideoSettings(encoder: VideoEncoder.mediaCodec, advancedControls: true),
    ),
  );
  Future<ConversionPlan> freePlan() async => ConversionPlan.compress(
    source: base.session.source!,
    capabilities: await base.engine.initialize(),
    encoder: VideoEncoder.mediaCodec,
    preset: CompressionPreset.balanced,
  );
  Future<void> prepareTwo() async {
    await base.session.acquire(InputKind.files);
    await base.session.acquire(InputKind.files, append: true);
    final capabilities = await base.engine.initialize();
    await base.session.prepareBatch(
      base.session.sources
          .map(
            (source) => BatchPlan.resolve(
              source: source,
              task: ConversionTask.video,
              capabilities: capabilities,
              encoder: VideoEncoder.mediaCodec,
            ),
          )
          .toList(),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AdmissionFixture f;
  setUp(() async {
    f = await AdmissionFixture.create();
  });
  tearDown(() => f.dispose());

  test(
    'current callback gates Pro only and free features ignore an outage',
    () {
      var active = false;
      final policy = FeaturePolicy(currentVerifiedPro: () => active);
      expect(policy.allows(AppFeature.batch), isFalse);
      active = true;
      expect(policy.allows(AppFeature.batch), isTrue);
      active = false;
      for (final feature in [
        AppFeature.convert,
        AppFeature.trim,
        AppFeature.rotate,
        AppFeature.resultAccess,
        AppFeature.inboundShare,
      ]) {
        expect(policy.allows(feature), isTrue);
      }
    },
  );

  test(
    'new paid job refreshes current ownership and stores no credentials',
    () async {
      await f.base.session.acquire(InputKind.files);
      final before = f.verifier.calls;
      await f.base.session.convertVideo(await f.paidPlan());
      expect(f.verifier.calls, before + 1);
      final job = f.base.session.jobs.retainedRecords.single;
      expect(job.state, JobState.completed);
      expect(
        job.snapshots!.entitlement!.evidence,
        EntitlementEvidence.verifiedStore,
      );
      expect(job.snapshots!.entitlement!.expiresAt, f.verifier.expiry);
      expect(job.snapshots!.entitlement!.toJson().keys.toSet(), {
        'evidence',
        'admittedAt',
        'expiresAt',
      });
      expect(jsonEncode(job.toJson()), isNot(contains('transactionHandle')));
    },
  );

  test(
    'unknown Google renewal expiry remains null in the admission snapshot',
    () async {
      f.verifier.platform = StorePlatform.google;
      f.verifier.expiry = null;
      await f.base.session.acquire(InputKind.files);
      await f.base.session.convertVideo(await f.paidPlan());
      final snapshot =
          f.base.session.jobs.retainedRecords.single.snapshots!.entitlement!;
      expect(snapshot.evidence, EntitlementEvidence.verifiedStore);
      expect(snapshot.expiresAt, isNull);
    },
  );

  test(
    'paid-query failure denies new paid work but free conversion still runs',
    () async {
      await f.base.session.acquire(InputKind.files);
      f.verifier.fail = true;
      await f.base.session.convertVideo(await f.paidPlan());
      expect(f.base.engine.videoCount, 0);
      expect(f.base.session.jobs.retainedRecords, isEmpty);
      final queries = f.verifier.calls;
      await f.base.session.convertVideo(await f.freePlan());
      expect(f.base.engine.videoCount, 1);
      expect(f.verifier.calls, queries);
      expect(
        f.base.session.jobs.retainedRecords.single.state,
        JobState.completed,
      );
    },
  );

  test(
    'a skipped busy refresh cannot authorize paid work from history',
    () async {
      await f.base.session.acquire(InputKind.files);
      f.verifier.barrier = Completer<void>();
      final pending = f.commerce.refreshForAdmission();
      await Future<void>.delayed(Duration.zero);
      expect(f.commerce.busy, isTrue);
      await f.base.session.convertVideo(await f.paidPlan());
      expect(f.base.engine.videoCount, 0);
      expect(f.base.session.jobs.retainedRecords, isEmpty);
      f.verifier.barrier!.complete();
      await pending;
    },
  );

  test('normal expiry does not cancel an admitted active conversion', () async {
    await f.base.session.acquire(InputKind.files);
    final started = Completer<void>(), release = Completer<void>();
    f.base.engine.onVideo = (input, directory, settings) async {
      started.complete();
      await release.future;
      return f.base.engine.publishVideo(input, directory, settings);
    };
    final conversion = f.base.session.convertVideo(await f.paidPlan());
    await started.future;
    f.now = f.now.add(const Duration(hours: 2));
    f.verifier.status = EntitlementStatus.expired;
    await f.commerce.refresh();
    expect(f.base.engine.cancelCount, 0);
    release.complete();
    await conversion;
    expect(
      f.base.session.jobs.retainedRecords.single.state,
      JobState.completed,
    );
    expect(f.base.session.features.allows(AppFeature.advancedVideo), isFalse);
  });

  test('admitted Apple queue members finish over explicit expiry without new queries', () async {
    await f.prepareTwo();
    final started = Completer<void>(), release = Completer<void>();
    var encodes = 0;
    f.base.engine.onVideo = (input, directory, settings) async {
      if (++encodes == 1) {
        started.complete();
        await release.future;
      }
      return f.base.engine.publishVideo(input, directory, settings);
    };
    final run = f.base.session.startQueue();
    await started.future;
    f.now = f.now.add(const Duration(hours: 2));
    f.verifier.status = EntitlementStatus.expired;
    await f.commerce.refresh();
    expect(f.commerce.lastVerification!.platform, StorePlatform.apple);
    expect(f.commerce.entitlementStatus, EntitlementStatus.expired);
    final queries = f.verifier.calls;
    release.complete();
    await run;
    expect(f.base.engine.videoCount, 2);
    expect(f.verifier.calls, queries);
    expect(f.base.session.queue.record!.count(QueueMemberState.completed), 2);
    expect(f.base.engine.cancelCount, 0);
  });

  test('Google current empty ownership halts future paid starts without canceling active work', () async {
    f.verifier.platform = StorePlatform.google;
    f.verifier.expiry = null;
    await f.prepareTwo();
    final inputs = f.base.session.sources
        .map((source) => source.input)
        .toList();
    final originalBytes = [
      for (final input in inputs) await input.file.readAsBytes(),
    ];
    final started = Completer<void>(), release = Completer<void>();
    f.base.engine.onVideo = (input, directory, settings) async {
      started.complete();
      await release.future;
      return f.base.engine.publishVideo(input, directory, settings);
    };
    final run = f.base.session.startQueue();
    try {
      await started.future;
      f.verifier.status = EntitlementStatus.none;
      await f.commerce.refresh();
      expect(f.commerce.entitlementStatus, EntitlementStatus.none);
      expect(f.commerce.lastVerification!.status, EntitlementStatus.none);
      expect(
        f.commerce.lastVerification!.source,
        EntitlementSource.platformCurrent,
      );
      expect(f.commerce.lastVerification!.platform, StorePlatform.google);
      expect(f.base.engine.cancelCount, 0);
      expect(
        f.base.session.jobs.retainedRecords.every(
          (job) => !f.base.session.jobs.hasCurrentBatchAdmission(job.id),
        ),
        isTrue,
      );
    } finally {
      release.complete();
      await run;
    }
    expect(f.base.engine.videoCount, 1);
    expect(f.base.session.queue.record!.count(QueueMemberState.completed), 1);
    expect(f.base.session.queue.record!.count(QueueMemberState.waiting), 1);
    final completed = f.base.session.jobs.retainedRecords.singleWhere(
      (job) => job.state == JobState.completed,
    );
    expect(
      await f.base.session.jobs.store.file(completed.resultPath!).exists(),
      isTrue,
    );
    await f.base.session.startQueue();
    expect(f.base.engine.videoCount, 1);
    expect(f.base.engine.cancelCount, 0);
    expect(f.base.session.jobs.retainedRecords.length, 2);
    for (var i = 0; i < inputs.length; i++) {
      expect(await inputs[i].file.readAsBytes(), originalBytes[i]);
    }
    expect(f.commerce.entitlementStatus, EntitlementStatus.none);
  });

  test(
    'canceling a pending billing query never opens a batch provider',
    () async {
      await f.base.session.acquire(InputKind.files);
      final selected = f.base.session.source;
      f.verifier.barrier = Completer<void>();
      f.verifier.entered = Completer<void>();
      final pending = f.base.session.acquireMany(InputKind.files);
      await f.verifier.entered!.future;
      await f.base.session.cancelAcquisition();
      expect(f.base.session.isBusy, isTrue);
      expect(f.batch.calls, 0);
      expect(f.batch.cancels, 0);
      expect(f.base.input.cancelCount, 0);
      f.verifier.barrier!.complete();
      await pending;
      expect(f.base.session.acquisition, AcquisitionState.canceled);
      expect(
        f.base.session.message,
        'Import canceled. 1 file remains selected.',
      );
      expect(f.base.session.source, same(selected));
      expect(f.batch.calls, 0);
      expect(f.batch.cancels, 0);
      expect(f.base.session.jobs.retainedRecords, isEmpty);
    },
  );

  test('session disposal drains an idle revocation metadata write', () async {
    await f.prepareTwo();
    f.verifier.status = EntitlementStatus.revoked;
    await f.commerce.refresh();
    f.base.session.dispose();
    await f.base.session.disposalComplete;
    expect((await f.base.session.queue.store.load())!.stopAfterCurrent, isTrue);
    expect(f.base.engine.videoCount, 0);
    expect(f.base.session.jobs.retainedRecords.length, 2);
  });

  test(
    'explicit revocation halts after current and preserves waiting work',
    () async {
      await f.prepareTwo();
      final started = Completer<void>(), release = Completer<void>();
      f.base.engine.onVideo = (input, directory, settings) async {
        started.complete();
        await release.future;
        return f.base.engine.publishVideo(input, directory, settings);
      };
      final run = f.base.session.startQueue();
      await started.future;
      f.verifier.status = EntitlementStatus.revoked;
      await f.commerce.refresh();
      expect(f.base.engine.cancelCount, 0);
      release.complete();
      await run;
      expect(f.base.engine.videoCount, 1);
      expect(f.base.session.queue.record!.count(QueueMemberState.completed), 1);
      expect(f.base.session.queue.record!.count(QueueMemberState.waiting), 1);
      await f.base.session.startQueue();
      expect(f.base.engine.videoCount, 1);
      expect(f.base.session.jobs.retainedRecords.length, 2);
    },
  );

  test('preset mutations refresh inside serialization but old catalog stays readable', () async {
    const request = JobRequest.video(
      VideoSettings(encoder: VideoEncoder.mediaCodec),
    );
    final before = f.verifier.calls;
    final saved = await f.base.session.presetStore.create('Reviewed', request);
    expect(f.verifier.calls, before + 1);
    final bytes = await f.base.session.presetStore.catalogFile.readAsBytes();
    f.verifier.status = EntitlementStatus.none;
    await expectLater(
      f.base.session.presetStore.rename(saved, 'Denied'),
      throwsA(isA<FeatureUnavailable>()),
    );
    expect(await f.base.session.presetStore.catalogFile.readAsBytes(), bytes);
    expect(
      (await f.base.session.presetStore.load()).presets.single.name,
      'Reviewed',
    );
  });

  test('one-use request/source permits reject reuse and cannot survive a new controller', () async {
    await f.base.session.acquire(InputKind.files);
    final source = f.base.session.source!.input;
    final jobs = f.base.session.jobs;
    const request = JobRequest.audio(AudioTarget.wav);
    final permit = jobs.captureAdmission(
      request,
      sourceBytes: source.bytes,
      sourceSha256: source.sha256,
      paid: true,
    );
    final record = await jobs.store.create(
      source.file,
      request,
      snapshots: JobSnapshots(
        entitlement: EntitlementSnapshot(
          evidence: EntitlementEvidence.verifiedStore,
          admittedAt: f.now.subtract(const Duration(days: 2)),
          expiresAt: f.now.subtract(const Duration(days: 1)),
        ),
      ),
    );
    jobs.rememberAdmission(record, permit);
    await jobs.initialize();
    expect(jobs.hasCurrentAdmission(record.id), isTrue);
    expect(
      () => jobs.rememberAdmission(record, permit),
      throwsA(isA<MediaFailure>()),
    );
    final restarted = JobController(
      jobs.store,
      f.base.engine,
      admitRequest: const FeaturePolicy().requireRequest,
    );
    await restarted.initialize();
    expect(restarted.hasCurrentAdmission(record.id), isFalse);
    await expectLater(
      restarted.run(record.id),
      throwsA(isA<FeatureUnavailable>()),
    );
    expect(f.base.engine.audioCount, 0);
    restarted.dispose();
  });

  test(
    'revocation invalidates pending paid permits without removing data',
    () async {
      await f.base.session.acquire(InputKind.files);
      final source = f.base.session.source!.input;
      final jobs = f.base.session.jobs;
      const request = JobRequest.video(VideoSettings());
      final permit = jobs.captureAdmission(
        request,
        sourceBytes: source.bytes,
        sourceSha256: source.sha256,
        paid: true,
      );
      final record = await jobs.store.create(source.file, request);
      jobs.invalidatePaidAdmissions();
      await expectLater(
        Future<void>(() => jobs.rememberAdmission(record, permit)),
        throwsA(isA<MediaFailure>()),
      );
      expect(await source.file.exists(), isTrue);
      expect((await jobs.store.load(record.id)).state, JobState.ready);
    },
  );

  test('sample generation refreshes once then ordinary expiry preserves active work', () async {
    var now = DateTime.now().toUtc();
    final store = AdmissionStore();
    final verifier = AdmissionVerifier(() => now);
    final commerce = CommerceController(store: store, verifier: verifier);
    final sample = await SampleFixture.create(
      features: null,
      commerce: commerce,
    );
    while (commerce.busy) {
      await Future<void>.delayed(Duration.zero);
    }
    try {
      final plan = await sample.plan();
      sample.engine.release = Completer<void>();
      await sample.session.withCompressionSample(plan, (lease) async {
        final before = verifier.calls;
        final generation = lease.generate();
        await sample.engine.started.future;
        expect(verifier.calls, before + 1);
        now = now.add(const Duration(hours: 2));
        verifier.status = EntitlementStatus.expired;
        await commerce.refresh();
        sample.engine.release!.complete();
        await generation;
        expect(lease.state, CompressionSampleState.ready);
        expect(sample.engine.cancelCount, 0);
      });
    } finally {
      await sample.dispose();
      await store.events.close();
    }
  });
}
