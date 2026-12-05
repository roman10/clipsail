import 'dart:async';

import 'package:flutter/foundation.dart';

import 'entitlement_verifier.dart';
import 'store_contract.dart';

enum CommercePurchaseBlock {
  currentStateUnavailable,
  deliveryPending,
  lifetimeAlreadyOwned,
  subscriptionCoversLifetime,
}

/// Store observations and verified entitlement are separate state machines.
/// This controller has no job/session callback and cannot start media work,
/// mutate admitted snapshots, or open the Release feature gate.
class CommerceController extends ChangeNotifier {
  CommerceController({
    StoreGateway store = const UnconfiguredStoreGateway(),
    EntitlementVerifier verifier = const UnconfiguredEntitlementVerifier(),
    VoidCallback? onDispose,
    Future<void> Function()? onManageSubscriptions,
  }) : this._(store, verifier, onDispose, onManageSubscriptions);

  CommerceController._(
    this._store,
    this._verifier,
    this._onDispose,
    this._onManageSubscriptions,
  ) {
    _subscription = _store.updates.listen(
      (update) =>
          unawaited(_queue(() => _observe(update, fromStoreEvent: true))),
      onError: (Object _) => unawaited(
        _queue(() async {
          _purchaseStatus = PurchaseStatus.unavailable;
          _entitlementStatus = EntitlementStatus.unavailable;
          _changed();
        }),
      ),
    );
  }
  final StoreGateway _store;
  final EntitlementVerifier _verifier;
  final VoidCallback? _onDispose;
  final Future<void> Function()? _onManageSubscriptions;
  late final StreamSubscription<StorePurchaseUpdate> _subscription;
  Future<void> _tail = Future.value();
  Completer<void>? _requestedRefresh;
  int _refreshRequestedGeneration = 0;
  bool _command = false, _disposed = false;
  int _stateGeneration = 0;
  StoreCatalog _catalog = StoreCatalog(
    StoreAvailability.unconfigured,
    const [],
  );
  PurchaseStatus _purchaseStatus = PurchaseStatus.idle;
  EntitlementStatus _entitlementStatus = EntitlementStatus.unknown;
  EntitlementVerification? _lastVerification;
  CommercePurchaseBlock? _purchaseBlock;
  bool _restoreFailed = false;
  StoreCatalog get catalog => _catalog;
  PurchaseStatus get purchaseStatus => _purchaseStatus;
  EntitlementStatus get entitlementStatus => _entitlementStatus;
  EntitlementVerification? get lastVerification => _lastVerification;
  bool get busy => _command;
  CommercePurchaseBlock? get purchaseBlock => _purchaseBlock;
  bool get restoreFailed => _restoreFailed;
  bool get deliveryPending =>
      _entitlementStatus == EntitlementStatus.active &&
      _lastVerification?.deliveryPending == true;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _queue(Future<void> Function() action) {
    final next = _tail.then((_) async {
      if (!_disposed) await action();
    });
    // A broken adapter cannot poison later store updates or expose its error
    // text (which can contain transaction credentials) to the UI.
    _tail = next.catchError((Object _) {
      _entitlementStatus = EntitlementStatus.unavailable;
      _changed();
    });
    return _tail;
  }

  Future<void> _verify(
    Future<EntitlementVerification> Function() verify,
  ) async {
    final generation = _stateGeneration;
    try {
      final result = await verify();
      if (_disposed || generation != _stateGeneration) return;
      if (result.source == EntitlementSource.historicalObservation) {
        throw StateError('Current platform reconciliation required');
      }
      _entitlementStatus = result.status;
      // Retained evidence is diagnostic history only. An unavailable refresh
      // does not turn it into verified offline access.
      if (result.status != EntitlementStatus.unavailable) {
        _lastVerification = result;
        _purchaseBlock = null;
        if (_restoreFailed) {
          _restoreFailed = false;
          // A successful current-state check recovers the UI without claiming
          // that Store sync succeeded or repeating that user action.
          if (_purchaseStatus == PurchaseStatus.failed) {
            _purchaseStatus = PurchaseStatus.idle;
          }
        }
      }
    } catch (_) {
      if (!_disposed && generation == _stateGeneration) {
        _entitlementStatus = EntitlementStatus.unavailable;
      }
    }
    _changed();
  }

