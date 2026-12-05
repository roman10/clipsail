/// Store contracts carry purchase data only; never media or provider grants.
enum StoreAvailability { unconfigured, available, unavailable }

enum StorePlatform { apple, google }

enum StoreProductKind { subscription, nonConsumable }

enum StoreBillingPeriod { month, year }

enum PurchaseStatus {
  idle,
  purchasing,
  pending,
  canceled,
  failed,
  purchased,
  restoring,
  restored,
  refunded,
  revoked,
  unavailable,
}

/// A catalog-bound choice. selectionId identifies an offer, not just its product.
/// Tokens are opaque adapter data: never log or persist them with media jobs.
class StorePurchaseSelection {
  StorePurchaseSelection({
    required this.selectionId,
    required this.platform,
    required this.productId,
    required this.kind,
    this.period,
    this.basePlanId,
    this.offerId,
    this.offerToken,
  }) {
    if (selectionId.isEmpty ||
        productId.isEmpty ||
        (kind == StoreProductKind.subscription) != (period != null) ||
        platform == StorePlatform.apple &&
            (basePlanId != null || offerId != null || offerToken != null) ||
        platform == StorePlatform.google &&
            kind == StoreProductKind.subscription &&
            (basePlanId == null ||
                basePlanId!.isEmpty ||
                offerToken == null ||
                offerToken!.isEmpty) ||
        kind == StoreProductKind.nonConsumable &&
            (basePlanId != null || offerId != null) ||
        offerToken != null && offerToken!.isEmpty ||
        offerId != null && offerId!.isEmpty) {
      throw ArgumentError('Invalid native purchase selection');
    }
  }
  final String selectionId, productId;
  final StorePlatform platform;
  final StoreProductKind kind;
  final StoreBillingPeriod? period;
  final String? basePlanId, offerId;

  /// Google may require this for a one-time buy option as well as a subscription.
  /// The adapter must bind the displayed native price to this exact token and
  /// admit only a durable buy option for lifetime, never a rent option.
  final String? offerToken;
}

class StoreProduct {
  const StoreProduct({
    required this.selection,
    required this.title,
    required this.localizedPrice,
  });
  final StorePurchaseSelection selection;
  final String title, localizedPrice;
}

class StoreCatalog {
  StoreCatalog(this.availability, Iterable<StoreProduct> products)
    : products = List.unmodifiable(products) {
    if (this.products.map((p) => p.selection.selectionId).toSet().length !=
            this.products.length ||
        availability != StoreAvailability.available &&
            this.products.isNotEmpty) {
      throw ArgumentError('Invalid store catalog');
    }
  }
  final StoreAvailability availability;
  final List<StoreProduct> products;
}

/// A historical purchase event is not proof of current access or of delivery.
class StorePurchaseUpdate {
  const StorePurchaseUpdate(
    this.status, {
    this.verificationEvidence,
    this.transactionHandle,
  });
  final PurchaseStatus status;
  final String? verificationEvidence;

  /// Opaque native handle for verified delivery/completion, never a permission.
  final String? transactionHandle;
}

/// Empty successful ownership differs from an unavailable/failed query.
/// Platform results may themselves be cached; this is not a server freshness claim.
class StoreOwnershipQuery {
  StoreOwnershipQuery(
    this.availability,
    Iterable<StorePurchaseUpdate> purchases,
  ) : purchases = List.unmodifiable(purchases) {
    if (availability != StoreAvailability.available &&
            this.purchases.isNotEmpty ||
        this.purchases.any(
          (p) =>
              p.status != PurchaseStatus.purchased &&
              p.status != PurchaseStatus.pending,
        )) {
      throw ArgumentError('Invalid native ownership query');
    }
  }
  final StoreAvailability availability;
  final List<StorePurchaseUpdate> purchases;
}

enum StoreCompletionAction { finishAppleTransaction, acknowledgeGooglePurchase }

/// Ownership identifies a durable product, independently of its checkout offer.
/// Google ownership does not expose the purchased base plan or offer token.
class StoreOwnedProduct {
  StoreOwnedProduct({
    required this.platform,
    required this.productId,
    required this.kind,
  }) {
    if (productId.isEmpty) throw ArgumentError('Invalid owned product');
  }
  final StorePlatform platform;
  final String productId;
  final StoreProductKind kind;
}

/// Explicit delivery completion, separate from account-level Pro verification.
/// The adapter MUST verify this exact transaction and deliver its entitlement
/// before completing it, dedupe by native handle, and retry unfinished completion.
/// This type performs structural checks only; constructing it grants no access.
/// There is deliberately no consume operation: every launch product is durable.
class StoreDeliveryCompletion {
  StoreDeliveryCompletion({
    required this.update,
    required this.product,
    required this.action,
  }) {
    if (!(update.status == PurchaseStatus.purchased ||
            update.status == PurchaseStatus.restored) ||
        update.transactionHandle == null ||
        update.transactionHandle!.isEmpty ||
        update.verificationEvidence == null ||
        update.verificationEvidence!.isEmpty ||
        (product.platform == StorePlatform.apple) !=
            (action == StoreCompletionAction.finishAppleTransaction)) {
      throw ArgumentError('Invalid native delivery completion');
    }
  }
  final StorePurchaseUpdate update;
  final StoreOwnedProduct product;
  final StoreCompletionAction action;
}

abstract interface class StoreGateway {
  Stream<StorePurchaseUpdate> get updates;
  Future<StoreCatalog> loadCatalog();
  Future<StorePurchaseUpdate> purchase(StorePurchaseSelection selection);
  Future<StoreOwnershipQuery> queryCurrentPurchases();
  Future<List<StorePurchaseUpdate>> restore();

  /// Throws on failure; must not silently mark failed acknowledgement complete.
  Future<void> completeDelivery(StoreDeliveryCompletion completion);
}

class UnconfiguredStoreGateway implements StoreGateway {
  const UnconfiguredStoreGateway();
  @override
  Stream<StorePurchaseUpdate> get updates => const Stream.empty();
  @override
  Future<StoreCatalog> loadCatalog() async =>
      StoreCatalog(StoreAvailability.unconfigured, const []);
  @override
  Future<StorePurchaseUpdate> purchase(
    StorePurchaseSelection selection,
  ) async => const StorePurchaseUpdate(PurchaseStatus.unavailable);
  @override
  Future<StoreOwnershipQuery> queryCurrentPurchases() async =>
      StoreOwnershipQuery(StoreAvailability.unconfigured, const []);
  @override
  Future<List<StorePurchaseUpdate>> restore() async => const [
    StorePurchaseUpdate(PurchaseStatus.unavailable),
  ];
  @override
  Future<void> completeDelivery(StoreDeliveryCompletion completion) async =>
      throw StateError('Store completion is unconfigured');
}
