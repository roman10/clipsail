import 'dart:async';

import 'package:flutter/services.dart';

import 'commerce_controller.dart';
import 'commerce_configuration.dart';
import 'entitlement_verifier.dart';
import 'store_contract.dart';

/// Explicit build opt-in only creates the native adapter. Pro still requires
/// current verified ownership and a fresh admission query for each paid action.
CommerceController? createNativeCommerce() {
  final configuration = CommerceConfiguration.current;
  if (!configuration.nativeStoreEnabled) return null;
  final StorePlatform platform;
  if (configuration.platform == TargetPlatform.iOS) {
    platform = StorePlatform.apple;
  } else if (configuration.platform == TargetPlatform.android) {
    platform = StorePlatform.google;
  } else {
    return null;
  }
  final store = NativeStoreGateway(platform: platform);
  return CommerceController(
    store: store,
    verifier: NativeEntitlementVerifier(store),
    onDispose: store.close,
    onManageSubscriptions: store.manageSubscriptions,
  );
}

/// No media paths, local premium flags or planning prices cross this channel.
/// The native bridge owns SDK verification, exact offer selection and completion.
class NativeStoreGateway implements StoreGateway {
  NativeStoreGateway({
    required this.platform,
    this.methods = const MethodChannel('video_converter/commerce'),
    Stream<Object?>? events,
  }) {
    _updates = StreamController<StorePurchaseUpdate>.broadcast(
      onListen: () {
        _subscription ??=
            (events ??
                    const EventChannel('video_converter/commerce_events')
                        .receiveBroadcastStream())
                .listen(
                  (value) {
                    if (_closed) return;
                    try {
                      _updates.add(_update(value));
                    } catch (_) {
                      _updates.add(
                        const StorePurchaseUpdate(PurchaseStatus.unavailable),
                      );
                    }
                  },
                  onError: (Object _) {
                    if (!_closed) {
                      _updates.add(
                        const StorePurchaseUpdate(PurchaseStatus.unavailable),
                      );
                    }
                  },
                );
      },
    );
  }
  final StorePlatform platform;
  final MethodChannel methods;
  late final StreamController<StorePurchaseUpdate> _updates;
  StreamSubscription<Object?>? _subscription;
  final Map<String, StorePurchaseSelection> _catalog = {};
  bool _closed = false;
  bool deliveryPending = false;

  @override
  Stream<StorePurchaseUpdate> get updates => _updates.stream;

  Future<Object?> _call(String method, [Object? arguments]) async {
    if (_closed) throw StateError('Store is closed');
    try {
      // The native purchase sheet may require explicit customer interaction;
      // a timeout reports uncertainty and never resends that purchase.
      return await methods
          .invokeMethod<Object?>(method, arguments)
          .timeout(
            Duration(
              seconds:
                  method == 'purchase' ||
                      method == 'restore' ||
                      method == 'manageSubscriptions'
                  ? 180
                  : 30,
            ),
          );
    } catch (_) {
      // Platform errors can contain signed transactions or account identifiers.
      throw StateError('Store operation unavailable');
    }
  }

  Map<String, Object?> _map(Object? value) {
    if (value is! Map || value.keys.any((key) => key is! String)) {
      throw const FormatException('Invalid store response');
    }
    return Map<String, Object?>.from(value);
  }

  List<Object?> _list(Object? value) {
    if (value is! List || value.length > 100) {
      throw const FormatException('Invalid store list');
    }
    return List<Object?>.from(value);
  }

  String _string(Object? value) {
    if (value is! String || value.isEmpty || value.length > 262144) {
      throw const FormatException('Invalid store value');
    }
    return value;
  }