  Future<void> _observe(
    StorePurchaseUpdate update, {
    bool fromStoreEvent = false,
  }) async {
    if (_disposed) return;
    if (fromStoreEvent && update.status == PurchaseStatus.unavailable) {
      // Foreground/account observations invalidate ownership, even when the
      // successful current query is empty. They are not checkout outcomes.
      invalidateCurrentState();
      await _verify(_verifier.refresh);
      return;
    }
    _purchaseStatus = update.status;
    _changed();
    if ({
      PurchaseStatus.purchased,
      PurchaseStatus.restored,
      PurchaseStatus.refunded,
      PurchaseStatus.revoked,
    }.contains(update.status)) {
      await _verify(() => _verifier.verify(update));
      if (update.status == PurchaseStatus.purchased &&
          (_entitlementStatus == EntitlementStatus.unknown ||
              _entitlementStatus == EntitlementStatus.unavailable)) {
        // A purchased event is not entitlement authority. Ask current ownership
        // once after this command; never await our own queue or repeat checkout.
        refresh().ignore();
      }
    } else if (update.status == PurchaseStatus.unavailable) {
      invalidateCurrentState();
      await _verify(_verifier.refresh);
    }
    // Pending/canceled/failed purchase attempts neither grant nor revoke an
    // independently verified entitlement the customer may already hold.
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_disposed || _command) return;
    _command = true;
    _changed();
    try {
      await _queue(action);
    } finally {
      try {
        await _drainRequestedRefresh();
      } finally {
        _command = false;
        final pending = _requestedRefresh;
        _requestedRefresh = null;
        if (pending != null && !pending.isCompleted) pending.complete();
        _changed();
      }
    }
  }

  Future<void> _drainRequestedRefresh() async {
    while (!_disposed && _requestedRefresh != null) {
      final generation = _refreshRequestedGeneration;
      await _queue(() => _verify(_verifier.refresh));
      // Repeated requests in this generation share one query. A new resume
      // after invalidation needs a newer query if this one became stale.
      if (generation == _refreshRequestedGeneration) break;
    }
  }

  Future<void> initialize() => _run(() async {
    try {
      _catalog = await _store.loadCatalog();
    } catch (_) {
      _catalog = StoreCatalog(StoreAvailability.unavailable, const []);
    }
    if (_disposed) return;
    // Offers gate checkout, not ownership. A catalog failure must still ask the
    // native store for current access; neither old proof nor offers grant Pro.
    await _verify(_verifier.refresh);
    _changed();
  });

  Future<void> refresh() {
    if (_disposed) return Future.value();
    final pending = _requestedRefresh ??= Completer<void>();
    _refreshRequestedGeneration = _stateGeneration;
    // A busy command drains this request after its own serialized work. An
    // idle request acquires that same command owner without opening checkout.
    if (!_command) _run(() async {}).ignore();
    return pending.future;
  }

  /// A skipped/busy refresh must never authorize new paid work from history.
  Future<bool> refreshForAdmission() async {
    if (_disposed || _command) return false;
    await refresh();
    return !_disposed && _entitlementStatus == EntitlementStatus.active;
  }

  /// Foreground/account transitions invalidate permission before reconciliation.
  /// Diagnostic history remains available; it cannot authorize an admission.
  void invalidateCurrentState() {
    if (_disposed) return;
    _stateGeneration++;
    _entitlementStatus = EntitlementStatus.unknown;
    _changed();
  }

  Future<void> purchase(String selectionId) async {
    if (_disposed ||
        _command ||
        _purchaseStatus == PurchaseStatus.pending ||
        _purchaseStatus == PurchaseStatus.purchasing) {
      return;
    }
    StorePurchaseSelection? selection;
    for (final product in _catalog.products) {
      if (product.selection.selectionId == selectionId) {
        selection = product.selection;
        break;
      }
    }
    if (_catalog.availability != StoreAvailability.available ||
        selection == null) {
      _purchaseStatus = PurchaseStatus.unavailable;
      _changed();
      return;
    }
    await _run(() async {
      _restoreFailed = false;
      _purchaseBlock = null;
      // Reconcile inside the same serialized command as checkout. Diagnostic
      // lastVerification cannot authorize another charge after a failed query.
      await _verify(_verifier.refresh);
      if (_disposed) return;
      if (_entitlementStatus == EntitlementStatus.unavailable ||
          _entitlementStatus == EntitlementStatus.unknown) {
        _purchaseBlock = CommercePurchaseBlock.currentStateUnavailable;
      } else if (_entitlementStatus == EntitlementStatus.active) {
        final current = _lastVerification!;
        if (current.deliveryPending) {
          _purchaseBlock = CommercePurchaseBlock.deliveryPending;
        } else if (current.kind == StoreProductKind.nonConsumable) {
          _purchaseBlock = CommercePurchaseBlock.lifetimeAlreadyOwned;
        } else if (selection!.kind == StoreProductKind.nonConsumable) {
          // A canceled auto-renew setting does not end paid-through access.
          _purchaseBlock = CommercePurchaseBlock.subscriptionCoversLifetime;
        }
      }
      if (_purchaseBlock != null) {
        _purchaseStatus = PurchaseStatus.unavailable;
        _changed();
        return;
      }
      _purchaseStatus = PurchaseStatus.purchasing;
      _changed();
      try {
        await _observe(await _store.purchase(selection!));
      } catch (_) {
        _purchaseStatus = PurchaseStatus.failed;
        _changed();
      }
    });
  }

  Future<void> restore() => _run(() async {
    _restoreFailed = false;
    _purchaseBlock = null;
    _purchaseStatus = PurchaseStatus.restoring;
    _changed();
    try {
      final updates = await _store.restore();
      if (_disposed) return;
      for (final update in updates) {
        await _observe(update);
      }
      // Restore responses can contain purchased events. The explicit restore
      // finishes only after current ownership has also been reconciled; an empty
      // response alone never proves lost access or grants an entitlement.
      await _verify(_verifier.refresh);
      if (_disposed) return;
      if (updates.every(
        (update) => const {
          PurchaseStatus.purchased,
          PurchaseStatus.restored,
          PurchaseStatus.refunded,
          PurchaseStatus.revoked,
        }.contains(update.status),
      )) {
        _purchaseStatus = PurchaseStatus.restored;
        _changed();
      }
    } catch (_) {
      // A failed store sync is not an ownership result. Ask current state once
      // without repeating Restore or checkout; keep the failed action visible.
      await _verify(_verifier.refresh);
      _restoreFailed = true;
      _purchaseStatus = PurchaseStatus.failed;
      _changed();
    }
  });

  Future<void> manageSubscriptions() => _run(() async {
    try {
      if (_onManageSubscriptions == null) throw StateError('Store unavailable');
      await _onManageSubscriptions();
    } catch (_) {
      _purchaseStatus = PurchaseStatus.unavailable;
      _changed();
    }
  });

  @override
  void dispose() {
    _disposed = true;
    final pending = _requestedRefresh;
    _requestedRefresh = null;
    if (pending != null && !pending.isCompleted) pending.complete();
    unawaited(_subscription.cancel());
    _onDispose?.call();
    super.dispose();
  }
}
