import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/commerce/entitlement_verifier.dart';
import 'package:video_converter/commerce/store_contract.dart';
import 'package:video_converter/jobs/job_snapshots.dart';

StorePurchaseSelection fakeSelection({
  String selectionId = 'fake-offer',
  String basePlan = 'monthly',
  String token = 'opaque-test-token',
}) => StorePurchaseSelection(
  selectionId: selectionId,
  platform: StorePlatform.google,
  productId: 'fake-pro-subscription',
  kind: StoreProductKind.subscription,
  period: basePlan == 'annual'
      ? StoreBillingPeriod.year
      : StoreBillingPeriod.month,
  basePlanId: basePlan,
  offerToken: token,
);

// Test-only identifiers are supplied by a fake catalog, never production config.
class FakeStore implements StoreGateway {
  final events = StreamController<StorePurchaseUpdate>(sync: true);
  StoreAvailability availability = StoreAvailability.available;
  PurchaseStatus next = PurchaseStatus.purchased;
  List<StorePurchaseUpdate> restored = const [];
  int purchases = 0, restores = 0, completions = 0;
  StorePurchaseSelection? lastSelection;
  List<StoreProduct>? catalogProducts;
  bool fail = false;
  Completer<void>? purchaseBarrier;
  @override
  Stream<StorePurchaseUpdate> get updates => events.stream;
  @override
  Future<StoreCatalog> loadCatalog() async {
    if (fail) throw StateError('sensitive adapter error');
    return StoreCatalog(
      availability,
      availability == StoreAvailability.available
          ? catalogProducts ??
                [
                  StoreProduct(
                    selection: fakeSelection(),
                    title: 'Fake offer',
                    localizedPrice: 'Store-provided test price',
                  ),
                ]
          : const [],
    );
  }

  @override
  Future<StorePurchaseUpdate> purchase(StorePurchaseSelection selection) async {
    purchases++;
    lastSelection = selection;
    if (purchaseBarrier != null) await purchaseBarrier!.future;
    if (fail) throw StateError('sensitive transaction credentials');
    return StorePurchaseUpdate(
      next,
      verificationEvidence: 'opaque-test-evidence',
    );
  }

  @override
  Future<StoreOwnershipQuery> queryCurrentPurchases() async =>
      StoreOwnershipQuery(availability, const []);
  @override
  Future<void> completeDelivery(StoreDeliveryCompletion completion) async {
    completions++;
  }

  @override
  Future<List<StorePurchaseUpdate>> restore() async {
    restores++;
    if (fail) throw StateError('sensitive restore error');
    return restored;
  }
}

class FakeVerifier implements EntitlementVerifier {
  EntitlementStatus current = EntitlementStatus.none;
  EntitlementStatus? purchaseVerificationStatus;
  int refreshes = 0, verifications = 0, active = 0, maximum = 0;
  bool fail = false;
  bool deliveryPending = false;
  EntitlementSource source = EntitlementSource.platformCurrent;
  StoreProductKind kind = StoreProductKind.subscription;
  Completer<void>? barrier;
  Completer<void>? refreshBarrier, refreshEntered;
  Future<EntitlementVerification> result([
    EntitlementStatus? purchaseStatus,
  ]) async {
    active++;
    if (active > maximum) maximum = active;
    try {
      if (barrier != null) await barrier!.future;
      if (fail) throw StateError('sensitive verifier error');
      final status = purchaseStatus ?? current;
      return EntitlementVerification(
        status: status,
        source: status == EntitlementStatus.unavailable
            ? EntitlementSource.unavailable
            : source,
        platform: StorePlatform.google,
        kind: kind,
        checkedAt: DateTime.utc(2026, 10, 18),
        deliveryPending: deliveryPending,
      );
    } finally {
      active--;
    }
  }

  @override
  Future<EntitlementVerification> refresh() {
    refreshes++;
    final hold = refreshBarrier;
    if (hold != null) {
      refreshEntered?.complete();
      return hold.future.then((_) => result());
    }
    return result();
  }

  @override
  Future<EntitlementVerification> verify(StorePurchaseUpdate update) {
    verifications++;
    return result(purchaseVerificationStatus);
  }
}

