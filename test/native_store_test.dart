import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/commerce/entitlement_verifier.dart';
import 'package:video_converter/commerce/native_store.dart';
import 'package:video_converter/commerce/store_contract.dart';
import 'package:video_converter/features/commerce/pro_page.dart';
import 'package:video_converter/l10n/app_strings.dart';

import 'commerce_controller_test.dart' show FakeStore, FakeVerifier;

const channel = MethodChannel('test/native-commerce');
Map<String, Object?> offer({bool lifetime = false}) => {
  'selectionId': lifetime ? 'lifetime' : 'month',
  'platform': 'google',
  'productId': lifetime ? 'clipsail_pro_lifetime' : 'clipsail_pro',
  'kind': lifetime ? 'nonConsumable' : 'subscription',
  'period': lifetime ? null : 'month',
  'basePlanId': lifetime ? null : 'monthly',
  'offerToken': lifetime ? 'native-buy-option' : 'native-month-offer',
  'title': lifetime ? 'Pro lifetime' : 'Pro monthly',
  'localizedPrice': lifetime ? '₹1,499' : '₹99',
};
Map<String, Object?> reconciliation({
  String status = 'active',
  String source = 'platformCurrent',
  String kind = 'nonConsumable',
  List<Object?> deliveries = const [],
}) => {
  'entitlement': {
    'status': status,
    'source': source,
    'platform': 'google',
    'kind': status == 'active' ? kind : null,
    'checkedAtMs': DateTime.utc(2026, 10, 22).millisecondsSinceEpoch,
  },
  'deliveries': deliveries,
};
Map<String, Object?> delivery() => {
  'update': {
    'status': 'purchased',
    'transactionHandle': 'native-handle',
    'verificationEvidence': 'native-verified-evidence',
  },
  // Current Google ownership deliberately has no base plan or offer token.
  'product': {
    'platform': 'google',
    'productId': 'clipsail_pro_lifetime',
    'kind': 'nonConsumable',
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late NativeStoreGateway store;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) handler;
  setUp(() {
    calls = [];
    handler = (call) async => switch (call.method) {
      'loadCatalog' => {
        'availability': 'available',
        'products': [offer(), offer(lifetime: true)],
      },
      'refreshEntitlement' ||
      'verifyPurchase' => reconciliation(status: 'none'),
      'purchase' => {'status': 'purchasing'},
      'completeDelivery' || 'manageSubscriptions' => null,
      'restore' => [],
      _ => throw MissingPluginException(),
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return handler(call);
    });
    store = NativeStoreGateway(
      platform: StorePlatform.google,
      methods: channel,
      events: const Stream.empty(),
    );
  });
  tearDown(() {
    store.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('billing needs explicit build opt-in; no default store calls', () {
    expect(createNativeCommerce(), isNull);
    expect(calls, isEmpty);
  });

  testWidgets(
    'iOS Pro opens Apple EULA and privacy without starting checkout',
    (tester) async {
      const media = MethodChannel('video_converter/media_platform');
      final opened = <String>[];
      messenger.setMockMethodCallHandler(media, (call) async {
        expect(call.method, 'openProjectLink');
        opened.add((call.arguments as Map)['url'] as String);
        return opened.length == 1;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(media, null));
      final commerce = CommerceController(
        store: store,
        verifier: NativeEntitlementVerifier(store),
      );
      try {
        await commerce.initialize();
        await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
        for (final label in ['Terms', 'Privacy']) {
          final link = find.text(label);
          await tester.scrollUntilVisible(link, 200);
          await tester.pumpAndSettle();
          await tester.tap(link);
          await tester.pumpAndSettle();
        }
        expect(opened, [
          'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/',
          'https://clipsail.app/privacy',
        ]);
        expect(find.text('Could not open the link.'), findsOneWidget);
        expect(find.text(opened.last), findsOneWidget);
        expect(calls.where((call) => call.method == 'purchase'), isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox());
        commerce.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final kind in StoreProductKind.values) {
    testWidgets(
      'fresh verified $kind ownership shows Pro available without checkout',
      (tester) async {
        final fakeStore = FakeStore();
        final verifier = FakeVerifier()
          ..current = EntitlementStatus.active
          ..kind = kind;
        final commerce = CommerceController(
          store: fakeStore,
          verifier: verifier,
        );
        try {
          await tester.runAsync(commerce.initialize);
          expect(commerce.purchaseStatus, PurchaseStatus.idle);
          expect(commerce.entitlementStatus, EntitlementStatus.active);
          await tester.pumpWidget(
            MaterialApp(home: ProPage(commerce: commerce)),
          );
          expect(
            find.text(
              'Pro is available. Return to your task and choose Start when ready.',
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('pro-current-entitlement')),
            findsOneWidget,
          );
          expect(
            find.text('Choose a plan. Your store will confirm the purchase.'),
            findsNothing,
          );
          expect(fakeStore.purchases, 0);
          expect(fakeStore.restores, 0);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() async {
            commerce.dispose();
            await fakeStore.events.close();
          });
        }
      },
    );
  }

  for (final outcome in <PurchaseStatus, String>{
    PurchaseStatus.pending: 'Waiting for the store. No conversion will start automatically. Restore purchases to check a purchase whose outcome is uncertain.',
    PurchaseStatus.failed: 'The store could not complete this action. Check your purchases with Restore or Manage subscriptions.',
    PurchaseStatus.canceled:
        'Purchase canceled. Your task and results are kept.',
    PurchaseStatus.restored: 'Purchases checked. Pro is available. Return to your task and choose Start when ready.',
  }.entries) {
    testWidgets(
      'active ownership keeps the explicit ${outcome.key} outcome visible',
      (tester) async {
        final fakeStore = FakeStore()..next = outcome.key;
        final verifier = FakeVerifier()..current = EntitlementStatus.active;
        final commerce = CommerceController(
          store: fakeStore,
          verifier: verifier,
        );
        try {
          await tester.runAsync(commerce.initialize);
          if (outcome.key == PurchaseStatus.restored) {
            fakeStore.restored = const [
              StorePurchaseUpdate(PurchaseStatus.restored),
            ];
            await tester.runAsync(commerce.restore);
          } else {
            await tester.runAsync(() => commerce.purchase('fake-offer'));
          }
          expect(commerce.entitlementStatus, EntitlementStatus.active);
          expect(commerce.purchaseStatus, outcome.key);
          await tester.pumpWidget(
            MaterialApp(home: ProPage(commerce: commerce)),
          );
          expect(find.text(outcome.value), findsOneWidget);
          expect(
            find.text('Choose a plan. Your store will confirm the purchase.'),
            findsNothing,
          );
          expect(
            fakeStore.purchases,
            outcome.key == PurchaseStatus.restored ? 0 : 1,
          );
          expect(
            fakeStore.restores,
            outcome.key == PurchaseStatus.restored ? 1 : 0,
          );
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() async {
            commerce.dispose();
            await fakeStore.events.close();
          });
        }
      },
    );
  }

  testWidgets(
    'initial healthy empty foreground query shows plan choice, not checkout failure',
    (tester) async {
      final fakeStore = FakeStore();
      final verifier = FakeVerifier();
      final commerce = CommerceController(store: fakeStore, verifier: verifier);
      try {
        await tester.runAsync(commerce.initialize);
        await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
        expect(
          find.text('Choose a plan. Your store will confirm the purchase.'),
          findsOneWidget,
        );
        await tester.runAsync(() async {
          fakeStore.events.add(
            const StorePurchaseUpdate(PurchaseStatus.unavailable),
          );
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pump();
        expect(commerce.entitlementStatus, EntitlementStatus.none);
        expect(
          find.text('Choose a plan. Your store will confirm the purchase.'),
          findsOneWidget,
        );
        expect(
          find.text(
            'The store could not complete this action. Check your purchases with Restore or Manage subscriptions.',
          ),
          findsNothing,
        );
        expect(fakeStore.purchases, 0);
        expect(fakeStore.restores, 0);
        verifier.fail = true;
        await tester.runAsync(() async {
          fakeStore.events.add(
            const StorePurchaseUpdate(PurchaseStatus.unavailable),
          );
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pump();
        expect(commerce.entitlementStatus, EntitlementStatus.unavailable);
        expect(
          find.text(
            'Current Pro access could not be confirmed. Your free tools and results remain available.',
          ),
          findsOneWidget,
        );
        expect(
          find.text('Choose a plan. Your store will confirm the purchase.'),
          findsNothing,
        );
        verifier.fail = false;
        await tester.runAsync(() async {
          fakeStore.events.add(
            const StorePurchaseUpdate(PurchaseStatus.unavailable),
          );
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pump();
        expect(
          find.text('Choose a plan. Your store will confirm the purchase.'),
          findsOneWidget,
        );
        expect(fakeStore.purchases, 0);
        expect(fakeStore.restores, 0);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          commerce.dispose();
          await fakeStore.events.close();
        });
      }
    },
  );

  test(
    'catalog and checkout preserve exact localized price and offer token',
    () async {
      final catalog = await store.loadCatalog();
      expect(catalog.products.first.localizedPrice, '₹99');
      expect(catalog.products.last.localizedPrice, '₹1,499');
      await store.purchase(catalog.products.last.selection);
      expect((calls.last.arguments as Map)['offerToken'], 'native-buy-option');
      final actual = catalog.products.last.selection;
      final forged = StorePurchaseSelection(
        selectionId: actual.selectionId,
        platform: actual.platform,
        productId: actual.productId,
        kind: actual.kind,
        offerToken: 'different-token',
      );
      final before = calls.length;
      await expectLater(store.purchase(forged), throwsStateError);
      expect(calls.length, before);
    },
  );

  test(
    'unknown, mismatched and duplicate native offer identities fail closed',
    () async {
      final badRows = [
        {...offer(), 'productId': 'other-app-pro'},
        {...offer(), 'basePlanId': 'annual'},
        {...offer(), 'platform': 'apple'},
        {...offer(), 'localizedPrice': ''},
      ];
      for (final bad in badRows) {
        handler = (_) async => {
          'availability': 'available',
          'products': [bad],
        };
        await expectLater(store.loadCatalog(), throwsA(anything));
      }
      handler = (_) async => {
        'availability': 'available',
        'products': [offer(), offer()],
      };
      await expectLater(store.loadCatalog(), throwsArgumentError);
      expect(calls.every((c) => c.method == 'loadCatalog'), isTrue);
    },
  );

  test(
    'verified native delivery completes by product independently of offer',
    () async {
      handler = (call) async => call.method == 'completeDelivery'
          ? null
          : reconciliation(deliveries: [delivery()]);
      final result = await store.reconcile();
      expect(result.status, EntitlementStatus.active);
      final completion =
          calls.singleWhere((c) => c.method == 'completeDelivery').arguments
              as Map;
      expect(
        (completion['product'] as Map)['productId'],
        'clipsail_pro_lifetime',
      );
      expect(completion.containsKey('selection'), isFalse);
      expect(completion['action'], 'acknowledgeGooglePurchase');
      expect(store.deliveryPending, isFalse);
    },
  );

  test(
    'failed completion remains pending and retries without another checkout',
    () async {
      var fail = true;
      handler = (call) async {
        if (call.method == 'completeDelivery') {
          if (fail) {
            throw PlatformException(
              code: 'offline',
              message: 'private native receipt',
            );
          }
          return null;
        }
        return reconciliation(deliveries: [delivery()]);
      };
      final pending = await store.reconcile();
      expect(pending.status, EntitlementStatus.active);
      expect(pending.deliveryPending, isTrue);
      expect(store.deliveryPending, isTrue);
      fail = false;
      expect((await store.reconcile()).deliveryPending, isFalse);
      expect(store.deliveryPending, isFalse);
      expect(calls.where((c) => c.method == 'completeDelivery'), hasLength(2));
      expect(calls.where((c) => c.method == 'purchase'), isEmpty);
    },
  );

  testWidgets(
    'pending native completion is visible and Check retries without another purchase',
    (tester) async {
      var failCompletion = true;
      handler = (call) async {
        if (call.method == 'loadCatalog') {
          return {
            'availability': 'available',
            'products': [offer(), offer(lifetime: true)],
          };
        }
        if (call.method == 'completeDelivery') {
          if (failCompletion) {
            throw PlatformException(
              code: 'offline',
              message: 'private receipt must stay hidden',
            );
          }
          return null;
        }
        return reconciliation(deliveries: [delivery()]);
      };
      final commerce = CommerceController(
        store: store,
        verifier: NativeEntitlementVerifier(store),
      );
      try {
        await tester.runAsync(commerce.initialize);
        await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
        expect(commerce.entitlementStatus, EntitlementStatus.active);
        expect(commerce.deliveryPending, isTrue);
        expect(
          find.text(
            'Pro access is verified, but purchase completion could not be confirmed. Check purchase status before buying again.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('private receipt'), findsNothing);
        expect(
          find.text(
            'Pro is available. Return to your task and choose Start when ready.',
          ),
          findsNothing,
        );
        failCompletion = false;
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('pro-check-purchases')),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('pro-check-purchases')));
        await tester.runAsync(() async {
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pumpAndSettle();
        expect(commerce.deliveryPending, isFalse);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('pro-purchase-status')),
          -150,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.text(
            'Pro is available. Return to your task and choose Start when ready.',
          ),
          findsOneWidget,
        );
        expect(
          calls.where((c) => c.method == 'completeDelivery'),
          hasLength(2),
        );
        expect(
          calls.where((c) => c.method == 'purchase' || c.method == 'restore'),
          isEmpty,
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        commerce.dispose();
      }
    },
  );

  testWidgets(
    'failed Restore explains recovery and retains fresh verified Pro',
    (tester) async {
      final fakeStore = FakeStore();
      final verifier = FakeVerifier()..current = EntitlementStatus.active;
      final commerce = CommerceController(store: fakeStore, verifier: verifier);
      try {
        await tester.runAsync(commerce.initialize);
        fakeStore.fail = true;
        await tester.runAsync(commerce.restore);
        await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
        expect(
          find.text(
            'Restore could not complete. Your current Pro access is verified. Check purchase status, or finish any store sign-in and try Restore purchases again.',
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('pro-current-entitlement')),
          findsOneWidget,
        );
        expect(fakeStore.restores, 1);
        expect(fakeStore.purchases, 0);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('pro-check-purchases')),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const ValueKey('pro-check-purchases')));
        await tester.runAsync(() async {
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('pro-purchase-status')),
          -150,
          scrollable: find.byType(Scrollable).first,
        );
        expect(commerce.restoreFailed, isFalse);
        expect(commerce.purchaseStatus, PurchaseStatus.idle);
        expect(
          find.text(
            'Pro is available. Return to your task and choose Start when ready.',
          ),
          findsOneWidget,
        );
        expect(fakeStore.restores, 1);
        expect(fakeStore.purchases, 0);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          commerce.dispose();
          await fakeStore.events.close();
        });
      }
    },
  );

  test(
    'validate the entire delivery list before any finish or acknowledgement',
    () async {
      handler = (_) async => reconciliation(
        deliveries: [
          delivery(),
          {
            ...delivery(),
            'product': {
              'platform': 'google',
              'productId': 'unknown',
              'kind': 'nonConsumable',
            },
          },
        ],
      );
      await expectLater(store.reconcile(), throwsFormatException);
      expect(calls.where((c) => c.method == 'completeDelivery'), isEmpty);
      handler = (_) async => reconciliation(source: 'historicalObservation');
      await expectLater(store.reconcile(), throwsArgumentError);
      handler = (_) async =>
          reconciliation(status: 'none', deliveries: [delivery()]);
      await expectLater(store.reconcile(), throwsFormatException);
    },
  );

  test(
    'unavailable native ownership is not a successful empty query',
    () async {
      handler = (_) async => {'availability': 'unavailable', 'purchases': []};
      final result = await store.queryCurrentPurchases();
      expect(result.availability, StoreAvailability.unavailable);
      expect(result.purchases, isEmpty);
      handler = (_) async =>
          reconciliation(status: 'unavailable', source: 'unavailable');
      expect((await store.reconcile()).status, EntitlementStatus.unavailable);
      expect(calls.where((c) => c.method == 'completeDelivery'), isEmpty);
    },
  );

  test('uncertain checkout returns pending and never resends it', () async {
    final catalog = await store.loadCatalog();
    handler = (_) async => throw PlatformException(
      code: 'lost-callback',
      message: 'private native token must not escape',
    );
    final result = await store.purchase(catalog.products.first.selection);
    expect(result.status, PurchaseStatus.pending);
    expect(result.transactionHandle, isNull);
    expect(calls.where((c) => c.method == 'purchase'), hasLength(1));
  });

  test(
    'foreground invalidation rejects an in-flight previous-account result',
    () async {
      final wait = Completer<Object?>();
      handler = (call) async {
        if (call.method == 'loadCatalog') {
          return {
            'availability': 'available',
            'products': [offer()],
          };
        }
        return wait.future;
      };
      final commerce = CommerceController(
        store: store,
        verifier: NativeEntitlementVerifier(store),
      );
      final initializing = commerce.initialize();
      await Future<void>.delayed(Duration.zero);
      commerce.invalidateCurrentState();
      wait.complete(reconciliation());
      await initializing;
      expect(commerce.entitlementStatus, EntitlementStatus.unknown);
      expect(commerce.lastVerification, isNull);
      commerce.dispose();
    },
  );

  testWidgets(
    'known expiry is explained and does not hide current store offers',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final restoreResponse = Completer<Object?>();
      handler = (call) async => call.method == 'loadCatalog'
          ? {
              'availability': 'available',
              'products': [offer(), offer(lifetime: true)],
            }
          : call.method == 'restore'
          ? await restoreResponse.future
          : reconciliation(status: 'expired');
      final commerce = CommerceController(
        store: store,
        verifier: NativeEntitlementVerifier(store),
      );
      await commerce.initialize();
      await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
      expect(
        find.text(
          'Your Pro subscription has ended. Your free tools and results remain available.',
        ),
        findsOneWidget,
      );
      expect(
        (tester.widget<FilledButton>(find.byKey(const ValueKey('pro-buy'))))
            .onPressed,
        isNotNull,
      );
      expect(calls.where((c) => c.method == 'purchase'), isEmpty);
      await tester.ensureVisible(
        find.byKey(const ValueKey('pro-purchase-status')),
      );
      await tester.pumpAndSettle();
      final restoring = commerce.restore();
      expect(commerce.busy, isTrue);
      await tester.pump();
      expect(
        commerce.busy,
        isTrue,
        reason:
            'status=${commerce.purchaseStatus}, '
            'methods=${calls.map((call) => call.method).toList()}',
      );
      expect(find.text('Checking with your store…'), findsOneWidget);
      expect(find.textContaining('Purchases checked.'), findsNothing);
      restoreResponse.complete([]);
      await restoring;
      await tester.pump();
      expect(
        find.text(
          'Purchases checked. Your Pro subscription has ended. Your free tools and results remain available.',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      commerce.dispose();
    },
  );

  testWidgets('explicit active restore differs from early purchased replay', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final nativeEvents = StreamController<Object?>.broadcast(sync: true);
    store.close();
    store = NativeStoreGateway(
      platform: StorePlatform.google,
      methods: channel,
      events: nativeEvents.stream,
    );
    final restoreResponse = Completer<Object?>();
    final finalCurrent = Completer<Object?>();
    var restoring = false;
    handler = (call) async {
      switch (call.method) {
        case 'loadCatalog':
          return {
            'availability': 'available',
            'products': [offer(), offer(lifetime: true)],
          };
        case 'refreshEntitlement':
          return restoring ? await finalCurrent.future : reconciliation();
        case 'verifyPurchase':
          return reconciliation();
        case 'restore':
          restoring = true;
          return await restoreResponse.future;
        default:
          throw MissingPluginException();
      }
    };
    final commerce = CommerceController(
      store: store,
      verifier: NativeEntitlementVerifier(store),
    );
    await commerce.initialize();
    await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
    nativeEvents.add({
      'status': 'purchased',
      'transactionHandle': 'earlier-native-handle',
      'verificationEvidence': 'earlier-native-evidence',
    });
    await tester.pumpAndSettle();
    expect(commerce.purchaseStatus, PurchaseStatus.purchased);
    expect(commerce.entitlementStatus, EntitlementStatus.active);
    expect(
      find.text(
        'Pro is available. Return to your task and choose Start when ready.',
      ),
      findsOneWidget,
    );
    const checked =
        'Purchases checked. Pro is available. Return to your task and choose Start when ready.';
    expect(find.text(checked), findsNothing);
    await tester.ensureVisible(find.text('Restore purchases'));
    await tester.tap(find.text('Restore purchases'));
    await tester.pump();
    expect(calls.where((c) => c.method == 'restore'), hasLength(1));
    expect(commerce.busy, isTrue);
    expect(find.text(checked), findsNothing);
    restoreResponse.complete([]);
    await tester.pumpAndSettle();
    // Even an empty Restore response is followed by a current native query;
    // its unfinished future must not be presented as a checked result.
    expect(commerce.busy, isTrue);
    expect(find.text(checked), findsNothing);
    finalCurrent.complete(reconciliation());
    await tester.pumpAndSettle();
    expect(commerce.busy, isFalse);
    expect(commerce.purchaseStatus, PurchaseStatus.restored);
    expect(find.text(checked), findsOneWidget);
    expect(
      find.text(
        'Pro is available. Return to your task and choose Start when ready.',
      ),
      findsNothing,
    );
    expect(calls.where((c) => c.method == 'purchase'), isEmpty);
    await tester.pumpWidget(const SizedBox());
    commerce.dispose();
    await nativeEvents.close();
  });

  testWidgets(
    'verified Google subscription uses primary Manage without checkout',
    (tester) async {
      final managed = Completer<Object?>();
      final nativeEvents = StreamController<Object?>.broadcast(sync: true);
      store.close();
      store = NativeStoreGateway(
        platform: StorePlatform.google,
        methods: channel,
        events: nativeEvents.stream,
      );
      handler = (call) async => switch (call.method) {
        'loadCatalog' => {
          'availability': 'available',
          'products': [
            offer(),
            {
              ...offer(),
              'selectionId': 'year',
              'period': 'year',
              'basePlanId': 'annual',
              'offerToken': 'native-year-offer',
              'localizedPrice': '₹999',
            },
            offer(lifetime: true),
          ],
        },
        'refreshEntitlement' ||
        'verifyPurchase' => reconciliation(kind: 'subscription'),
        'manageSubscriptions' => await managed.future,
        _ => throw MissingPluginException(),
      };
      final commerce = CommerceController(
        store: store,
        verifier: NativeEntitlementVerifier(store),
        onManageSubscriptions: store.manageSubscriptions,
      );
      await commerce.initialize();
      expect(commerce.lastVerification!.platform, StorePlatform.google);
      expect(commerce.lastVerification!.kind, StoreProductKind.subscription);
      expect(
        commerce.lastVerification!.source,
        EntitlementSource.platformCurrent,
      );
      await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
      final primary = find.byKey(
        const ValueKey('pro-manage-current-subscription'),
      );
      Future<void> revealForTap(Finder target) async {
        await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
        await tester.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget);
      }

      expect(find.byKey(const ValueKey('pro-buy')), findsNothing);
      expect(find.text('Manage subscription'), findsOneWidget);
      await revealForTap(primary);
      await tester.tap(primary.hitTestable());
      await tester.pumpAndSettle();
      expect(
        calls.where((c) => c.method == 'manageSubscriptions'),
        hasLength(1),
      );
      expect(calls.where((c) => c.method == 'purchase'), isEmpty);
      expect(tester.widget<FilledButton>(primary).onPressed, isNull);
      managed.complete(null);
      await tester.pumpAndSettle();
      // Selecting a different plan still uses native management; no guessed
      // Google base plan or second durable purchase can be launched from this UI.
      await revealForTap(find.byKey(const ValueKey('pro-offer-year')));
      await tester.tap(
        find.byKey(const ValueKey('pro-offer-year')).hitTestable(),
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(primary).onPressed, isNotNull);
      expect(find.byKey(const ValueKey('pro-buy')), findsNothing);
      await revealForTap(find.byKey(const ValueKey('pro-offer-lifetime')));
      await tester.tap(
        find.byKey(const ValueKey('pro-offer-lifetime')).hitTestable(),
      );
      await tester.pump();
      expect(
        find.text(
          'Your current subscription already covers Pro. Manage it before buying lifetime.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('pro-buy')), findsNothing);
      expect(
        calls.where((c) => c.method == 'manageSubscriptions'),
        hasLength(1),
      );
      expect(calls.where((c) => c.method == 'purchase'), isEmpty);
      nativeEvents.add({'status': 'pending'});
      await tester.pumpAndSettle();
      expect(commerce.purchaseStatus, PurchaseStatus.pending);
      expect(tester.widget<FilledButton>(primary).onPressed, isNull);
      expect(
        calls.where((c) => c.method == 'manageSubscriptions'),
        hasLength(1),
      );
      expect(calls.where((c) => c.method == 'purchase'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      commerce.dispose();
      await nativeEvents.close();
    },
  );

  testWidgets('lifetime owner cannot start another Pro checkout', (
    tester,
  ) async {
    handler = (call) async => call.method == 'loadCatalog'
        ? {
            'availability': 'available',
            'products': [offer(), offer(lifetime: true)],
          }
        : reconciliation();
    final commerce = CommerceController(
      store: store,
      verifier: NativeEntitlementVerifier(store),
    );
    await commerce.initialize();
    await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
    expect(find.text('Lifetime Pro is active.'), findsOneWidget);
    expect(
      (tester.widget<FilledButton>(find.byKey(const ValueKey('pro-buy'))))
          .onPressed,
      isNull,
    );
    expect(calls.where((c) => c.method == 'purchase'), isEmpty);
    await tester.pumpWidget(const SizedBox());
    commerce.dispose();
  });

  testWidgets(
    'purchase screen localizes billing terms without changing native prices',
    (tester) async {
      const locale = Locale('fr');
      await tester.runAsync(() => AppStrings.delegate.load(locale));
      final commerce = CommerceController(
        store: store,
        verifier: NativeEntitlementVerifier(store),
      );
      try {
        await commerce.initialize();
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            supportedLocales: const [locale],
            localizationsDelegates: const [
              AppStrings.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: ProPage(commerce: commerce),
          ),
        );
        expect(
          find.text('₹99 par mois · renouvellement automatique'),
          findsOneWidget,
        );
        expect(
          find.text('₹1,499 en un seul paiement · aucun frais récurrent'),
          findsOneWidget,
        );
        expect(find.text('S’abonner · ₹99 par mois'), findsOneWidget);
        expect(calls.where((call) => call.method == 'purchase'), isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox());
        commerce.dispose();
      }
    },
  );

  testWidgets(
    'purchase screen uses native prices, clear terms and explicit action',
    (tester) async {
      final commerce = CommerceController(
        store: store,
        verifier: NativeEntitlementVerifier(store),
      );
      await commerce.initialize();
      await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
      expect(
        find.textContaining('₹99 per month · auto-renews'),
        findsOneWidget,
      );
      expect(
        find.textContaining('₹1,499 once · no recurring charge'),
        findsOneWidget,
      );
      expect(find.textContaining(r'$2.99'), findsNothing);
      expect(calls.where((c) => c.method == 'purchase'), isEmpty);
      await tester.tap(find.byKey(const ValueKey('pro-offer-lifetime')));
      await tester.pump();
      expect(find.text('Buy lifetime · ₹1,499'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('pro-buy')));
      await tester.tap(find.byKey(const ValueKey('pro-buy')));
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'purchase'), hasLength(1));
      expect(
        (tester.widget<FilledButton>(find.byKey(const ValueKey('pro-buy'))))
            .onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
      commerce.dispose();
    },
  );

  // App Review always taps Restore, usually with an account that owns nothing.
  testWidgets('Apple Restore with nothing to restore is a friendly result', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    store.close();
    store = NativeStoreGateway(
      platform: StorePlatform.apple,
      methods: channel,
      events: const Stream.empty(),
    );
    final none = {
      'entitlement': {
        'status': 'none',
        'source': 'platformCurrent',
        'platform': 'apple',
        'kind': null,
        'checkedAtMs': DateTime.utc(2026, 12, 15).millisecondsSinceEpoch,
        'storeExpiresAtMs': null,
        'subscriptionState': null,
        'graceExpiresAtMs': null,
      },
      'deliveries': [],
    };
    handler = (call) async => switch (call.method) {
      'loadCatalog' => {
        'availability': 'available',
        'products': [
          {
            'selectionId': 'month',
            'platform': 'apple',
            'productId': 'app.clipsail.converter.pro.monthly',
            'kind': 'subscription',
            'period': 'month',
            'title': 'Monthly',
            'localizedPrice': r'$3.99',
          },
        ],
      },
      'refreshEntitlement' => none,
      // Native returns only current verified ownership after AppStore.sync().
      'restore' => [],
      _ => throw MissingPluginException(),
    };
    final commerce = CommerceController(
      store: store,
      verifier: NativeEntitlementVerifier(store),
    );
    await commerce.initialize();
    await tester.pumpWidget(MaterialApp(home: ProPage(commerce: commerce)));
    await tester.ensureVisible(find.text('Restore purchases'));
    await tester.tap(find.text('Restore purchases'));
    await tester.pumpAndSettle();
    expect(commerce.busy, isFalse);
    expect(commerce.restoreFailed, isFalse);
    expect(commerce.purchaseStatus, PurchaseStatus.restored);
    expect(commerce.entitlementStatus, EntitlementStatus.none);
    expect(
      find.text('No current Pro purchase was found in this store account.'),
      findsOneWidget,
    );
    expect(find.textContaining('could not complete'), findsNothing);
    expect(find.textContaining('could not be confirmed'), findsNothing);
    expect(find.byKey(const ValueKey('pro-current-entitlement')), findsNothing);
    // Offers stay purchasable; nothing is finished or bought by Restore.
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('pro-buy')))
          .onPressed,
      isNotNull,
    );
    expect(calls.where((c) => c.method == 'restore'), hasLength(1));
    expect(
      calls.where(
        (c) => c.method == 'purchase' || c.method == 'completeDelivery',
      ),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
    commerce.dispose();
  });
}
