import XCTest
import StoreKit
import StoreKitTest

/// LOCAL StoreKitTest only. Never a live sandbox/App Store purchase claim.
/// Root must build normal main Debug with CLIPSAIL_BILLING_ENABLED=true and run
/// ONLY this selector, serially, on a NEW owned empty simulator. No media input.
final class CommerceStoreKitLocalUITests: XCTestCase {
  private let monthly = "app.clipsail.converter.pro.monthly"
  private let lifetime = "app.clipsail.converter.pro.lifetime"
  private var session: SKTestSession?
  private var app: XCUIApplication?
  private enum Failure: Error { case assertion }

  override func setUpWithError() throws {
    continueAfterFailure = false
    #if !DEBUG
    throw XCTSkip("Local StoreKitTest requires a Debug UI test bundle")
    #else
    let environment = ProcessInfo.processInfo.environment
    guard environment["CLIPSAIL_COMMERCE_LOCAL_TEST"] == "new-owned-empty-simulator-v1",
      let expected = environment["CLIPSAIL_COMMERCE_SIMULATOR_UDID"], !expected.isEmpty,
      environment["SIMULATOR_UDID"] == expected,
      let bundle = environment["CLIPSAIL_COMMERCE_TARGET_BUNDLE"],
      ["com.example.videoConverter", "app.clipsail.converter"].contains(bundle)
    else { throw XCTSkip("Explicit Root-owned empty simulator binding required before StoreKitTest") }
    let resource = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "newCommerceLocal", withExtension: "storekit"))
    let configuration = try SKTestSession(contentsOf: resource)
    // Do not delete any pre-existing local test transactions. Root supplies an
    // isolated simulator and this case refuses a nonempty testing environment.
    XCTAssertTrue(configuration.allTransactions().isEmpty, "Expected new empty local test session")
    guard configuration.allTransactions().isEmpty else { throw Failure.assertion }
    configuration.resetToDefaultState()
    configuration.clearTransactions() // Only the independently empty LOCAL session.
    configuration.disableDialogs = true
    configuration.askToBuyEnabled = false
    configuration.interruptedPurchasesEnabled = false
    configuration.storefront = "USA"
    configuration.locale = Locale(identifier: "en_US")
    // Exercise the signed paid-through boundary. On iOS 27.2 forcing expiry
    // can change SKTestTransaction while StoreKit still serves the old receipt.
    configuration.timeRate = .oneRenewalEveryMinute
    session = configuration
    let target = XCUIApplication(bundleIdentifier: bundle)
    target.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app = target
    #endif
  }

  override func tearDownWithError() throws {
    app?.terminate()
    // Preserve actual local transaction records for Root's independent review.
    // No transaction deletion, refund or session reset on success/failure.
  }

  func testLocalMonthlyExpiryLifetimeAndRestore() throws {
    let app = try XCTUnwrap(app)
    let session = try XCTUnwrap(session)
    app.launch()
    let settings = try settingsTab()
    settings.tap()
    let pro = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "ClipSail Pro")).firstMatch
    try ready(pro, "normal Settings Pro entry")
    pro.tap()
    try awaitOffer("Monthly Pro", price: "$0.99 per month · auto-renews")
    try awaitOffer("Annual Pro", price: "$5.99 per year · auto-renews")
    try awaitOffer("Lifetime Pro", price: "$11.99 once · no recurring charge")
    XCTAssertFalse(text("Pro subscription is active.").exists)
    XCTAssertFalse(text("Lifetime Pro is active.").exists)
    let subscribe = app.buttons["Subscribe · $0.99 per month"]
    try reveal(subscribe)
    try ready(subscribe, "explicit monthly purchase")
    attach("local-catalog-no-purchases")
    XCTAssertTrue(session.allTransactions().isEmpty)
    subscribe.tap() // Genuine app UI; never session.buyProduct injection.
    try reveal(text("Save repeated work"), upward: false)
    try awaitText("Pro subscription is active.")
    try wait("one native local monthly transaction") {
      let rows = session.allTransactions()
      return rows.count == 1 && rows[0].productIdentifier == self.monthly && rows[0].state == .purchased
    }
    let monthlyRow = try XCTUnwrap(session.allTransactions().first)
    XCTAssertNil(monthlyRow.cancelDate)
    XCTAssertTrue(monthlyRow.autoRenewingEnabled)
    let paidThrough = try XCTUnwrap(monthlyRow.expirationDate)
    XCTAssertGreaterThan(paidThrough, Date())
    try nativeFacts("monthly-active")

    // Public StoreKitTest API exists in the current SDK. Cancellation stops only
    // renewal; the actual paid-through transaction must still be entitled.
    try session.disableAutoRenewForTransaction(identifier: monthlyRow.identifier)
    try wait("native local renewal disabled without expiry") {
      guard let row = session.allTransactions().first else { return false }
      return !row.autoRenewingEnabled && row.expirationDate.map { $0 > Date() } == true
    }
    try restore(expectedStatus: "Purchases checked. Pro is available. Return to your task and choose Start when ready.",
      expectedCurrent: "Pro subscription is active.")
    try reveal(text("Save repeated work"), upward: false)
    try awaitText("Pro subscription is active.")
    let lifetimeChoice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Lifetime Pro")).firstMatch
    try reveal(lifetimeChoice, upward: false)
    try ready(lifetimeChoice, "lifetime offer selection while subscribed")
    lifetimeChoice.tap()
    try awaitText("Your current subscription already covers Pro. Manage it before buying lifetime.")
    let buy = app.buttons["Buy lifetime · $11.99"]
    try reveal(buy)
    try wait("lifetime buy disabled while paid-through subscription is active") { buy.exists && !buy.isEnabled }
    XCTAssertEqual(session.allTransactions().count, 1)
    try nativeFacts("renewal-canceled-lifetime-blocked")
    attach("subscription-covers-lifetime")

    XCTAssertGreaterThan(paidThrough, Date(), "Lifetime must be blocked during the paid period")
    try wait("original monthly paid period elapsed", timeout: 90) { Date() >= paidThrough }
    let rows = session.allTransactions()
    XCTAssertEqual(rows.count, 1)
    let expired = try XCTUnwrap(rows.first)
    XCTAssertEqual(expired.identifier, monthlyRow.identifier)
    XCTAssertEqual(expired.expirationDate, paidThrough)
    XCTAssertFalse(expired.autoRenewingEnabled)
    try nativeFacts("monthly-paid-period-elapsed")
    XCUIDevice.shared.press(.home)
    app.activate() // Normal lifecycle reconciliation, not a test-only app grant.
    try restore(expectedStatus: "Purchases checked. Your Pro subscription has ended. Your free tools and results remain available.",
      initialStatus: "Your Pro subscription has ended. Your free tools and results remain available.")
    try awaitText("Purchases checked. Your Pro subscription has ended. Your free tools and results remain available.")
    XCTAssertFalse(text("Pro subscription is active.").exists)
    XCTAssertFalse(text("Lifetime Pro is active.").exists)
    try reveal(lifetimeChoice, upward: false)
    try ready(lifetimeChoice, "lifetime choice after native expiry and cold restore")
    lifetimeChoice.tap()
    try reveal(buy)
    try ready(buy, "lifetime allowed only after native expiry")
    try nativeFacts("monthly-expired-no-active-Pro")
    buy.tap()
    try reveal(text("Save repeated work"), upward: false)
    try awaitText("Lifetime Pro is active.")
    try wait("one native monthly and one native lifetime, no extra purchases") {
      let rows = session.allTransactions()
      return rows.count == 2 && rows.filter { $0.productIdentifier == self.lifetime && $0.state == .purchased }.count == 1
    }
    let lifetimeRow = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == lifetime })
    XCTAssertNotEqual(lifetimeRow.identifier, monthlyRow.identifier)
    XCTAssertNil(lifetimeRow.expirationDate)
    XCTAssertNil(lifetimeRow.cancelDate)
    try reveal(buy)
    try wait("repeat lifetime disabled") { buy.exists && !buy.isEnabled }
    let beforeRestore = session.allTransactions().map { $0.identifier }.sorted()
    try restore(expectedStatus: "Purchases checked. Pro is available. Return to your task and choose Start when ready.",
      expectedCurrent: "Lifetime Pro is active.")
    try reveal(text("Save repeated work"), upward: false)
    try awaitText("Lifetime Pro is active.")
    XCTAssertEqual(session.allTransactions().map { $0.identifier }.sorted(), beforeRestore)
    try reveal(lifetimeChoice, upward: false)
    try ready(lifetimeChoice, "lifetime choice after cold restore")
    lifetimeChoice.tap()
    try reveal(buy)
    try wait("restore does not reopen lifetime checkout") { buy.exists && !buy.isEnabled }
    try nativeFacts("lifetime-active-restore-idempotent")
    attach("local-lifetime-active")
  }

  private func settingsTab() throws -> XCUIElement {
    // CupertinoTabBar exposes this tab as Other on the retained LOCAL001 UI.
    // Match the actual bottom tab by exact label and geometry, without a role
    // assumption or fallback to an arbitrary first match.
    func candidates() -> [XCUIElement] {
      let bounds = app!.frame
      return app!.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "Settings"))
        .allElementsBoundByIndex.filter { element in
          let frame = element.frame
          return element.exists && element.isEnabled && element.isHittable &&
            !frame.isEmpty && bounds.contains(frame) &&
            frame.minY > bounds.minY + bounds.height * 0.75
        }
    }
    try wait("one exact enabled visible bottom Settings tab", timeout: 60) { candidates().count == 1 }
    let matches = candidates()
    guard matches.count == 1, let tab = matches.first else {
      retainFailure("Settings tab changed after readiness")
      XCTFail("Expected one exact enabled visible bottom Settings tab")
      throw Failure.assertion
    }
    return tab
  }

  private func text(_ label: String) -> XCUIElement {
    app!.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
  }
  private func awaitOffer(_ title: String, price: String) throws {
    let row = app!.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    try wait("exact native fixture price owned by offer " + title) {
      guard row.exists else { return false }
      let lines = row.label.components(separatedBy: .newlines)
      let exactPrice = lines.contains(price) || row.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", price)).count == 1
      return lines.contains(title) && exactPrice
    }
  }
  private func awaitText(_ label: String) throws {
    try wait("exact UI text: " + label) { self.text(label).exists }
  }
  private func ready(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 30) throws {
    try wait(label, timeout: timeout) { element.exists && element.isEnabled && element.isHittable }
  }
  private func reveal(_ element: XCUIElement, upward: Bool = true) throws {
    for _ in 0..<8 {
      if element.exists && element.isHittable { return }
      if upward { app!.swipeUp() } else { app!.swipeDown() }
    }
    guard element.exists && element.isHittable else {
      retainFailure("Unable to reveal " + element.description)
      XCTFail("Expected revealed element to exist and be hittable")
      throw Failure.assertion
    }
  }
  private func wait(_ label: String, timeout: TimeInterval = 45, _ predicate: @escaping () -> Bool) throws {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
    let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
    guard result == .completed else {
      retainFailure("Timed out: " + label)
      XCTAssertEqual(result, .completed, label)
      throw Failure.assertion
    }
  }
  private func restore(expectedStatus: String, expectedCurrent: String? = nil,
    initialStatus: String? = nil) throws {
    // A fresh normal app process must query native current state. An old active
    // label or enabled button from before the tap is never completion evidence.
    app!.terminate()
    app!.launch()
    let settings = try settingsTab()
    settings.tap()
    let pro = app!.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "ClipSail Pro")).firstMatch
    try ready(pro, "cold normal Pro entry")
    pro.tap()
    try awaitOffer("Monthly Pro", price: "$0.99 per month · auto-renews")
    try wait("fresh initial native query idle before explicit Restore") {
      let refresh = self.app!.buttons["Refresh store offers"]
      return refresh.exists && refresh.isEnabled && !self.text("Checking with your store…").exists
    }
    if let initialStatus = initialStatus { try awaitText(initialStatus) }
    if let expectedCurrent = expectedCurrent {
      try awaitText(expectedCurrent) // New native response after process restart.
    } else {
      XCTAssertFalse(text("Pro subscription is active.").exists)
      XCTAssertFalse(text("Lifetime Pro is active.").exists)
    }
    let restore = app!.buttons["Restore purchases"]
    try reveal(restore)
    try ready(restore, "explicit Restore purchases in fresh process")
    XCTAssertFalse(text(expectedStatus).exists, "Restore completion text must not predate this tap")
    restore.tap()
    // This exact status was absent before the tap in a newly launched process;
    // it is emitted only after controller/native restore reconciliation returns.
    try wait("fresh explicit restore response completed") {
      let refresh = self.app!.buttons["Refresh store offers"]
      return self.text(expectedStatus).exists && refresh.exists && refresh.isEnabled &&
        !self.text("Checking with your store…").exists
    }
  }

  private func retainFailure(_ label: String) {
    // Attach BEFORE the failing assertion: continueAfterFailure is false.
    let hierarchy = XCTAttachment(string: label + "\n" + app!.debugDescription)
    hierarchy.name = "failure-accessibility-" + label
    hierarchy.lifetime = .keepAlways
    add(hierarchy)
    attach("failure-screen-" + label)
  }

  private func attach(_ label: String) {
    let image = XCTAttachment(screenshot: app!.screenshot())
    image.name = label; image.lifetime = .keepAlways; add(image)
  }
  private func nativeFacts(_ phase: String) throws {
    let rows: [[String: Any]] = session!.allTransactions().map { row in
      ["identifier": row.identifier, "originalIdentifier": row.originalTransactionIdentifier,
       "productId": row.productIdentifier, "stateRawValue": row.state.rawValue,
       "autoRenewingEnabled": row.autoRenewingEnabled,
       "purchaseMs": Int64(row.purchaseDate.timeIntervalSince1970 * 1000),
       "expiryMs": row.expirationDate.map { Int64($0.timeIntervalSince1970 * 1000) as Any } ?? NSNull(),
       "cancelMs": row.cancelDate.map { Int64($0.timeIntervalSince1970 * 1000) as Any } ?? NSNull()]
    }
    let record: [String: Any] = ["phase": phase, "localStoreKitTestOnly": true,
      "liveSandboxQualified": false, "finishedStateExposedBySKTestTransaction": false,
      "transactionFacts": rows]
    let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = "local-storekit-" + phase; attachment.lifetime = .keepAlways; add(attachment)
  }
}

