import XCTest

/// Runs only against a host-preflighted simulator and exact generated fixture.
/// The host preserves private bytes, seeds once, verifies receipts/hashes and
/// asserts no new job/export after the finalized named XCTest cases.
final class InboundSharingUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
  private let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
  private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
  private var stem = ""

  override func setUpWithError() throws {
    continueAfterFailure = false
    let environment = ProcessInfo.processInfo.environment
    guard let name = environment["PHASE2_INBOUND_SIMULATOR_NAME"],
      let fixture = environment["PHASE2_INBOUND_FIXTURE_STEM"],
      name.hasPrefix("ClipSail-"),
      fixture.range(of: "^Phase2-Inbound-[a-z0-9-]{8,80}$", options: .regularExpression) != nil else {
      throw XCTSkip("Requires the host-preflighted owned simulator and unique synthetic fixture")
    }
    XCTAssertEqual(environment["SIMULATOR_DEVICE_NAME"], name)
    stem = fixture
    // Refresh the local Files provider registration after a host app update,
    // then each cold case explicitly terminates before delivering anything.
    app.launch()
    awaitLoadedLibrary()
    app.terminate()
  }

  private func matching(_ application: XCUIApplication, _ text: String) -> XCUIElement {
    application.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }
  private func capture(_ name: String, _ application: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: application.screenshot())
    attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
  }
  private func observed(_ explanation: String, timeout: TimeInterval,
    _ predicate: @escaping () -> Bool) {
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed,
      explanation + "\n" + app.debugDescription)
  }
  private func awaitLoadedLibrary() {
    // This host-preflighted baseline contains saved jobs. During initialization
    // Home's temporary entry points can disappear or become a saved-result row.
    // Reuse the qualified shell's stable, loaded toolbar criterion; never tap it.
    let deadline = Date().addingTimeInterval(60)
    var priorBounds: CGRect?
    while Date() < deadline {
      let actions = app.buttons.matching(NSPredicate(format: "label == %@", "Add media"))
        .allElementsBoundByIndex.filter {
          $0.isEnabled && $0.isHittable && $0.frame.minY >= app.frame.minY &&
            $0.frame.maxY < app.frame.minY + app.frame.height * 0.25
        }
      if !matching(app, "Loading saved jobs").exists && actions.count == 1 {
        if priorBounds == actions[0].frame { return }
        priorBounds = actions[0].frame
      } else {
        priorBounds = nil
      }
      Thread.sleep(forTimeInterval: 0.3)
    }
    capture("inbound-loaded-library-not-ready", app)
    XCTFail("Stable loaded Library toolbar required\n" + app.debugDescription)
  }
  private func settingsTab() -> XCUIElement {
    let tabs = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Settings"))
      .allElementsBoundByIndex.filter {
        $0.isEnabled && $0.isHittable &&
          $0.frame.minY > app.frame.minY + app.frame.height * 0.75
      }
    XCTAssertEqual(tabs.count, 1, "Expected one actual bottom Settings tab\n" + app.debugDescription)
    return tabs.first ?? app.buttons["Settings"].firstMatch
  }
  private func awaitReturnedLibrary() {
    // The cold002 screenshot shows an Import canceled banner pushing the
    // Library toolbar below the upper quarter. Verify the actual route/content
    // and a stable unique action instead of cold-start geometry. Never tap it.
    let deadline = Date().addingTimeInterval(60)
    var priorBounds: CGRect?
    while Date() < deadline {
      let actions = app.buttons.matching(NSPredicate(format: "label == %@", "Add media"))
        .allElementsBoundByIndex.filter { $0.isEnabled && $0.isHittable }
      let selectedLibrary = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "Library"))
        .allElementsBoundByIndex.filter { $0.isSelected && $0.isHittable }
      let search = app.textFields["Search"].firstMatch
      if !matching(app, "Loading saved jobs").exists &&
        !matching(app, "What would you like to do?").exists &&
        selectedLibrary.count == 1 && search.exists && search.isHittable && actions.count == 1 {
        if priorBounds == actions[0].frame {
          XCTAssertFalse(matching(app, "Import canceled.").exists,
            "A committed shared source must not reappear as a canceled handoff\n" + app.debugDescription)
          capture("inbound-review-dismissed-retained-library", app)
          return
        }
        priorBounds = actions[0].frame
      } else {
        priorBounds = nil
      }
      Thread.sleep(forTimeInterval: 0.3)
    }
    capture("inbound-returned-library-not-ready", app)
    XCTFail("Loaded selected Library with Search and unique stable Add media required\n" + app.debugDescription)
  }
  /// NativeUiIds.configureRoute on the persistent Setup title, any role.
  private func setupRoute() -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "clipsail.route.configure").firstMatch
  }
  /// Enabled sticky Start: the current input's NativeUiIds.input(attempt,
  /// "start"). The encoded attempt never contains a dot, so ".start" is exact
  /// and cannot match the separate ".start-reason" line.
  private func stickyStarts() -> [XCUIElement] {
    app.descendants(matching: .any).matching(NSPredicate(
      format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@ AND label == %@",
      "clipsail.input.id-", ".start", "Convert to MP4"))
      .allElementsBoundByIndex.filter {
        $0.isEnabled && $0.isHittable &&
          $0.frame.minY > app.frame.minY + app.frame.height * 0.65
      }
  }
  private func explicitVideoStart() -> XCUIElement {
    // The chooser row and sticky Start share a name. Require the chooser to be
    // gone and the current Setup route before selecting its bottom Start once.
    XCTAssertTrue(setupRoute().waitForExistence(timeout: 30), app.debugDescription)
    observed("Shared chooser dismissed before explicit Start", timeout: 10) {
      !self.matching(self.app, "What would you like to do?").exists
    }
    var starts: [XCUIElement] = []
    observed("Unique enabled sticky Convert to MP4 Start", timeout: 20) {
      starts = self.stickyStarts()
      return starts.count == 1
    }
    return starts.first ?? app.buttons["Convert to MP4"].firstMatch
  }
  private func findFixtureInFiles() -> XCUIElement {
    files.terminate(); files.launch()
    let browse = files.tabBars.buttons["Browse"]
    XCTAssertTrue(browse.waitForExistence(timeout: 15), files.debugDescription)
    browse.tap(); browse.tap()
    let cancelSearch = files.buttons["Cancel"].firstMatch
    if cancelSearch.exists { cancelSearch.tap() }
    let onMyPhone = files.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
    if !onMyPhone.waitForExistence(timeout: 3) {
      let back = files.navigationBars.buttons["Browse"].firstMatch
      if back.exists { back.tap() }
    }
    XCTAssertTrue(onMyPhone.waitForExistence(timeout: 10), files.debugDescription)
    onMyPhone.tap()
    let folder = files.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "ClipSail Dev")).firstMatch
    XCTAssertTrue(folder.waitForExistence(timeout: 10), files.debugDescription); folder.tap()
    let candidates = files.cells.matching(NSPredicate(format: "label BEGINSWITH %@", stem))
    XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 15), files.debugDescription)
    // Files can expose an outer search-result cell and its nested file cell.
    // Count leaf cells, never treat two distinct files as one synthetic source.
    let leaves = candidates.allElementsBoundByIndex.filter { $0.cells.count == 0 }
    XCTAssertEqual(leaves.count, 1, "Refuse ambiguous generated fixtures: \(files.debugDescription)")
    return leaves.first ?? candidates.firstMatch
  }
  private func openShareSheet(_ fixture: XCUIElement) {
    fixture.press(forDuration: 1)
    let share = files.buttons["Share"].firstMatch
    XCTAssertTrue(share.waitForExistence(timeout: 10), files.debugDescription)
    share.tap()
  }
  private func chooseShareExtension(in host: XCUIApplication) {
    var action = host.cells.matching(NSPredicate(format: "label IN %@", ["ClipSail", "ClipSail Dev"])).firstMatch
    if !action.waitForExistence(timeout: 8) {
      let more = host.cells.matching(NSPredicate(format: "label == %@", "More")).firstMatch
      XCTAssertTrue(more.waitForExistence(timeout: 8), host.debugDescription)
      more.tap()
      action = host.cells.matching(NSPredicate(format: "label IN %@", ["ClipSail", "ClipSail Dev"])).firstMatch
    }
    XCTAssertTrue(action.waitForExistence(timeout: 10), host.debugDescription)
    action.tap()
    let send = host.buttons["inbound-share-send-0"].firstMatch
    let remoteSend = system.buttons["inbound-share-send-0"].firstMatch
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in send.exists || remoteSend.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, host.debugDescription)
    if send.exists { send.tap() } else { remoteSend.tap() }
    let saved = matching(host, "Media saved for ClipSail")
    let remoteSaved = matching(system, "Media saved for ClipSail")
    let copied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in saved.exists || remoteSaved.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 60), .completed, host.debugDescription)
    capture("inbound-extension-private-copy-committed", host)
    let done = host.buttons["inbound-share-done"].firstMatch
    if done.exists { done.tap() } else {
      let remoteDone = system.buttons["inbound-share-done"].firstMatch
      XCTAssertTrue(remoteDone.exists, system.debugDescription); remoteDone.tap()
    }
  }
  private struct InboundConversionAudit {
    let run: String
    let fixtureSHA: String
    let sharedReview: URL
    let reviewedSetup: URL
  }
  private func freshInboundConversionAudit() throws -> InboundConversionAudit {
    let env = ProcessInfo.processInfo.environment
    guard env["PHASE2_INBOUND_CONVERT_PERMIT"] == "1",
      let run = env["PHASE2_INBOUND_CONVERT_RUN"],
      run.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil,
      let fixtureSHA = env["PHASE2_INBOUND_FIXTURE_SHA256"],
      fixtureSHA.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
      fixtureSHA != String(repeating: "0", count: 64),
      let path = env["PHASE2_INBOUND_CONVERT_ACK"], path.hasPrefix("/"),
      path.hasSuffix("/.build/phase2-inbound-current/" + run + "/ack.json"),
      !path.contains("/Containers/"), !path.hasPrefix("/private/var/mobile/")
      else { throw XCTSkip("Separate explicit conversion permit, nonce, fixture SHA and host audit path required before delivery") }
    let first = URL(fileURLWithPath: path)
    let second = first.deletingLastPathComponent().appendingPathComponent("reviewedSetup/ack.json")
    for url in [first, second] {
      var directory: ObjCBool = false
      let manager = FileManager.default
      guard url.standardizedFileURL.path == url.path,
        url.resolvingSymlinksInPath().path == url.path,
        manager.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &directory), directory.boolValue,
        !manager.fileExists(atPath: url.path),
        (try? manager.destinationOfSymbolicLink(atPath: url.path)) == nil
        else { throw XCTSkip("Both distinct canonical ACK files must be fresh absent in existing host-owned directories") }
    }
    // URL(fileURLWithPath:) can normalize input; reject noncanonical spelling too.
    guard first.path == path else { throw XCTSkip("Canonical absolute host ACK path required") }
    return InboundConversionAudit(run: run, fixtureSHA: fixtureSHA, sharedReview: first, reviewedSetup: second)
  }
  private func awaitInboundConversionAudit(_ audit: InboundConversionAudit, stage: String) -> Bool {
    let url = stage == "sharedReview" ? audit.sharedReview : audit.reviewedSetup
    guard !FileManager.default.fileExists(atPath: url.path),
      (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else {
      XCTFail("ACK must remain absent until its matching stage READY marker"); return false
    }
    let ready: [String: Any] = ["run": audit.run, "fixtureSHA": audit.fixtureSHA,
      "fixtureStem": stem, "stage": stage]
    guard let payload = try? JSONSerialization.data(withJSONObject: ready, options: [.sortedKeys]) else {
      XCTFail("Could not serialize inbound audit marker"); return false
    }
    capture("inbound-" + stage + "-before-host-audit", app)
    let state = XCTAttachment(string: app.debugDescription)
    state.name = "inbound-" + stage + "-before-host-audit-AX"; state.lifetime = .keepAlways; add(state)
    var line = Data("PHASE2_INBOUND_AUDIT_READY ".utf8)
    line.append(payload); line.append(Data("\n".utf8))
    // Runner stdout only; no app files or artificial encoder hold.
    FileHandle.standardOutput.write(line)
    var accepted: Data?
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      guard url.resolvingSymlinksInPath().path == url.path,
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
        attributes[.type] as? FileAttributeType == .typeRegular,
        let length = attributes[.size] as? NSNumber, length.intValue > 0, length.intValue <= 4096,
        let bytes = try? Data(contentsOf: url), bytes.count <= 4096,
        let object = try? JSONSerialization.jsonObject(with: bytes), let ack = object as? [String: Any],
        Set(ack.keys) == Set(["run", "fixtureSHA", "fixtureStem", "stage", "hostAuditPassed"]),
        ack["run"] as? String == audit.run, ack["fixtureSHA"] as? String == audit.fixtureSHA,
        ack["fixtureStem"] as? String == self.stem, ack["stage"] as? String == stage,
        let passed = ack["hostAuditPassed"] as? NSNumber,
        String(cString: passed.objCType) == "c", passed.boolValue
        else { return false }
      accepted = bytes; return true
    }, object: nil)
    let result = XCTWaiter.wait(for: [expectation], timeout: 30)
    guard result == .completed, let accepted = accepted else {
      capture("inbound-" + stage + "-host-audit-missing-or-invalid", app)
      XCTFail("Required nonce/source/stage-bound host audit ACK within 30 seconds"); return false
    }
    let attachment = XCTAttachment(data: accepted, uniformTypeIdentifier: "public.json")
    attachment.name = "inbound-" + stage + "-host-audit-ack"; attachment.lifetime = .keepAlways; add(attachment)
    return true
  }
  private func awaitReviewAndInspect(convert: Bool = false, audit: InboundConversionAudit? = nil) {
    app.activate()
    let ready = matching(app, "Shared media is ready to review.")
    XCTAssertTrue(ready.waitForExistence(timeout: 60), app.debugDescription)
    capture("inbound-private-receipt-ready", app)
    let review = app.buttons["Review"].firstMatch
    XCTAssertTrue(review.isEnabled, app.debugDescription); review.tap()
    XCTAssertTrue(matching(app, "What would you like to do?").waitForExistence(timeout: 30), app.debugDescription)
    XCTAssertTrue(matching(app, "Shared from another app").exists, app.debugDescription)
    capture("inbound-receipt-verified-task-review", app)
    if convert {
      guard let audit = audit else { XCTFail("Mandatory pre-delivery conversion audit permit missing"); return }
      guard awaitInboundConversionAudit(audit, stage: "sharedReview") else { return }
      guard matching(app, "What would you like to do?").exists,
        matching(app, "Shared from another app").exists else {
        XCTFail("Shared source review changed during host audit"); return
      }
      let task = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Convert to MP4")).firstMatch
      XCTAssertTrue(task.waitForExistence(timeout: 10), app.debugDescription); task.tap()
      let start = explicitVideoStart()
      capture("inbound-shared-setup-before-explicit-start", app)
      FileHandle.standardOutput.write(Data("PHASE2_INBOUND_EXPLICIT_SETUP_BEFORE_START\n".utf8))
      guard awaitInboundConversionAudit(audit, stage: "reviewedSetup") else { return }
      // Recheck current Setup and the same unique sticky Start after the audit.
      // Exactly one actual Start gesture. No retry after an uncertain outcome.
      guard setupRoute().exists,
        !matching(app, "What would you like to do?").exists,
        start.exists && start.isEnabled && start.isHittable,
        start.frame.minY > app.frame.minY + app.frame.height * 0.65 else {
        XCTFail("Reviewed Setup or explicit Start changed during host audit"); return
      }
      guard stickyStarts().count == 1 else { XCTFail("Unique sticky Start required after host audit"); return }
      start.tap()
      XCTAssertTrue(matching(app, "Conversion complete").waitForExistence(timeout: 120), app.debugDescription)
      let result = app.buttons["View result"].firstMatch
      for _ in 0..<12 {
        if result.exists && result.isEnabled && result.isHittable { break }
        app.swipeUp()
      }
      XCTAssertTrue(result.exists && result.isEnabled && result.isHittable, app.debugDescription); result.tap()
      XCTAssertTrue(matching(app, "Open video").waitForExistence(timeout: 30), app.debugDescription)
      XCTAssertFalse(matching(app, "Import canceled.").exists,
        "A successful shared conversion must not show a canceled handoff\n" + app.debugDescription)
      capture("inbound-explicit-conversion-verified-result", app)
      FileHandle.standardOutput.write(Data("PHASE2_INBOUND_EXPLICIT_CONVERSION_COMPLETED\n".utf8))
      return
    }
    // Review verifies/probes the private copy. No task/start action is selected.
    // Keep the existing single barrier gesture; verify it closes the modal
    // without choosing any task or tapping through to an underlying result.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
    observed("Shared review dismissed without choosing a task", timeout: 10) {
      !self.matching(self.app, "What would you like to do?").exists
    }
    awaitReturnedLibrary()
    FileHandle.standardOutput.write(Data("PHASE2_INBOUND_REVIEW_VERIFIED_NO_ENCODE\n".utf8))
  }

  func testFilesShareExtensionColdHost() {
    app.terminate()
    let fixture = findFixtureInFiles()
    openShareSheet(fixture); chooseShareExtension(in: files)
    // Deliberate activation is part of the supported handoff contract.
    awaitReviewAndInspect()
  }
  func testFilesShareExtensionWarmHostPreservesSettings() {
    app.terminate(); app.launch()
    awaitLoadedLibrary()
    settingsTab().tap()
    XCTAssertTrue(matching(app, "Simple by design").exists, app.debugDescription)
    let fixture = findFixtureInFiles()
    openShareSheet(fixture); chooseShareExtension(in: files)
    app.activate()
    XCTAssertTrue(matching(app, "Shared media is ready to review.").waitForExistence(timeout: 60), app.debugDescription)
    XCTAssertTrue(matching(app, "Simple by design").exists, "Arrival navigated away from the current app page")
    capture("inbound-warm-arrival-preserved-settings", app)
    let dismiss = app.buttons["Dismiss"].firstMatch
    XCTAssertTrue(dismiss.exists); dismiss.tap()
  }
  func testPhotosShareExtensionColdHost() throws {
    guard ProcessInfo.processInfo.environment["PHASE2_INBOUND_PHOTOS_SEEDED"] == "1" else {
      throw XCTSkip("Host must seed exactly one generated three-second Photos fixture once")
    }
    app.terminate(); photos.activate()
    // Only first-run Photos onboarding in this owned empty simulator is allowed.
    for title in ["Continue", "Get Started", "Not Now"] {
      let button = photos.buttons[title].firstMatch
      if button.waitForExistence(timeout: 1) { button.tap() }
    }
    let backToGrid = photos.navigationBars.buttons["All Photos"].firstMatch
    if backToGrid.exists { backToGrid.tap() }
    let library = photos.buttons["Library"].firstMatch
    if library.exists { library.tap() }
    let videos = photos.cells.matching(NSPredicate(format:
      "label BEGINSWITH[c] %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)", "Video", "0:03", "three seconds"))
    XCTAssertTrue(videos.firstMatch.waitForExistence(timeout: 30), photos.debugDescription)
    XCTAssertEqual(videos.count, 1, "Refuse ambiguous Photos candidates")
    videos.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    let share = photos.buttons["Share"].firstMatch
    XCTAssertTrue(share.waitForExistence(timeout: 10), photos.debugDescription); share.tap()
    chooseShareExtension(in: photos); awaitReviewAndInspect()
  }
  func testSharedInputConvertsOnlyAfterExplicitStart() throws {
    // Mandatory before any fixture delivery; neither checkpoint may be reused.
    let audit = try freshInboundConversionAudit()
    app.terminate()
    let fixture = findFixtureInFiles()
    openShareSheet(fixture); chooseShareExtension(in: files)
    awaitReviewAndInspect(convert: true, audit: audit)
  }
}