Future<void> drain() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeStore store;
  late FakeVerifier verifier;
  late CommerceController commerce;
  setUp(() {
    store = FakeStore();
    verifier = FakeVerifier();
    commerce = CommerceController(store: store, verifier: verifier);
  });
  tearDown(() async {
    commerce.dispose();
    await store.events.close();
  });

  test(
    'passive empty ownership refresh does not invent a failed purchase',
    () async {
      await commerce.initialize();
      store.events.add(const StorePurchaseUpdate(PurchaseStatus.unavailable));
      await drain();
      expect(commerce.entitlementStatus, EntitlementStatus.none);
      expect(commerce.purchaseStatus, PurchaseStatus.idle);
      expect(store.purchases, 0);
      expect(store.restores, 0);
    },
  );

  for (final prior in [
    PurchaseStatus.pending,
    PurchaseStatus.canceled,
    PurchaseStatus.failed,
    PurchaseStatus.unavailable,
  ]) {
    test(
      'passive ownership observation preserves real $prior checkout status',
      () async {
        await commerce.initialize();
        store.next = prior;
        await commerce.purchase('fake-offer');
        expect(commerce.purchaseStatus, prior);
        store.events.add(const StorePurchaseUpdate(PurchaseStatus.unavailable));
        await drain();
        expect(commerce.entitlementStatus, EntitlementStatus.none);
        expect(commerce.purchaseStatus, prior);
        expect(store.purchases, 1);
        expect(store.restores, 0);
      },
    );
  }

  test(
    'passive failed ownership query still invalidates active access',
    () async {
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      verifier.fail = true;
      store.events.add(const StorePurchaseUpdate(PurchaseStatus.unavailable));
      await drain();
      expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
      expect(commerce.lastVerification!.status, EntitlementStatus.active);
      expect(store.purchases, 0);
      expect(store.restores, 0);
    },
  );

  test(
    'default adapters are explicitly unconfigured and cannot grant Pro',
    () async {
      final unconfigured = CommerceController();
      await unconfigured.initialize();
      expect(unconfigured.catalog.availability, StoreAvailability.unconfigured);
      expect(unconfigured.catalog.products, isEmpty);
      expect(unconfigured.entitlementStatus, EntitlementStatus.unavailable);
      await unconfigured.purchase('anything');
      await unconfigured.restore();
      expect(unconfigured.purchaseStatus, PurchaseStatus.unavailable);
      expect(unconfigured.lastVerification, isNull);
      unconfigured.dispose();
    },
  );

  test('initialize only queries and verifies; purchase is an explicit catalog-bound command', () async {
    await commerce.initialize();
    expect(store.purchases, 0);
    expect(store.restores, 0);
    expect(verifier.refreshes, 1);
    await commerce.purchase('unknown-offer');
    expect(store.purchases, 0);
    verifier.current = EntitlementStatus.active;
    await commerce.purchase('fake-offer');
    expect(store.purchases, 1);
    expect(commerce.purchaseStatus, PurchaseStatus.purchased);
    expect(commerce.entitlementStatus, EntitlementStatus.active);
    expect(verifier.verifications, 1);
  });

  test('purchase observation alone never grants an entitlement', () async {
    await commerce.initialize();
    verifier.fail = true;
    store.events.add(const StorePurchaseUpdate(PurchaseStatus.purchased));
    await drain();
    expect(commerce.purchaseStatus, PurchaseStatus.purchased);
    expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
    expect(commerce.lastVerification!.status, EntitlementStatus.none);
  });

  test('pending purchase prevents another purchase and resolves via a verified store update', () async {
    await commerce.initialize();
    store.next = PurchaseStatus.pending;
    await commerce.purchase('fake-offer');
    await commerce.purchase('fake-offer');
    expect(store.purchases, 1);
    expect(commerce.entitlementStatus, EntitlementStatus.none);
    expect(verifier.verifications, 0);
    verifier.current = EntitlementStatus.active;
    store.events.add(const StorePurchaseUpdate(PurchaseStatus.purchased));
    await drain();
    expect(commerce.purchaseStatus, PurchaseStatus.purchased);
    expect(commerce.entitlementStatus, EntitlementStatus.active);
    expect(store.purchases, 1);
  });

  test('pending canceled and failed attempts retain existing independently verified state', () async {
    verifier.current = EntitlementStatus.active;
    await commerce.initialize();
    for (final status in [
      PurchaseStatus.pending,
      PurchaseStatus.canceled,
      PurchaseStatus.failed,
    ]) {
      store.events.add(StorePurchaseUpdate(status));
      await drain();
      expect(commerce.purchaseStatus, status);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
    }
    expect(verifier.verifications, 0);
  });

  test(
    'restore requires explicit action and a fresh current verification',
    () async {
      await commerce.initialize();
      store.restored = const [StorePurchaseUpdate(PurchaseStatus.restored)];
      verifier.current = EntitlementStatus.active;
      await commerce.restore();
      expect(store.restores, 1);
      expect(commerce.purchaseStatus, PurchaseStatus.restored);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
      expect(verifier.verifications, 1);
      expect(store.purchases, 0);
    },
  );

  test(
    'failed restore reconciles access once without retrying store sync',
    () async {
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      store.fail = true;
      await commerce.restore();
      expect(commerce.restoreFailed, isTrue);
      expect(commerce.purchaseStatus, PurchaseStatus.failed);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
      expect(verifier.refreshes, 2);
      expect(store.restores, 1);
      expect(store.purchases, 0);

      verifier.fail = true;
      await commerce.refresh();
      expect(commerce.restoreFailed, isTrue);
      expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
      verifier.fail = false;
      await commerce.refresh();
      expect(commerce.restoreFailed, isFalse);
      expect(commerce.purchaseStatus, PurchaseStatus.idle);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
      expect(store.restores, 1);
      expect(store.purchases, 0);

      store.fail = false;
      await commerce.restore();
      expect(commerce.restoreFailed, isFalse);
      expect(commerce.purchaseStatus, PurchaseStatus.restored);
      expect(store.restores, 2);
      expect(store.purchases, 0);
    },
  );

  test('failed restore cannot retain access after current ownership becomes unavailable', () async {
    verifier.current = EntitlementStatus.active;
    await commerce.initialize();
    store.fail = true;
    verifier.fail = true;
    await commerce.restore();
    expect(commerce.restoreFailed, isTrue);
    expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
    expect(await commerce.refreshForAdmission(), isFalse);
    expect(store.restores, 1);
    expect(store.purchases, 0);
  });

  test('unfinished verified delivery blocks checkout without withholding verified access', () async {
    verifier.current = EntitlementStatus.active;
    verifier.deliveryPending = true;
    await commerce.initialize();
    expect(commerce.deliveryPending, isTrue);
    expect(await commerce.refreshForAdmission(), isTrue);
    await commerce.purchase('fake-offer');
    expect(commerce.purchaseBlock, CommercePurchaseBlock.deliveryPending);
    expect(store.purchases, 0);
    expect(commerce.entitlementStatus, EntitlementStatus.active);

    verifier.deliveryPending = false;
    await commerce.refresh();
    expect(commerce.deliveryPending, isFalse);
    expect(commerce.purchaseBlock, isNull);
    expect(store.purchases, 0);
    expect(store.restores, 0);
  });

  test('empty restore refreshes instead of treating missing events as proof of no entitlement', () async {
    verifier.current = EntitlementStatus.active;
    await commerce.initialize();
    await commerce.restore();
    expect(verifier.refreshes, 2);
    expect(commerce.entitlementStatus, EntitlementStatus.active);
  });

  test(
    'refund revocation expiry and replay use canonical verifier status',
    () async {
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      for (final status in [
        EntitlementStatus.refunded,
        EntitlementStatus.revoked,
        EntitlementStatus.expired,
      ]) {
        verifier.current = status;
        store.events.add(const StorePurchaseUpdate(PurchaseStatus.revoked));
        await drain();
        expect(commerce.entitlementStatus, status);
        // A replayed historical purchase must still ask for current state.
        store.events.add(const StorePurchaseUpdate(PurchaseStatus.purchased));
        await drain();
        expect(commerce.entitlementStatus, status);
      }
      expect(store.purchases, 0);
      expect(verifier.verifications, 6);
    },
  );

  test(
    'outage retains historical evidence without granting offline access',
    () async {
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      final history = commerce.lastVerification;
      verifier.fail = true;
      await commerce.refresh();
      expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
      expect(commerce.lastVerification, same(history));
      store.events.addError(StateError('sensitive store exception'));
      await drain();
      expect(commerce.purchaseStatus, PurchaseStatus.unavailable);
      expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
    },
  );

  test(
    'adapter purchase and catalog failures have typed recoverable states',
    () async {
      await commerce.initialize();
      store.fail = true;
      await commerce.purchase('fake-offer');
      expect(commerce.purchaseStatus, PurchaseStatus.failed);
      expect(commerce.busy, isFalse);
      await commerce.initialize();
      expect(commerce.catalog.availability, StoreAvailability.unavailable);
      expect(commerce.entitlementStatus, EntitlementStatus.none);
      store.fail = false;
      await commerce.initialize();
      expect(commerce.catalog.availability, StoreAvailability.available);
    },
  );

  for (final kind in StoreProductKind.values) {
    test('catalog failure still reconciles current $kind ownership', () async {
      verifier.current = EntitlementStatus.active;
      verifier.kind = kind;
      await commerce.initialize();
      expect(verifier.refreshes, 1);

      store.fail = true;
      await commerce.initialize();
      expect(commerce.catalog.availability, StoreAvailability.unavailable);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
      expect(commerce.lastVerification?.kind, kind);
      expect(verifier.refreshes, 2);
      await commerce.purchase('fake-offer');
      expect(store.purchases, 0);

      // Current absence replaces old active proof even while offers still fail.
      verifier.current = EntitlementStatus.none;
      await commerce.initialize();
      expect(commerce.entitlementStatus, EntitlementStatus.none);
      expect(commerce.lastVerification?.status, EntitlementStatus.none);
      expect(verifier.refreshes, 3);

      store.fail = false;
      store.availability = StoreAvailability.unconfigured;
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      expect(commerce.catalog.availability, StoreAvailability.unconfigured);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
      expect(verifier.refreshes, 4);
      await commerce.purchase('fake-offer');
      expect(store.purchases, 0);

      // Independent ownership failure cannot reuse the previous active proof.
      verifier.fail = true;
      await commerce.initialize();
      expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
      expect(verifier.refreshes, 5);
    });
  }

  test('concurrent commands do not make duplicate purchases or parallel verification', () async {
    await commerce.initialize();
    store.purchaseBarrier = Completer<void>();
    final purchase = commerce.purchase('fake-offer');
    await drain();
    expect(commerce.busy, isTrue);
    await commerce.purchase('fake-offer');
    await commerce.restore();
    verifier.current = EntitlementStatus.active;
    store.events.add(const StorePurchaseUpdate(PurchaseStatus.restored));
    store.purchaseBarrier!.complete();
    await purchase;
    await drain();
    expect(store.purchases, 1);
    expect(store.restores, 0);
    expect(verifier.maximum, 1);
    expect(commerce.busy, isFalse);
  });

  test('commerce state cannot change free result access or closed Pro policy and old snapshots', () async {
    const policy = FeaturePolicy();
    final snapshot = EntitlementSnapshot(
      evidence: EntitlementEvidence.free,
      admittedAt: DateTime.utc(2026, 10, 17),
    );
    final before = snapshot.toJson();
    verifier.current = EntitlementStatus.active;
    await commerce.initialize();
    expect(policy.allows(AppFeature.batch), isFalse);
    expect(policy.allows(AppFeature.savedPresets), isFalse);
    for (final status in EntitlementStatus.values.where(
      (value) => value != EntitlementStatus.unknown,
    )) {
      verifier.current = status;
      await commerce.refresh();
      expect(policy.allows(AppFeature.resultAccess), isTrue);
      expect(policy.allows(AppFeature.convert), isTrue);
      expect(policy.allows(AppFeature.batch), isFalse);
    }
    expect(snapshot.toJson(), before);
  });

  test(
    'disposed observer ignores late verification and store commands',
    () async {
      await commerce.initialize();
      var notifications = 0;
      commerce.addListener(() => notifications++);
      verifier.barrier = Completer<void>();
      verifier.current = EntitlementStatus.active;
      store.events.add(const StorePurchaseUpdate(PurchaseStatus.restored));
      await drain();
      commerce.dispose();
      final before = notifications;
      verifier.barrier!.complete();
      await drain();
      await commerce.purchase('fake-offer');
      await commerce.restore();
      expect(store.purchases, 0);
      expect(store.restores, 0);
      expect(notifications, before);
      expect(commerce.entitlementStatus, EntitlementStatus.none);
      commerce = CommerceController();
    },
  );

  test('verification validates store expiry but does not invent lifetime or offline TTL', () {
    final now = DateTime.utc(2026, 10, 18);
    expect(
      () => EntitlementVerification(
        status: EntitlementStatus.active,
        source: EntitlementSource.platformCurrent,
        platform: StorePlatform.google,
        kind: StoreProductKind.subscription,
        checkedAt: now,
        storeExpiresAt: now,
      ),
      throwsArgumentError,
    );
    expect(
      () => EntitlementVerification(
        status: EntitlementStatus.unknown,
        source: EntitlementSource.platformCurrent,
        checkedAt: now,
      ),
      throwsArgumentError,
    );
    expect(
      EntitlementVerification(
        status: EntitlementStatus.active,
        source: EntitlementSource.platformCurrent,
        platform: StorePlatform.google,
        kind: StoreProductKind.subscription,
        checkedAt: now,
      ).storeExpiresAt,
      isNull,
    );
    expect(
      () => StoreCatalog(StoreAvailability.unavailable, [
        StoreProduct(
          selection: fakeSelection(),
          title: 'Fake',
          localizedPrice: 'Fake',
        ),
      ]),
      throwsArgumentError,
    );
  });

  test(
    'same Google product selects the exact base plan and opaque offer',
    () async {
      final monthly = fakeSelection();
      final annual = fakeSelection(
        selectionId: 'year-choice',
        basePlan: 'annual',
        token: 'year-token',
      );
      store.catalogProducts = [
        StoreProduct(
          selection: monthly,
          title: 'Month',
          localizedPrice: 'test',
        ),
        StoreProduct(selection: annual, title: 'Year', localizedPrice: 'test'),
      ];
      await commerce.initialize();
      await commerce.purchase(annual.productId);
      expect(store.purchases, 0); // A shared product ID cannot select a plan.
      await commerce.purchase('year-choice');
      expect(store.lastSelection, same(annual));
      expect(store.lastSelection!.basePlanId, 'annual');
      expect(store.lastSelection!.offerToken, 'year-token');
      expect(
        store.completions,
        0,
      ); // Account Pro is not transaction delivery proof.
    },
  );

  test(
    'failed refresh differs from successful reconciliation with no access',
    () async {
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      verifier.fail = true;
      await commerce.refresh();
      expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
      expect(commerce.lastVerification!.status, EntitlementStatus.active);
      verifier.fail = false;
      verifier.current = EntitlementStatus.none;
      await commerce.refresh();
      expect(commerce.entitlementStatus, EntitlementStatus.none);
      expect(commerce.lastVerification!.status, EntitlementStatus.none);
    },
  );

  test(
    'historical non-active observations cannot replace a current query',
    () async {
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      final prior = commerce.lastVerification;
      verifier.source = EntitlementSource.historicalObservation;
      verifier.current = EntitlementStatus.none;
      await commerce.refresh();
      expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
      expect(commerce.lastVerification, same(prior));
    },
  );

  test('Apple grace has its own actual boundary beyond transaction expiry', () {
    final now = DateTime.utc(2026, 10, 22);
    EntitlementVerification grace(DateTime until) => EntitlementVerification(
      status: EntitlementStatus.active,
      source: EntitlementSource.platformCurrent,
      platform: StorePlatform.apple,
      kind: StoreProductKind.subscription,
      checkedAt: now,
      storeExpiresAt: now.subtract(const Duration(days: 1)),
      subscriptionState: StoreSubscriptionState.inGracePeriod,
      graceExpiresAt: until,
    );
    final until = now.add(const Duration(days: 1));
    expect(grace(until).graceExpiresAt, until);
    expect(() => grace(now), throwsArgumentError);
    expect(
      () => grace(now.subtract(const Duration(seconds: 1))),
      throwsArgumentError,
    );
    expect(
      () => EntitlementVerification(
        status: EntitlementStatus.active,
        source: EntitlementSource.platformCurrent,
        platform: StorePlatform.apple,
        kind: StoreProductKind.subscription,
        checkedAt: now,
        storeExpiresAt: now.subtract(const Duration(days: 1)),
        subscriptionState: StoreSubscriptionState.subscribed,
      ),
      throwsArgumentError,
    );
  });

  test(
    'unknown Android expiry remains unknown; historical access is refused',
    () {
      final now = DateTime.utc(2026, 10, 22);
      final current = EntitlementVerification(
        status: EntitlementStatus.active,
        source: EntitlementSource.platformCurrent,
        platform: StorePlatform.google,
        kind: StoreProductKind.subscription,
        checkedAt: now,
      );
      expect(current.storeExpiresAt, isNull);
      expect(
        () => EntitlementVerification(
          status: EntitlementStatus.active,
          source: EntitlementSource.historicalObservation,
          platform: StorePlatform.google,
          kind: StoreProductKind.subscription,
          checkedAt: now,
        ),
        throwsArgumentError,
      );
      expect(
        () => EntitlementVerification(
          status: EntitlementStatus.active,
          source: EntitlementSource.platformCurrent,
          platform: StorePlatform.google,
          kind: StoreProductKind.subscription,
          checkedAt: now,
          storeExpiresAt: now.subtract(const Duration(days: 1)),
          subscriptionState: StoreSubscriptionState.inGracePeriod,
          graceExpiresAt: now.add(const Duration(days: 1)),
        ),
        throwsArgumentError,
      ); // No invented Google grace extension.
    },
  );

  test(
    'ownership error cannot masquerade as successful empty ownership',
    () async {
      final empty = StoreOwnershipQuery(StoreAvailability.available, const []);
      final failed = StoreOwnershipQuery(
        StoreAvailability.unavailable,
        const [],
      );
      expect(empty.availability, StoreAvailability.available);
      expect(failed.availability, StoreAvailability.unavailable);
      expect(
        () => StoreOwnershipQuery(StoreAvailability.unavailable, const [
          StorePurchaseUpdate(PurchaseStatus.purchased),
        ]),
        throwsArgumentError,
      );
      expect(
        () => StoreOwnershipQuery(StoreAvailability.available, const [
          StorePurchaseUpdate(PurchaseStatus.restored),
        ]),
        throwsArgumentError,
      ); // Event replay is not a native current query.
      expect(
        (await const UnconfiguredStoreGateway().queryCurrentPurchases())
            .availability,
        StoreAvailability.unconfigured,
      );
    },
  );

  test(
    'pending or wrong-platform completion is refused before the gateway',
    () async {
      final selection = fakeSelection();
      StoreDeliveryCompletion request(
        PurchaseStatus status,
        StoreCompletionAction action,
      ) => StoreDeliveryCompletion(
        update: StorePurchaseUpdate(
          status,
          transactionHandle: 'native-handle',
          verificationEvidence: 'opaque-evidence',
        ),
        product: StoreOwnedProduct(
          platform: selection.platform,
          productId: selection.productId,
          kind: selection.kind,
        ),
        action: action,
      );
      for (final status in [
        PurchaseStatus.pending,
        PurchaseStatus.canceled,
        PurchaseStatus.failed,
        PurchaseStatus.refunded,
        PurchaseStatus.revoked,
      ]) {
        expect(
          () =>
              request(status, StoreCompletionAction.acknowledgeGooglePurchase),
          throwsArgumentError,
        );
      }
      expect(
        () => request(
          PurchaseStatus.purchased,
          StoreCompletionAction.finishAppleTransaction,
        ),
        throwsArgumentError,
      );
      expect(
        () => StoreDeliveryCompletion(
          update: const StorePurchaseUpdate(PurchaseStatus.purchased),
          product: StoreOwnedProduct(
            platform: selection.platform,
            productId: selection.productId,
            kind: selection.kind,
          ),
          action: StoreCompletionAction.acknowledgeGooglePurchase,
        ),
        throwsArgumentError,
      );
      final valid = request(
        PurchaseStatus.purchased,
        StoreCompletionAction.acknowledgeGooglePurchase,
      );
      await expectLater(
        const UnconfiguredStoreGateway().completeDelivery(valid),
        throwsStateError,
      );
      expect(store.completions, 0);
    },
  );

  test(
    'lifetime completion can acknowledge but never consumes durable access',
    () {
      final lifetime = StorePurchaseSelection(
        selectionId: 'lifetime-choice',
        platform: StorePlatform.google,
        productId: 'fake-lifetime',
        kind: StoreProductKind.nonConsumable,
      );
      final request = StoreDeliveryCompletion(
        update: const StorePurchaseUpdate(
          PurchaseStatus.restored,
          transactionHandle: 'native-handle',
          verificationEvidence: 'opaque-evidence',
        ),
        product: StoreOwnedProduct(
          platform: lifetime.platform,
          productId: lifetime.productId,
          kind: lifetime.kind,
        ),
        action: StoreCompletionAction.acknowledgeGooglePurchase,
      );
      expect(request.product.kind, StoreProductKind.nonConsumable);
      expect(request.action, StoreCompletionAction.acknowledgeGooglePurchase);
      expect(
        () => StorePurchaseSelection(
          selectionId: 'bad',
          platform: StorePlatform.google,
          productId: 'fake-lifetime',
          kind: StoreProductKind.nonConsumable,
          period: StoreBillingPeriod.month,
        ),
        throwsArgumentError,
      );
      expect(
        () => StoreCatalog(StoreAvailability.available, [
          StoreProduct(
            selection: lifetime,
            title: 'one',
            localizedPrice: 'test',
          ),
          StoreProduct(
            selection: lifetime,
            title: 'duplicate',
            localizedPrice: 'test',
          ),
        ]),
        throwsArgumentError,
      );
    },
  );

  test(
    'Google lifetime buy option carries exact token into checkout',
    () async {
      final lifetime = StorePurchaseSelection(
        selectionId: 'lifetime-buy',
        platform: StorePlatform.google,
        productId: 'fake-lifetime',
        kind: StoreProductKind.nonConsumable,
        offerToken: 'actual-native-buy-option-token',
      );
      store.catalogProducts = [
        StoreProduct(
          selection: lifetime,
          title: 'Lifetime',
          localizedPrice: 'native price',
        ),
      ];
      await commerce.initialize();
      await commerce.purchase(lifetime.selectionId);
      expect(store.purchases, 1);
      expect(store.lastSelection, same(lifetime));
      expect(store.lastSelection!.offerToken, 'actual-native-buy-option-token');
      expect(
        () => StorePurchaseSelection(
          selectionId: 'invalid',
          platform: StorePlatform.google,
          productId: 'fake-lifetime',
          kind: StoreProductKind.nonConsumable,
          offerToken: '',
        ),
        throwsArgumentError,
      );
      expect(
        () => StorePurchaseSelection(
          selectionId: 'invalid',
          platform: StorePlatform.apple,
          productId: 'fake-lifetime',
          kind: StoreProductKind.nonConsumable,
          offerToken: 'not-an-Apple-parameter',
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'current lifetime prevents repeat lifetime and subscription checkout',
    () async {
      final lifetime = StorePurchaseSelection(
        selectionId: 'lifetime-buy',
        platform: StorePlatform.google,
        productId: 'fake-lifetime',
        kind: StoreProductKind.nonConsumable,
      );
      store.catalogProducts = [
        StoreProduct(
          selection: lifetime,
          title: 'Lifetime',
          localizedPrice: 'test',
        ),
        StoreProduct(
          selection: fakeSelection(),
          title: 'Monthly',
          localizedPrice: 'test',
        ),
      ];
      verifier.current = EntitlementStatus.active;
      verifier.kind = StoreProductKind.nonConsumable;
      await commerce.initialize();
      await commerce.purchase(lifetime.selectionId);
      expect(
        commerce.purchaseBlock,
        CommercePurchaseBlock.lifetimeAlreadyOwned,
      );
      await commerce.purchase('fake-offer');
      expect(
        commerce.purchaseBlock,
        CommercePurchaseBlock.lifetimeAlreadyOwned,
      );
      expect(store.purchases, 0);
      expect(store.completions, 0);
    },
  );

  test('active paid-through subscription blocks lifetime but permits native plan change', () async {
    final lifetime = StorePurchaseSelection(
      selectionId: 'lifetime-buy',
      platform: StorePlatform.google,
      productId: 'fake-lifetime',
      kind: StoreProductKind.nonConsumable,
    );
    final annual = fakeSelection(
      selectionId: 'annual-choice',
      basePlan: 'annual',
    );
    store.catalogProducts = [
      StoreProduct(
        selection: lifetime,
        title: 'Lifetime',
        localizedPrice: 'test',
      ),
      StoreProduct(selection: annual, title: 'Annual', localizedPrice: 'test'),
    ];
    // Even if auto-renew was canceled, native current entitlement stays active
    // through its paid period. This contract never treats auto-renew as access.
    verifier.current = EntitlementStatus.active;
    await commerce.initialize();
    await commerce.purchase(lifetime.selectionId);
    expect(
      commerce.purchaseBlock,
      CommercePurchaseBlock.subscriptionCoversLifetime,
    );
    expect(store.purchases, 0);
    await commerce.purchase(annual.selectionId);
    expect(commerce.purchaseBlock, isNull);
    expect(store.purchases, 1);
    expect(store.lastSelection, same(annual));
  });

  test(
    'fresh expiry clears prior subscription block and permits lifetime',
    () async {
      final lifetime = StorePurchaseSelection(
        selectionId: 'lifetime-buy',
        platform: StorePlatform.google,
        productId: 'fake-lifetime',
        kind: StoreProductKind.nonConsumable,
      );
      store.catalogProducts = [
        StoreProduct(
          selection: lifetime,
          title: 'Lifetime',
          localizedPrice: 'test',
        ),
      ];
      verifier.current = EntitlementStatus.active;
      await commerce.initialize();
      await commerce.purchase(lifetime.selectionId);
      expect(store.purchases, 0);
      verifier.current = EntitlementStatus.expired;
      await commerce.purchase(lifetime.selectionId);
      expect(store.purchases, 1);
      expect(commerce.purchaseBlock, isNull);
    },
  );

  test('unavailable reconciliation never authorizes charge using old lifetime or none', () async {
    await commerce.initialize();
    final oldNone = commerce.lastVerification;
    verifier.fail = true;
    await commerce.purchase('fake-offer');
    expect(
      commerce.purchaseBlock,
      CommercePurchaseBlock.currentStateUnavailable,
    );
    expect(commerce.lastVerification, same(oldNone));
    expect(store.purchases, 0);
    verifier.fail = false;
    verifier.current = EntitlementStatus.active;
    verifier.kind = StoreProductKind.nonConsumable;
    await commerce.refresh();
    final oldLifetime = commerce.lastVerification;
    verifier.current = EntitlementStatus.unavailable;
    await commerce.purchase('fake-offer');
    expect(
      commerce.purchaseBlock,
      CommercePurchaseBlock.currentStateUnavailable,
    );
    expect(commerce.lastVerification, same(oldLifetime));
    expect(store.purchases, 0);
  });
  test('resume during held purchase verification coalesces one fresh query without another checkout', () async {
    await commerce.initialize();
    store.purchaseBarrier = Completer<void>();
    final purchase = commerce.purchase('fake-offer');
    await drain();
    expect(store.purchases, 1);
    verifier.barrier = Completer<void>();
    store.purchaseBarrier!.complete();
    await drain();
    expect(verifier.verifications, 1);
    commerce.invalidateCurrentState();
    final resumed = commerce.refresh();
    final repeated = commerce.refresh();
    expect(identical(resumed, repeated), isTrue);
    expect(await commerce.refreshForAdmission(), isFalse);
    expect(commerce.entitlementStatus, EntitlementStatus.unknown);
    verifier.current = EntitlementStatus.active;
    verifier.barrier!.complete();
    verifier.barrier = null;
    await purchase;
    await resumed;
    expect(verifier.refreshes, 3); // initialize, pre-checkout, one resume
    expect(verifier.verifications, 1);
    expect(verifier.maximum, 1);
    expect(store.purchases, 1);
    expect(commerce.entitlementStatus, EntitlementStatus.active);
    expect(commerce.busy, isFalse);
  });

  test(
    'invalidation during a coalesced refresh requires one newer generation',
    () async {
      await commerce.initialize();
      verifier.barrier = Completer<void>();
      final first = commerce.refresh();
      await drain();
      expect(verifier.refreshes, 2);
      commerce.invalidateCurrentState();
      final resumed = commerce.refresh();
      expect(identical(first, resumed), isTrue);
      expect(identical(resumed, commerce.refresh()), isTrue);
      expect(await commerce.refreshForAdmission(), isFalse);
      verifier.current = EntitlementStatus.active;
      verifier.barrier!.complete();
      verifier.barrier = null;
      await resumed;
      expect(verifier.refreshes, 3);
      expect(verifier.maximum, 1);
      expect(store.purchases, 0);
      expect(commerce.entitlementStatus, EntitlementStatus.active);
    },
  );

  test(
    'disposing completes a busy resume waiter without a follow-up native query',
    () async {
      await commerce.initialize();
      store.purchaseBarrier = Completer<void>();
      final purchase = commerce.purchase('fake-offer');
      await drain();
      expect(store.purchases, 1);
      final resumed = commerce.refresh();
      commerce.dispose();
      await resumed.timeout(const Duration(seconds: 1));
      expect(await commerce.refreshForAdmission(), isFalse);
      store.purchaseBarrier!.complete();
      await purchase;
      expect(verifier.refreshes, 2); // no post-disposal resume query
      expect(verifier.verifications, 0);
      expect(store.purchases, 1);
      commerce = CommerceController();
    },
  );

  for (final uncertain in [
    EntitlementStatus.unknown,
    EntitlementStatus.unavailable,
  ]) {
    test(
      'purchased verification $uncertain reconciles current ownership once without another checkout',
      () async {
        await commerce.initialize();
        store.purchaseBarrier = Completer<void>();
        final purchase = commerce.purchase('fake-offer');
        await drain();
        expect(store.purchases, 1);
        verifier.purchaseVerificationStatus = uncertain;
        verifier.current = EntitlementStatus.active;
        store.purchaseBarrier!.complete();
        await purchase;
        expect(verifier.verifications, 1);
        expect(verifier.refreshes, 3); // initialize, pre-checkout, recovery
        expect(verifier.maximum, 1);
        expect(store.purchases, 1);
        expect(commerce.purchaseStatus, PurchaseStatus.purchased);
        expect(commerce.entitlementStatus, EntitlementStatus.active);
        expect(
          commerce.lastVerification!.source,
          EntitlementSource.platformCurrent,
        );
        expect(commerce.lastVerification!.status, EntitlementStatus.active);
        expect(commerce.busy, isFalse);
      },
    );
  }

  test('purchased verification and recovery unavailable stay closed with no retry loop', () async {
    await commerce.initialize();
    store.purchaseBarrier = Completer<void>();
    final purchase = commerce.purchase('fake-offer');
    await drain();
    expect(store.purchases, 1);
    expect(verifier.refreshes, 2);
    final previous = commerce.lastVerification;
    expect(previous!.status, EntitlementStatus.none);
    verifier.purchaseVerificationStatus = EntitlementStatus.unavailable;
    verifier.current = EntitlementStatus.unavailable;
    store.purchaseBarrier!.complete();
    await purchase;
    await drain();
    expect(verifier.verifications, 1);
    expect(verifier.refreshes, 3);
    expect(store.purchases, 1);
    expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
    expect(commerce.lastVerification, same(previous));
    expect(commerce.lastVerification!.status, EntitlementStatus.none);
    expect(commerce.busy, isFalse);
  });

  for (final finalStatus in [
    EntitlementStatus.active,
    EntitlementStatus.unavailable,
  ]) {
    test(
      'explicit restore with purchased updates finishes only after final $finalStatus reconciliation',
      () async {
        await commerce.initialize();
        store.restored = const [StorePurchaseUpdate(PurchaseStatus.purchased)];
        verifier.purchaseVerificationStatus = EntitlementStatus.active;
        verifier.current = finalStatus;
        verifier.refreshBarrier = Completer<void>();
        verifier.refreshEntered = Completer<void>();
        final restoring = commerce.restore();
        await verifier.refreshEntered!.future;
        expect(commerce.busy, isTrue);
        expect(commerce.purchaseStatus, PurchaseStatus.purchased);
        expect(verifier.verifications, 1);
        verifier.refreshBarrier!.complete();
        await restoring;
        expect(commerce.busy, isFalse);
        expect(commerce.purchaseStatus, PurchaseStatus.restored);
        expect(commerce.entitlementStatus, finalStatus);
        expect(store.restores, 1);
        expect(store.purchases, 0);
        expect(verifier.refreshes, 2);
        if (finalStatus == EntitlementStatus.unavailable) {
          // A successful Restore command does not turn retained proof into access.
          expect(commerce.lastVerification!.status, EntitlementStatus.active);
          expect(commerce.entitlementStatus, isNot(EntitlementStatus.active));
        }
      },
    );
  }
}