  StoreOwnedProduct _owned(Object? value) {
    final data = _map(value);
    if (data['platform'] != platform.name) {
      throw const FormatException('Wrong store platform');
    }
    final productId = _string(data['productId']);
    final kind = StoreProductKind.values.byName(_string(data['kind']));
    final expected = platform == StorePlatform.apple
        ? {
            'app.clipsail.converter.pro.monthly': StoreProductKind.subscription,
            'app.clipsail.converter.pro.annual': StoreProductKind.subscription,
            'app.clipsail.converter.pro.lifetime':
                StoreProductKind.nonConsumable,
          }
        : {
            'clipsail_pro': StoreProductKind.subscription,
            'clipsail_pro_lifetime': StoreProductKind.nonConsumable,
          };
    if (expected[productId] != kind) {
      throw const FormatException('Unknown store product');
    }
    return StoreOwnedProduct(
      platform: platform,
      productId: productId,
      kind: kind,
    );
  }

  StorePurchaseSelection _selection(Map<String, Object?> data) {
    final product = _owned(data);
    final period = data['period'] == null
        ? null
        : StoreBillingPeriod.values.byName(_string(data['period']));
    final id = _string(data['selectionId']);
    if ((product.kind == StoreProductKind.nonConsumable && id != 'lifetime') ||
        (product.kind == StoreProductKind.subscription &&
            (id != period?.name ||
                platform == StorePlatform.apple &&
                    product.productId !=
                        'app.clipsail.converter.pro.${period == StoreBillingPeriod.month ? 'monthly' : 'annual'}' ||
                platform == StorePlatform.google &&
                    data['basePlanId'] !=
                        (period == StoreBillingPeriod.month
                            ? 'monthly'
                            : 'annual')))) {
      throw const FormatException('Invalid store offer identity');
    }
    return StorePurchaseSelection(
      selectionId: id,
      platform: platform,
      productId: product.productId,
      kind: product.kind,
      period: period,
      basePlanId: data['basePlanId'] as String?,
      offerId: data['offerId'] as String?,
      offerToken: data['offerToken'] as String?,
    );
  }

  Map<String, Object?> _selectionData(StorePurchaseSelection value) => {
    'selectionId': value.selectionId,
    'platform': value.platform.name,
    'productId': value.productId,
    'kind': value.kind.name,
    'period': value.period?.name,
    'basePlanId': value.basePlanId,
    'offerId': value.offerId,
    'offerToken': value.offerToken,
  };

  StorePurchaseUpdate _update(Object? value) {
    final data = _map(value);
    return StorePurchaseUpdate(
      PurchaseStatus.values.byName(_string(data['status'])),
      transactionHandle: data['transactionHandle'] == null
          ? null
          : _string(data['transactionHandle']),
      verificationEvidence: data['verificationEvidence'] == null
          ? null
          : _string(data['verificationEvidence']),
    );
  }

  Map<String, Object?> _updateData(StorePurchaseUpdate value) => {
    'status': value.status.name,
    'transactionHandle': value.transactionHandle,
    'verificationEvidence': value.verificationEvidence,
  };

  @override
  Future<StoreCatalog> loadCatalog() async {
    _catalog.clear();
    final data = _map(await _call('loadCatalog'));
    final availability = StoreAvailability.values.byName(
      _string(data['availability']),
    );
    final products = _list(data['products']).map((row) {
      final data = _map(row);
      return StoreProduct(
        selection: _selection(data),
        title: _string(data['title']),
        localizedPrice: _string(data['localizedPrice']),
      );
    }).toList();
    final result = StoreCatalog(availability, products);
    for (final product in products) {
      _catalog[product.selection.selectionId] = product.selection;
    }
    return result;
  }

  @override
  Future<StorePurchaseUpdate> purchase(StorePurchaseSelection selection) async {
    if (!identical(_catalog[selection.selectionId], selection)) {
      throw StateError('Reload the current store offer');
    }
    try {
      return _update(await _call('purchase', _selectionData(selection)));
    } catch (_) {
      // A lost callback may hide a successful charge. Only reconciliation can
      // clear this pending state; never offer a blind retry.
      return const StorePurchaseUpdate(PurchaseStatus.pending);
    }
  }

