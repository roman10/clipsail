import 'store_contract.dart';

enum EntitlementStatus {
  unknown,
  none,
  active,
  expired,
  refunded,
  revoked,
  unavailable,
}

enum EntitlementSource { platformCurrent, historicalObservation, unavailable }

enum StoreSubscriptionState { subscribed, inGracePeriod }

/// Diagnostic platform-current result, NOT an access token. Native responses may
/// be cached; no result promises instantaneous offline refund/revocation detection.
/// Paid access separately requires explicit build configuration, current verified
/// ownership and fresh Session admission; this observation alone grants nothing.
class EntitlementVerification {
  EntitlementVerification({
    required this.status,
    required this.source,
    required DateTime checkedAt,
    this.platform,
    this.kind,
    DateTime? storeExpiresAt,
    this.subscriptionState,
    DateTime? graceExpiresAt,
    this.deliveryPending = false,
  }) : checkedAt = checkedAt.toUtc(),
       storeExpiresAt = storeExpiresAt?.toUtc(),
       graceExpiresAt = graceExpiresAt?.toUtc() {
    final active = status == EntitlementStatus.active;
    final grace = subscriptionState == StoreSubscriptionState.inGracePeriod;
    if (status == EntitlementStatus.unknown ||
        deliveryPending && !active ||
        active &&
            (source != EntitlementSource.platformCurrent ||
                platform == null ||
                kind == null) ||
        (status == EntitlementStatus.unavailable) !=
            (source == EntitlementSource.unavailable) ||
        kind == StoreProductKind.nonConsumable &&
            (this.storeExpiresAt != null ||
                subscriptionState != null ||
                this.graceExpiresAt != null) ||
        grace &&
            (!active ||
                platform != StorePlatform.apple ||
                kind != StoreProductKind.subscription ||
                this.storeExpiresAt == null ||
                this.graceExpiresAt == null ||
                !this.graceExpiresAt!.isAfter(this.checkedAt) ||
                !this.graceExpiresAt!.isAfter(this.storeExpiresAt!)) ||
        !grace && this.graceExpiresAt != null ||
        active &&
            !grace &&
            this.storeExpiresAt != null &&
            !this.storeExpiresAt!.isAfter(this.checkedAt) ||
        active &&
            kind == StoreProductKind.subscription &&
            platform == StorePlatform.apple &&
            (subscriptionState == null || this.storeExpiresAt == null)) {
      throw ArgumentError('Invalid platform entitlement result');
    }
  }
  final EntitlementStatus status;
  final EntitlementSource source;
  final DateTime checkedAt;
  final StorePlatform? platform;
  final StoreProductKind? kind;

  /// Current access was verified, but an exact native finish/acknowledgement
  /// still needs reconciliation. This is delivery state, not access authority.
  final bool deliveryPending;

  /// Unknown on Android is valid; purchase time is never a renewal expiry.
  final DateTime? storeExpiresAt;
  final StoreSubscriptionState? subscriptionState;

  /// Only a verified Apple grace boundary, never a locally invented extension.
  final DateTime? graceExpiresAt;
}

/// Implementations reconcile native CURRENT state, even after historical/replayed
/// events. Successful empty ownership returns none; query failure is unavailable.
/// Platform-current evidence may be cached by the platform. No app-minted TTL,
/// historic receipt or local flag can restore active status. Delivery verification
/// of a specific transaction remains a separate native adapter responsibility.
abstract interface class EntitlementVerifier {
  Future<EntitlementVerification> refresh();
  Future<EntitlementVerification> verify(StorePurchaseUpdate update);
}

class UnconfiguredEntitlementVerifier implements EntitlementVerifier {
  const UnconfiguredEntitlementVerifier();
  EntitlementVerification _unavailable() => EntitlementVerification(
    status: EntitlementStatus.unavailable,
    source: EntitlementSource.unavailable,
    checkedAt: DateTime.now(),
  );
  @override
  Future<EntitlementVerification> refresh() async => _unavailable();
  @override
  Future<EntitlementVerification> verify(StorePurchaseUpdate update) async =>
      _unavailable();
}
