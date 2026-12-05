import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_configuration.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/commerce/entitlement_verifier.dart';
import 'package:video_converter/commerce/store_contract.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';

import 'commerce_admission_test.dart' show AdmissionStore, AdmissionVerifier;
import 'support/session_fixture.dart';

const productionMobile = CommerceConfiguration(
  platform: TargetPlatform.android,
  billingEnabled: true,
  releaseMode: true,
  web: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Release default opt-in remains false; configuration never grants Pro',
    () {
      const closed = CommerceConfiguration(
        platform: TargetPlatform.android,
        billingEnabled: false,
        releaseMode: true,
        web: false,
      );
      expect(closed.nativeStoreEnabled, isFalse);
      expect(closed.permitsVerifiedStoreAccess, isFalse);
      final policy = FeaturePolicy(
        configuration: closed,
        internalProEnabled: true,
        currentVerifiedPro: () => true,
      );
      expect(policy.internalPreviewAllowed, isFalse);
      expect(policy.requiresStoreRefresh, isFalse);
      for (final feature in FeaturePolicy.proFeatures) {
        expect(policy.allows(feature), isFalse);
      }
      expect(policy.allows(AppFeature.convert), isTrue);
      expect(policy.allows(AppFeature.resultAccess), isTrue);
    },
  );

  for (final platform in TargetPlatform.values) {
    test(
      'explicit Release native configuration supports only mobile: $platform',
      () {
        final configuration = CommerceConfiguration(
          platform: platform,
          billingEnabled: true,
          releaseMode: true,
          web: false,
        );
        final mobile =
            platform == TargetPlatform.android ||
            platform == TargetPlatform.iOS;
        expect(configuration.nativeStoreEnabled, mobile);
        expect(configuration.permitsVerifiedStoreAccess, mobile);
        expect(
          FeaturePolicy(
            configuration: configuration,
            currentVerifiedPro: () => true,
          ).allows(AppFeature.batch),
          mobile,
        );
      },
    );
  }

  test('web refuses native billing even with a mobile target and opt-in', () {
    const configuration = CommerceConfiguration(
      platform: TargetPlatform.iOS,
      billingEnabled: true,
      releaseMode: true,
      web: true,
    );
    expect(configuration.nativeStoreEnabled, isFalse);
    expect(configuration.permitsVerifiedStoreAccess, isFalse);
  });

  test('configured Release requires current proof and never internal Pro', () {
    var current = false;
    final policy = FeaturePolicy(
      configuration: productionMobile,
      internalProEnabled: true,
      currentVerifiedPro: () => current,
    );
    expect(policy.internalPreviewAllowed, isFalse);
    expect(policy.requiresStoreRefresh, isTrue);
    expect(policy.allows(AppFeature.wav), isFalse);
    current = true;
    expect(policy.allows(AppFeature.wav), isTrue);
    current = false;
    expect(policy.allows(AppFeature.wav), isFalse);
  });

  test(
    'unconfigured Release session cannot use internal Pro or a true callback',
    () async {
      final fixture = await SessionFixture.create(
        features: FeaturePolicy(
          configuration: const CommerceConfiguration(
            platform: TargetPlatform.android,
            billingEnabled: false,
            releaseMode: true,
            web: false,
          ),
          internalProEnabled: true,
          currentVerifiedPro: () => true,
        ),
      );
      try {
        await fixture.session.acquire(InputKind.files);
        await fixture.session.convertVideo(
          ConversionPlan.fromRequest(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            encoder: VideoEncoder.mediaCodec,
            request: const JobRequest.video(
              VideoSettings(
                encoder: VideoEncoder.mediaCodec,
                advancedControls: true,
              ),
            ),
          ),
        );
        expect(fixture.engine.videoCount, 0);
        expect(fixture.session.jobs.retainedRecords, isEmpty);
      } finally {
        await fixture.dispose();
      }
    },
  );

  group(
    'configured Release policy through the real session admission path',
    () {
      final now = DateTime.utc(2026, 10, 23);
      late AdmissionStore store;
      late AdmissionVerifier verifier;
      late CommerceController commerce;
      late SessionFixture fixture;
      setUp(() async {
        store = AdmissionStore();
        verifier = AdmissionVerifier(() => now)
          ..platform = StorePlatform.google
          ..expiry = null;
        commerce = CommerceController(store: store, verifier: verifier);
        fixture = await SessionFixture.create(
          commerce: commerce,
          clock: () => now,
          features: FeaturePolicy(
            configuration: productionMobile,
            internalProEnabled: true,
            currentVerifiedPro: () =>
                commerce.entitlementStatus == EntitlementStatus.active,
          ),
        );
        await fixture.session.acquire(InputKind.files);
      });
      tearDown(() async {
        await fixture.dispose();
        await store.events.close();
      });
      Future<ConversionPlan> paid() async => ConversionPlan.fromRequest(
        source: fixture.session.source!,
        capabilities: await fixture.engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
        request: const JobRequest.video(
          VideoSettings(
            encoder: VideoEncoder.mediaCodec,
            advancedControls: true,
          ),
        ),
      );

      test(
        'fresh verified ownership admits one paid job with verified snapshot',
        () async {
          final before = verifier.calls;
          await fixture.session.convertVideo(await paid());
          expect(verifier.calls, before + 1);
          expect(fixture.engine.videoCount, 1);
          final job = fixture.session.jobs.retainedRecords.single;
          expect(job.state, JobState.completed);
          expect(
            job.snapshots!.entitlement!.evidence,
            EntitlementEvidence.verifiedStore,
          );
          expect(commerce.lastVerification!.platform, StorePlatform.google);
          expect(commerce.lastVerification!.storeExpiresAt, isNull);
          expect(job.snapshots!.entitlement!.expiresAt, isNull);
        },
      );

      for (final status in [
        EntitlementStatus.none,
        EntitlementStatus.expired,
        EntitlementStatus.unavailable,
      ]) {
        test(
          '$status refuses paid admission despite internal Pro request',
          () async {
            verifier.status = status;
            store.events.add(const StorePurchaseUpdate(PurchaseStatus.pending));
            await Future<void>.delayed(Duration.zero);
            await fixture.session.convertVideo(await paid());
            expect(fixture.engine.videoCount, 0);
            expect(fixture.session.jobs.retainedRecords, isEmpty);
          },
        );
      }

      test(
        'pending current query cannot start work or use an old active result',
        () async {
          await commerce.refresh();
          expect(commerce.entitlementStatus, EntitlementStatus.active);
          verifier.barrier = Completer<void>();
          verifier.entered = Completer<void>();
          final pending = commerce.refreshForAdmission();
          await verifier.entered!.future;
          try {
            await fixture.session.convertVideo(await paid());
            expect(fixture.engine.videoCount, 0);
            expect(fixture.session.jobs.retainedRecords, isEmpty);
          } finally {
            verifier.barrier!.complete();
            await pending;
          }
        },
      );

      test('current query outage refuses Pro while free conversion remains available', () async {
        verifier.fail = true;
        await fixture.session.convertVideo(await paid());
        expect(fixture.engine.videoCount, 0);
        final before = verifier.calls;
        await fixture.session.convertVideo(
          ConversionPlan.mp4(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            encoder: VideoEncoder.mediaCodec,
          ),
        );
        expect(fixture.engine.videoCount, 1);
        expect(verifier.calls, before);
      });
    },
  );
}