  @override
  Future<StoreOwnershipQuery> queryCurrentPurchases() async {
    final data = _map(await _call('queryCurrentPurchases'));
    return StoreOwnershipQuery(
      StoreAvailability.values.byName(_string(data['availability'])),
      _list(data['purchases']).map(_update),
    );
  }

  @override
  Future<List<StorePurchaseUpdate>> restore() async =>
      _list(await _call('restore')).map(_update).toList();

  @override
  Future<void> completeDelivery(StoreDeliveryCompletion completion) async {
    final product = completion.product;
    _owned({
      'platform': product.platform.name,
      'productId': product.productId,
      'kind': product.kind.name,
    });
    await _call('completeDelivery', {
      'update': _updateData(completion.update),
      'product': {
        'platform': product.platform.name,
        'productId': product.productId,
        'kind': product.kind.name,
      },
      'action': completion.action.name,
    });
  }

  Future<void> manageSubscriptions() async {
    await _call('manageSubscriptions');
  }

  DateTime? _date(Object? value) {
    if (value == null) return null;
    if (value is! int || value <= 0) {
      throw const FormatException('Invalid store date');
    }
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }

  Future<EntitlementVerification> reconcile([
    StorePurchaseUpdate? update,
  ]) async {
    final data = _map(
      await _call(
        update == null ? 'refreshEntitlement' : 'verifyPurchase',
        update == null ? null : _updateData(update),
      ),
    );
    final value = _map(data['entitlement']);
    final status = EntitlementStatus.values.byName(_string(value['status']));
    final source = EntitlementSource.values.byName(_string(value['source']));
    if (value['platform'] != platform.name) {
      throw const FormatException('Wrong entitlement store');
    }
    EntitlementVerification result({bool deliveryPending = false}) =>
        EntitlementVerification(
          status: status,
          source: source,
          platform: platform,
          checkedAt:
              _date(value['checkedAtMs']) ??
              (throw const FormatException('Missing store date')),
          kind: value['kind'] == null
              ? null
              : StoreProductKind.values.byName(_string(value['kind'])),
          storeExpiresAt: _date(value['storeExpiresAtMs']),
          subscriptionState: value['subscriptionState'] == null
              ? null
              : StoreSubscriptionState.values.byName(
                  _string(value['subscriptionState']),
                ),
          graceExpiresAt: _date(value['graceExpiresAtMs']),
          deliveryPending: deliveryPending,
        );
    final verification = result();
    if (source == EntitlementSource.historicalObservation) {
      throw const FormatException('Current platform state required');
    }
    final deliveries = _list(data['deliveries']);
    if (status != EntitlementStatus.active && deliveries.isNotEmpty) {
      throw const FormatException('Delivery requires verified access');
    }
    // Parse the entire response before completing any transaction. Completion
    // failure leaves the native transaction unfinished and is retried by refresh.
    final completions = deliveries.map((row) {
      final delivery = _map(row);
      return StoreDeliveryCompletion(
        update: _update(delivery['update']),
        product: _owned(delivery['product']),
        action: platform == StorePlatform.apple
            ? StoreCompletionAction.finishAppleTransaction
            : StoreCompletionAction.acknowledgeGooglePurchase,
      );
    }).toList();
    deliveryPending = false;
    for (final completion in completions) {
      try {
        await completeDelivery(completion);
      } catch (_) {
        // Access was verified independently. A failed completion stays pending
        // in the native store and is retried by launch/foreground reconciliation.
        deliveryPending = true;
      }
    }
    return deliveryPending ? result(deliveryPending: true) : verification;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_subscription?.cancel());
    unawaited(_updates.close());
  }
}

class NativeEntitlementVerifier implements EntitlementVerifier {
  const NativeEntitlementVerifier(this.store);
  final NativeStoreGateway store;
  @override
  Future<EntitlementVerification> refresh() => store.reconcile();
  @override
  Future<EntitlementVerification> verify(StorePurchaseUpdate update) =>
      store.reconcile(update);
}