/// Read-only diagnostic continuation of the retained failed LOCAL002 session.
/// This is not the empty-session journey and cannot qualify a purchase flow.
final class CommerceStoreKitLocalContinuationUITests: XCTestCase {
  private let ownedUDID = "F842D5A8-B9A5-41E7-89A6-0BE5AD23672A"
  private var session: SKTestSession?
  private var app: XCUIApplication?
  private enum Failure: Error { case assertion }

  override func setUpWithError() throws {
    continueAfterFailure = false
    #if !DEBUG
    throw XCTSkip("LOCAL002 continuation requires Debug UI tests")
    #else
    let environment = ProcessInfo.processInfo.environment
    guard environment["CLIPSAIL_COMMERCE_LOCAL_DIAGNOSTIC"] == "retained-local002-readonly-v1",
      environment["CLIPSAIL_COMMERCE_SIMULATOR_UDID"] == ownedUDID,
      environment["SIMULATOR_UDID"] == ownedUDID,
      environment["CLIPSAIL_COMMERCE_TARGET_BUNDLE"] == "com.example.videoConverter"
    else { throw XCTSkip("Exact retained LOCAL002 simulator diagnostic permit required") }
    let resource = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "newCommerceLocal", withExtension: "storekit"))
    session = try SKTestSession(contentsOf: resource)
    // Inspect the existing session immediately. Do not reset, clear, configure,
    // inject a purchase, expire, cancel renewal, refund or delete transactions.
    try nativeFacts("retained-before-app-launch")
    let target = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    target.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app = target
    #endif
  }

  override func tearDownWithError() throws {
    app?.terminate()
    // Root preserves this original owned device/session and shuts it down.
  }

  func testRetainedLocal002ColdCurrentAndRefreshDiagnostic() throws {
    let app = try XCTUnwrap(app)
    app.terminate()
    app.launch()
    try wait("one exact bottom Settings tab", timeout: 60) { self.settingsTabs().count == 1 }
    let tabs = settingsTabs()
    guard tabs.count == 1, let settings = tabs.first else {
      snapshot("ambiguous-settings")
      XCTFail("Expected one exact bottom Settings tab")
      throw Failure.assertion
    }
    settings.tap()
    let pro = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "ClipSail Pro")).firstMatch
    try wait("normal Pro entry") { pro.exists && pro.isEnabled && pro.isHittable }
    pro.tap()
    let monthly = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Monthly Pro")).firstMatch
    try wait("cold normal Pro catalog visible") { monthly.exists && !self.checking() }
    snapshot("cold-normal-Pro-top")
    try nativeFacts("cold-normal-Pro-top")
    let refresh = app.buttons["Refresh store offers"]
    for _ in 0..<8 {
      if refresh.exists && refresh.isHittable { break }
      app.swipeUp()
    }
    try wait("cold Pro refresh control ready") {
      refresh.exists && refresh.isEnabled && refresh.isHittable && !self.checking()
    }
    snapshot("cold-normal-Pro-before-refresh")
    try nativeFacts("cold-normal-Pro-before-refresh")
    refresh.tap() // One normal customer Refresh; no Restore or checkout.
    // A post-tap idle UI snapshot is diagnostic only. A retained status label
    // cannot establish callback completion; no acceptance is inferred here.
    let earliestSnapshot = ProcessInfo.processInfo.systemUptime + 2
    try wait("post-refresh diagnostic UI idle") {
      ProcessInfo.processInfo.systemUptime >= earliestSnapshot &&
        refresh.exists && refresh.isEnabled && !self.checking()
    }
    snapshot("after-one-normal-refresh-controls")
    let heading = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Save repeated work")).firstMatch
    for _ in 0..<8 {
      if heading.exists && heading.isHittable { break }
      app.swipeDown()
    }
    snapshot("after-one-normal-refresh-top")
    try nativeFacts("after-one-normal-refresh")
  }

  private func settingsTabs() -> [XCUIElement] {
    let bounds = app!.frame
    return app!.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Settings"))
      .allElementsBoundByIndex.filter {
        $0.exists && $0.isEnabled && $0.isHittable && !$0.frame.isEmpty &&
          bounds.contains($0.frame) && $0.frame.minY > bounds.minY + bounds.height * 0.75
      }
  }
  private func checking() -> Bool {
    app!.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Checking with your store…")).firstMatch.exists
  }
  private func wait(_ label: String, timeout: TimeInterval = 45, _ predicate: @escaping () -> Bool) throws {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
    let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
    guard result == .completed else {
      snapshot("failure-" + label)
      try nativeFacts("failure-" + label)
      XCTAssertEqual(result, .completed, label)
      throw Failure.assertion
    }
  }
  private func snapshot(_ phase: String) {
    let hierarchy = XCTAttachment(string: app!.debugDescription)
    hierarchy.name = "local002-diagnostic-AX-" + phase
    hierarchy.lifetime = .keepAlways
    add(hierarchy)
    let image = XCTAttachment(screenshot: app!.screenshot())
    image.name = "local002-diagnostic-screen-" + phase
    image.lifetime = .keepAlways
    add(image)
  }
  private func nativeFacts(_ phase: String) throws {
    let rows: [[String: Any]] = session!.allTransactions().map { row in
      ["identifier": row.identifier, "originalIdentifier": row.originalTransactionIdentifier,
       "productId": row.productIdentifier, "stateRawValue": row.state.rawValue,
       "autoRenewingEnabled": row.autoRenewingEnabled,
       "purchaseMs": Int64(row.purchaseDate.timeIntervalSince1970 * 1000),
       "expiryMs": row.expirationDate.map { Int64($0.timeIntervalSince1970 * 1000) as Any } ?? NSNull(),
       "cancelMs": row.cancelDate.map { Int64($0.timeIntervalSince1970 * 1000) as Any } ?? NSNull()]
    }
    let data = try JSONSerialization.data(withJSONObject: ["phase": phase,
      "diagnosticOnly": true, "purchaseJourneyQualified": false,
      "liveSandboxQualified": false, "finishedStateExposedBySKTestTransaction": false,
      "transactionFacts": rows] as [String: Any], options: [.sortedKeys])
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = "local002-diagnostic-native-" + phase
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
