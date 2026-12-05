import Flutter
import StoreKit
import UIKit

/// StoreKit owns verification and account state. Nothing here writes a premium
/// flag, logs transactions, starts media work, or finishes before explicit delivery.
final class CommercePlatform: NSObject, FlutterPlugin, FlutterStreamHandler {
  private static let identifiers = [
    "app.clipsail.converter.pro.monthly",
    "app.clipsail.converter.pro.annual",
    "app.clipsail.converter.pro.lifetime",
  ]
  private weak var registrar: FlutterPluginRegistrar?
  private var products: [String: Product] = [:]
  private var displayedProducts: [String: Product] = [:]
  private var catalogStorefrontID: String?
  private var listener: Task<Void, Never>?
  private var sink: FlutterEventSink?
  private var buffered: [String: [String: Any]] = [:]
  private var observed: [String: NativeRecord] = [:]
  private var operating = false

  private struct NativeRecord {
    let transaction: StoreKit.Transaction
    let evidence: String
    var handle: String { "apple:\(transaction.id)" }
  }
  private struct CurrentState {
    let entitlement: [String: Any]
    let active: [String: NativeRecord]
    let unfinished: [String: NativeRecord]
  }
  private enum BridgeFailure: Error { case invalid, unavailable }

  static func register(with registrar: FlutterPluginRegistrar) {
    let bridge = CommercePlatform()
    bridge.registrar = registrar
    let channel = FlutterMethodChannel(
      name: "video_converter/commerce", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(bridge, channel: channel)
    let events = FlutterEventChannel(
      name: "video_converter/commerce_events", binaryMessenger: registrar.messenger())
    events.setStreamHandler(bridge)
    Task { @MainActor in bridge.startListener() }
  }

  deinit { listener?.cancel() }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    Task { @MainActor in
      let writesStore = ["purchase", "restore", "completeDelivery", "manageSubscriptions"].contains(call.method)
      guard !writesStore || !operating else {
        result(FlutterError(code: "commerce_busy", message: "Store operation in progress", details: nil))
        return
      }
      if writesStore { operating = true }
      defer { if writesStore { operating = false } }
      do {
        switch call.method {
        case "loadCatalog": result(await loadCatalog())
        case "purchase": result(try await purchase(call.arguments))
        case "queryCurrentPurchases":
          let state = try await currentState()
          result(["availability": "available", "purchases": state.active.values
            .sorted { $0.handle < $1.handle }.map { update($0) }])
        case "restore":
          try requireForeground()
          try await AppStore.sync() // Only the user's explicit Restore action.
          let state = try await currentState()
          result(state.active.values.sorted { $0.handle < $1.handle }
            .map { update($0, status: "restored") })
        case "refreshEntitlement": result(try await reconciliation())
        case "verifyPurchase":
          let request = try dictionary(call.arguments)
          let state = try await currentState()
          _ = try await exactRecord(request, state: state)
          result(reconciliation(state))
        case "completeDelivery":
          try await complete(call.arguments)
          result(nil)
        case "manageSubscriptions":
          let scene = try foregroundScene()
          try await AppStore.showManageSubscriptions(in: scene)
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch {
        // Never expose native errors, JWS, account information or product tokens.
        switch call.method {
        case "purchase": result(["status": "unavailable"])
        case "loadCatalog": result(["availability": "unavailable", "products": []])
        case "queryCurrentPurchases": result(["availability": "unavailable", "purchases": []])
        case "refreshEntitlement", "verifyPurchase":
          result(["entitlement": entitlement("unavailable"), "deliveries": []])
        default:
          result(FlutterError(code: "commerce_unavailable", message: "Store operation unavailable", details: nil))
        }
      }
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    Task { @MainActor in
      sink = events
      for key in buffered.keys.sorted() { if let event = buffered[key] { events(event) } }
      buffered.removeAll()
      await replayUnfinished()
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    Task { @MainActor in sink = nil }
    return nil
  }

  @MainActor private func startListener() {
    guard listener == nil else { return }
    listener = Task { @MainActor [weak self] in
      for await verification in StoreKit.Transaction.updates {
        guard !Task.isCancelled, let self = self else { return }
        do { self.emit(try self.record(verification)) }
        catch { self.emitUnavailable() }
      }
    }
    Task { @MainActor [weak self] in await self?.replayUnfinished() }
  }

  @MainActor private func replayUnfinished() async {
    for await verification in StoreKit.Transaction.unfinished {
      do { emit(try record(verification)) }
      catch { emitUnavailable() }
    }
  }

  @MainActor private func emit(_ record: NativeRecord) {
    let event = update(record, status: record.transaction.revocationDate == nil ? "purchased" : "revoked")
    if let sink = sink { sink(event) }
    else { buffered[record.handle] = event }
  }

  @MainActor private func emitUnavailable() {
    let event: [String: Any] = ["status": "unavailable"]
    if let sink = sink { sink(event) }
    else { buffered["unavailable"] = event }
  }

  @MainActor private func record(_ verification: VerificationResult<StoreKit.Transaction>) throws -> NativeRecord {
    guard case .verified(let transaction) = verification,
      Self.identifiers.contains(transaction.productID),
      transaction.appBundleID == Bundle.main.bundleIdentifier,
      transaction.productType == (transaction.productID == Self.identifiers[2] ? .nonConsumable : .autoRenewable)
    else { throw BridgeFailure.unavailable }
    let value = NativeRecord(transaction: transaction, evidence: verification.jwsRepresentation)
    observed[value.handle] = value
    return value
  }

  @MainActor private func loadProducts(_ supplied: [Product]? = nil) async throws {
    let values: [Product]
    if let supplied = supplied { values = supplied }
    else { values = try await Product.products(for: Self.identifiers) }
    guard values.count == Self.identifiers.count else {
      products.removeAll()
      throw BridgeFailure.unavailable
    }
    var next: [String: Product] = [:]
    for value in values {
      guard Self.identifiers.contains(value.id), next[value.id] == nil else { throw BridgeFailure.invalid }
      if value.id == Self.identifiers[2] {
        guard value.type == .nonConsumable else { throw BridgeFailure.invalid }
      } else {
        guard value.type == .autoRenewable, let info = value.subscription,
          info.subscriptionPeriod.value == 1,
          info.subscriptionPeriod.unit == (value.id == Self.identifiers[0] ? .month : .year)
        else { throw BridgeFailure.invalid }
      }
      next[value.id] = value
    }
    guard next[Self.identifiers[0]]?.subscription?.subscriptionGroupID ==
      next[Self.identifiers[1]]?.subscription?.subscriptionGroupID,
      next[Self.identifiers[0]]?.subscription?.groupLevel ==
      next[Self.identifiers[1]]?.subscription?.groupLevel else { throw BridgeFailure.invalid }
    products = next
  }

  @MainActor private func loadCatalog() async -> [String: Any] {
    do {
      // An empty native result means these planned IDs are not configured for
      // this app/storefront. No placeholder prices or fake available products.
      let values = try await Product.products(for: Self.identifiers)
      if values.isEmpty {
        products.removeAll()
        displayedProducts.removeAll()
        catalogStorefrontID = nil
        return ["availability": "unconfigured", "products": []]
      }
      try await loadProducts(values)
      guard let storefront = await Storefront.current else { throw BridgeFailure.unavailable }
      displayedProducts = products
      catalogStorefrontID = storefront.id
      return ["availability": "available", "products": Self.identifiers.compactMap { id -> [String: Any]? in
        guard let product = products[id] else { return nil }
        var row = selection(id)
        row["title"] = product.displayName
        row["localizedPrice"] = product.displayPrice
        return row
      }]
    } catch {
      products.removeAll()
      displayedProducts.removeAll()
      catalogStorefrontID = nil
      return ["availability": "unavailable", "products": []]
    }
  }

  @MainActor private func selection(_ id: String) -> [String: Any] {
    let lifetime = id == Self.identifiers[2]
    return ["selectionId": lifetime ? "lifetime" : (id == Self.identifiers[0] ? "month" : "year"),
      "platform": "apple", "productId": id, "kind": lifetime ? "nonConsumable" : "subscription",
      "period": lifetime ? NSNull() : (id == Self.identifiers[0] ? "month" : "year")]
  }

  @MainActor private func validateSelection(_ args: [String: Any]) throws -> String {
    guard let id = args["productId"] as? String, Self.identifiers.contains(id) else { throw BridgeFailure.invalid }
    let expected = selection(id)
    for (key, value) in expected {
      guard let actual = args[key], NSObjectEqual(actual, value) else { throw BridgeFailure.invalid }
    }
    let keys = Set(expected.keys).union(["basePlanId", "offerId", "offerToken"])
    guard Set(args.keys).isSubset(of: keys),
      ["basePlanId", "offerId", "offerToken"].allSatisfy({ args[$0] == nil || args[$0] is NSNull })
    else { throw BridgeFailure.invalid }
    return id
  }

  @MainActor private func purchase(_ arguments: Any?) async throws -> [String: Any] {
    let id = try validateSelection(dictionary(arguments))
    try requireForeground()
    guard let displayed = displayedProducts[id], let quotedStorefront = catalogStorefrontID,
      let currentStorefront = await Storefront.current, currentStorefront.id == quotedStorefront
    else { throw BridgeFailure.unavailable }
    try await loadProducts()
    guard let fresh = products[id], fresh.displayPrice == displayed.displayPrice,
      fresh.displayName == displayed.displayName, fresh.price == displayed.price
    else { throw BridgeFailure.unavailable } // Reload the offer; never silently change a displayed quote.
    let state = try await currentState()
    guard !state.active.values.contains(where: { $0.transaction.productType == .nonConsumable }),
      !(id == Self.identifiers[2] && !state.active.isEmpty)
    else { throw BridgeFailure.unavailable }
    try requireForeground()
    guard let checkoutStorefront = await Storefront.current,
      checkoutStorefront.id == quotedStorefront else { throw BridgeFailure.unavailable }
    // Use the immutable Product whose displayed quote was checked above;
    // concurrent read-only catalog refreshes must not replace checkout's object.
    switch try await fresh.purchase() {
    case .success(let verification): return update(try record(verification))
    case .pending: return ["status": "pending"]
    case .userCancelled: return ["status": "canceled"]
    @unknown default: return ["status": "unavailable"]
    }
  }

  @MainActor private func currentState() async throws -> CurrentState {
    let now = Date()
    var active: [String: NativeRecord] = [:]
    var winning: [String: Any]?
    var subscriptions: [NativeRecord] = []
    for await verification in StoreKit.Transaction.currentEntitlements {
      let value = try record(verification)
      guard value.transaction.revocationDate == nil, !value.transaction.isUpgraded else { continue }
      if value.transaction.productType == .nonConsumable {
        active[value.handle] = value
        winning = entitlement("active", kind: "nonConsumable", now: now)
      } else { subscriptions.append(value) }
    }
    if winning != nil {
      // StoreKit's verified current-entitlement sequence still identifies the
      // other owned subscriptions. Lifetime wins Pro even if loading additional
      // subscription renewal detail would require an unavailable store request.
      for value in subscriptions { active[value.handle] = value }
    }
    if !subscriptions.isEmpty && winning == nil {
      if products.isEmpty { try await loadProducts() }
      for value in subscriptions {
        guard let subscription = products[value.transaction.productID]?.subscription else { throw BridgeFailure.unavailable }
        var matched = false
        for status in try await subscription.status {
          let checked = try record(status.transaction)
          guard checked.transaction.id == value.transaction.id else { continue }
          guard case .verified(let renewal) = status.renewalInfo,
            renewal.currentProductID == value.transaction.productID,
            let expires = value.transaction.expirationDate else { throw BridgeFailure.unavailable }
          let row: [String: Any]
          if status.state == .subscribed && expires > now {
            row = entitlement("active", kind: "subscription", expires: expires, state: "subscribed", now: now)
          } else if status.state == .inGracePeriod, let grace = renewal.gracePeriodExpirationDate,
            grace > now, grace > expires {
            row = entitlement("active", kind: "subscription", expires: expires, state: "inGracePeriod", grace: grace, now: now)
          } else { continue }
          matched = true
          active[value.handle] = value
          if winning == nil { winning = row }
        }
        // A stale/inconsistent status cannot be treated as a successful empty query.
        guard matched else { throw BridgeFailure.unavailable }
      }
    }
    var unfinished: [String: NativeRecord] = [:]
    for await verification in StoreKit.Transaction.unfinished {
      let value = try record(verification)
      unfinished[value.handle] = value
    }
    if winning == nil {
      var inactive = "none"
      for id in Self.identifiers {
        if let latest = await StoreKit.Transaction.latest(for: id) {
          let value = try record(latest)
          if value.transaction.revocationDate != nil { inactive = "revoked"; break }
          if let expires = value.transaction.expirationDate, expires <= now { inactive = "expired" }
        }
      }
      winning = entitlement(inactive, now: now)
    }
    return CurrentState(entitlement: winning!, active: active, unfinished: unfinished)
  }

  @MainActor private func reconciliation() async throws -> [String: Any] {
    reconciliation(try await currentState())
  }

  @MainActor private func reconciliation(_ state: CurrentState) -> [String: Any] {
    let deliveries: [[String: Any]] = state.unfinished.values.sorted { $0.handle < $1.handle }.compactMap { value in
      guard let current = state.active[value.handle], current.evidence == value.evidence else { return nil }
      return ["update": update(value), "product": ownershipProduct(value.transaction.productID)]
    }
    return ["entitlement": state.entitlement, "deliveries": deliveries]
  }

  @MainActor private func exactRecord(_ request: [String: Any], state: CurrentState) async throws -> NativeRecord {
    guard let handle = request["transactionHandle"] as? String,
      let evidence = request["verificationEvidence"] as? String,
      let status = request["status"] as? String,
      ["purchased", "restored", "revoked", "refunded"].contains(status),
      let native = state.active[handle] ?? state.unfinished[handle] ?? observed[handle],
      native.evidence == evidence else { throw BridgeFailure.invalid }
    return native
  }

  @MainActor private func complete(_ arguments: Any?) async throws {
    let args = try dictionary(arguments)
    guard args["action"] as? String == "finishAppleTransaction" else { throw BridgeFailure.invalid }
    let request = try dictionary(args["update"])
    guard let status = request["status"] as? String, ["purchased", "restored"].contains(status) else { throw BridgeFailure.invalid }
    let product = try dictionary(args["product"])
    guard let id = product["productId"] as? String,
      Self.identifiers.contains(id), product.count == 3,
      product["platform"] as? String == "apple",
      product["kind"] as? String == (id == Self.identifiers[2] ? "nonConsumable" : "subscription")
    else { throw BridgeFailure.invalid }
    let state = try await currentState()
    let native = try await exactRecord(request, state: state)
    guard native.transaction.productID == id,
      let current = state.active[native.handle], current.evidence == native.evidence
    else { throw BridgeFailure.invalid }
    // A repeated response after StoreKit already finished is idempotent. The
    // same verified current transaction is still required; no persisted flag.
    if let unfinished = state.unfinished[native.handle] {
      guard unfinished.evidence == native.evidence else { throw BridgeFailure.invalid }
      await unfinished.transaction.finish()
    }
    observed.removeValue(forKey: native.handle)
    buffered.removeValue(forKey: native.handle)
  }

  @MainActor private func ownershipProduct(_ id: String) -> [String: Any] {
    ["platform": "apple", "productId": id,
      "kind": id == Self.identifiers[2] ? "nonConsumable" : "subscription"]
  }

  @MainActor private func update(_ record: NativeRecord, status: String = "purchased") -> [String: Any] {
    ["status": status, "transactionHandle": record.handle, "verificationEvidence": record.evidence]
  }

  @MainActor private func entitlement(_ status: String, kind: String? = nil,
    expires: Date? = nil, state: String? = nil, grace: Date? = nil, now: Date = Date()) -> [String: Any] {
    ["status": status, "source": status == "unavailable" ? "unavailable" : "platformCurrent",
      "platform": "apple", "kind": kind.map { $0 as Any } ?? NSNull(),
      "checkedAtMs": Int64(now.timeIntervalSince1970 * 1000),
      "storeExpiresAtMs": expires.map { Int64($0.timeIntervalSince1970 * 1000) as Any } ?? NSNull(),
      "subscriptionState": state.map { $0 as Any } ?? NSNull(),
      "graceExpiresAtMs": grace.map { Int64($0.timeIntervalSince1970 * 1000) as Any } ?? NSNull()]
  }

  @MainActor private func foregroundScene() throws -> UIWindowScene {
    guard UIApplication.shared.applicationState == .active, let root = registrar?.viewController,
      let scene = root.viewIfLoaded?.window?.windowScene,
      scene.activationState == .foregroundActive,
      root.presentedViewController == nil else { throw BridgeFailure.unavailable }
    return scene
  }
  @MainActor private func requireForeground() throws { _ = try foregroundScene() }
  private func dictionary(_ value: Any?) throws -> [String: Any] {
    guard let value = value as? [String: Any] else { throw BridgeFailure.invalid }
    return value
  }
  private func NSObjectEqual(_ left: Any, _ right: Any) -> Bool {
    guard let left = left as? NSObject, let right = right as? NSObject else { return false }
    return left == right
  }
}
