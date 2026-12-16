import XCTest
import Vision

/// Read-only notice navigation through the normal main app.
final class LicenseNoticesUITests: XCTestCase {
  func testNativeLicenseTermsAreVisible() {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    func reveal(_ text: String, identifier: String? = nil) -> XCUIElement {
      let nodes = app.descendants(matching: .any)
      let element = identifier.map { nodes.matching(identifier: $0).firstMatch }
        ?? nodes.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
      for _ in 0..<30 {
        if element.waitForExistence(timeout: 0.5), element.isHittable { return element }
        app.swipeUp()
      }
      return element
    }
    let button = app.buttons["Licenses"]
    let settings = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Settings")).firstMatch
    let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in button.exists || settings.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 60), .completed, app.debugDescription)
    if settings.exists {
      settings.tap()
      let openSource = reveal("Open source", identifier: "clipsail.settings.open-source")
      XCTAssertTrue(openSource.isHittable); openSource.tap()
      let licenses = reveal("Third-party licenses", identifier: "clipsail.open-source.licenses")
      XCTAssertTrue(licenses.isHittable); licenses.tap()
    } else {
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in button.isEnabled }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed)
      button.tap()
    }
    XCTAssertTrue(app.scrollViews.firstMatch.waitForExistence(timeout: 30), app.debugDescription)
    let native = reveal("FFmpegKitNext native libraries")
    XCTAssertTrue(native.isHittable, app.debugDescription); native.tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Taner Sener")).firstMatch.waitForExistence(timeout: 30), app.debugDescription)
    XCTAssertTrue(reveal("GNU LESSER GENERAL PUBLIC LICENSE").exists)
    XCTAssertTrue(reveal("29 June 2007").exists)
  }
}

/// Host commands start a real rate-limited encode, then independently inspect
/// private state while this test performs the actual Home transition.
final class ProcessingLifecycleUITests: XCTestCase {
  #if PROCESSING_LIFECYCLE_LAB
  func testSystemStop() throws {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    XCTAssertTrue(app.staticTexts["Lifecycle lab ready"].waitForExistence(timeout: 60))
    FileHandle.standardOutput.write(Data("LIFECYCLE_UI_READY\n".utf8))
    let start = app.buttons["Start lifecycle conversion"]
    XCTAssertTrue(start.waitForExistence(timeout: 90)); start.tap()
    FileHandle.standardOutput.write(Data("LIFECYCLE_UI_STARTED\n".utf8))
    XCTAssertTrue(app.staticTexts["Lifecycle encoding"].waitForExistence(timeout: 90))
    XCUIDevice.shared.press(.home)
    let backgrounded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      app.state == .runningBackground || app.state == .runningBackgroundSuspended
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 10), .completed)
    FileHandle.standardOutput.write(Data("LIFECYCLE_UI_HOME\n".utf8))
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let converting = system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "Converting media")).firstMatch
    if !converting.waitForExistence(timeout: 2) {
      system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).press(forDuration: 0.1,
        thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
    }
    let taskNodes = system.descendants(matching: .any).matching(NSPredicate(format:
      "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label IN %@", "ClipSail", "Converting media", ["Stop", "Cancel", "Stop task", "Cancel task"]))
    FileHandle.standardOutput.write(Data(("LIFECYCLE_SYSTEM_TASK_ELEMENTS\n" + taskNodes.debugDescription + "\n").utf8))
    XCTAssertTrue(converting.waitForExistence(timeout: 5), taskNodes.debugDescription)
    let title = system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "ClipSail")).firstMatch
    XCTAssertTrue(title.exists, taskNodes.debugDescription)
    let stops = system.buttons.matching(NSPredicate(format: "label IN %@", ["Stop", "Cancel", "Stop task", "Cancel task"]))
    if stops.count == 0 { converting.press(forDuration: 1) }
    let visible = stops.allElementsBoundByIndex.filter { $0.isHittable }
    XCTAssertEqual(visible.count, 1, taskNodes.debugDescription)
    guard visible.count == 1 else { return }
    visible[0].tap()
    FileHandle.standardOutput.write(Data("LIFECYCLE_UI_SYSTEM_STOP\n".utf8))
    let resumed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.state == .runningForeground }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 180), .completed)
    XCTAssertTrue(app.staticTexts["Lifecycle lab finished"].waitForExistence(timeout: 30))
  }
  #endif
  func testBackgroundPolicy() throws {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    XCTAssertTrue(app.staticTexts["Lifecycle lab ready"].waitForExistence(timeout: 60))
    FileHandle.standardOutput.write(Data("LIFECYCLE_UI_READY\n".utf8))
    #if PROCESSING_LIFECYCLE_LAB
    let start = app.buttons["Start lifecycle conversion"]
    XCTAssertTrue(start.waitForExistence(timeout: 90)); start.tap()
    FileHandle.standardOutput.write(Data("LIFECYCLE_UI_STARTED\n".utf8))
    #endif
    XCTAssertTrue(app.staticTexts["Lifecycle encoding"].waitForExistence(timeout: 90))
    XCUIDevice.shared.press(.home)
    let backgrounded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      app.state == .runningBackground || app.state == .runningBackgroundSuspended || app.state == .notRunning
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [backgrounded], timeout: 10), .completed, "State after Home: \(app.state)")
    FileHandle.standardOutput.write(Data("LIFECYCLE_UI_HOME\n".utf8))
    let resumed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.state == .runningForeground }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 180), .completed)
    XCTAssertTrue(app.staticTexts["Lifecycle lab finished"].waitForExistence(timeout: 30))
  }
}

final class FileActionUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private var savedStem: String?
  override func setUpWithError() throws { continueAfterFailure = false }
  private func tap(_ label: String) {
    let button = app.buttons[label].firstMatch
    func scroll(_ down: Bool) {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: down ? 0.85 : 0.2))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: down ? 0.2 : 0.85))
      start.press(forDuration: 0.1, thenDragTo: end)
    }
    // Flutter lazily omits controls below the viewport, including Save after
    // retained imports grow the page. Scroll before asserting existence.
    for _ in 0..<4 {
      if button.isHittable { button.tap(); return }
      scroll(false)
    }
    for _ in 0..<12 {
      if button.waitForExistence(timeout: 1), button.isHittable { button.tap(); return }
      scroll(true)
    }
    XCTFail("Missing action: \(label): \(app.debugDescription)")
  }
  private func status(_ prefix: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
  }
  private func capture(_ name: String, from target: XCUIApplication? = nil) {
    let attachment = XCTAttachment(screenshot: (target ?? app).screenshot())
    attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
  }
  private func save() {
    tap("Save copy")
    let open = app.buttons["Open"].firstMatch
    if !open.waitForExistence(timeout: 5), !status("Choose where").exists,
      app.buttons["Save copy"].firstMatch.isEnabled {
      // Flutter's decelerating scroll can consume the first tap.
      tap("Save copy")
    }
    XCTAssertTrue(open.waitForExistence(timeout: 15), app.debugDescription)
    open.tap()
    XCTAssertTrue(status("Saved copy verified.").waitForExistence(timeout: 30), app.debugDescription)
    let action = app.descendants(matching: .any).matching(NSPredicate(format:
      "identifier BEGINSWITH %@", "saved-export-")).firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 10), app.debugDescription)
    savedStem = "Converted-" + String(action.identifier.dropFirst("saved-export-".count))
  }
  private func preview(_ name: String) {
    tap("Open saved copy")
    let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Close"])).firstMatch
    XCTAssertTrue(done.waitForExistence(timeout: 15), app.debugDescription)
    let play = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Play")).firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 15), app.debugDescription)
    play.tap()
    let pause = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Pause")).firstMatch
    XCTAssertTrue(pause.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertFalse(app.images["UnsupportedContentIndicator"].exists)
    capture(name)
    done.tap()
  }
  func testVideoSaveAndOpen() throws {
    app.terminate(); app.launch()
    tap("Load test video")
    tap("Convert video")
    XCTAssertTrue(status("Conversion passed:").waitForExistence(timeout: 30))
    save()
    capture("video-copy-verified")
    preview("video-system-playback")
    tap("Share")
    let close = app.buttons["Close"].firstMatch
    if close.waitForExistence(timeout: 10) { close.tap() }
    else { capture("share-sheet"); app.swipeDown() }
    XCTAssertTrue(status("File action canceled.").waitForExistence(timeout: 15))
    capture("canceled-share-result-retained")
    try openInFiles("mp4")
  }
  func testAudioSaveOpenAndCanceledPicker() throws {
    app.terminate(); app.launch()
    tap("Generate test WAV")
    tap("MP3")
    tap("Convert audio")
    XCTAssertTrue(status("Conversion passed:").waitForExistence(timeout: 30))
    save()
    preview("mp3-system-playback")
    tap("Save copy")
    XCTAssertTrue(app.buttons["Open"].firstMatch.waitForExistence(timeout: 15))
    // iOS 17's folder picker has no Cancel button; dismiss its sheet from
    // the navigation bar, which invokes documentPickerWasCancelled.
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
    start.press(forDuration: 0.1, thenDragTo: end)
    XCTAssertTrue(status("File action canceled.").waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["Open result"].exists)
    capture("canceled-save-retained-audio")
  }
  func testM4aSaveOpenInFiles() throws {
    app.terminate(); app.launch()
    tap("Generate test WAV")
    tap("M4A")
    tap("Convert audio")
    XCTAssertTrue(status("Conversion passed:").waitForExistence(timeout: 30))
    save()
    preview("m4a-system-playback")
    try openInFiles("m4a")
  }
  private func openInFiles(_ format: String) throws {
    let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
    files.terminate()
    files.launch()
    let browse = files.tabBars.buttons["Browse"]
    if browse.waitForExistence(timeout: 10) { browse.tap() }
    let search = files.searchFields["Search"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.tap()
    let clear = search.buttons["Clear text"].firstMatch
    if clear.exists { clear.tap() }
    else if let value = search.value as? String, value != "Search", !value.isEmpty {
      search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
    }
    let stem = try XCTUnwrap(savedStem)
    search.typeText(stem + "\n")
    // The unique attempt identifies the file; Files can omit/localize the
    // extension in its accessibility label.
    let items = files.cells.matching(NSPredicate(format: "label BEGINSWITH %@", stem))
    XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 45), "Current saved \(format) not found in Files: \(files.debugDescription)")
    let item = items.firstMatch
    // Explicit Quick Look keeps playback in Files even if another installed
    // app has become the default handler for this extension.
    item.press(forDuration: 1)
    let quickLook = files.buttons["Quick Look"].firstMatch
    XCTAssertTrue(quickLook.waitForExistence(timeout: 10))
    quickLook.tap()
    let play = files.buttons.matching(NSPredicate(format: "label ==[c] %@", "Play")).firstMatch
    let pause = files.buttons.matching(NSPredicate(format: "label ==[c] %@", "Pause")).firstMatch
    // Files may autoplay this three-second video while XCTest waits for its
    // remote preview service to settle. The fixture's burned-in clock then
    // proves that a decoded frame beyond the first second was rendered.
    func decodedFrame() -> Bool {
      // Quick Look runs in a separate process and its video text/controls are
      // not consistently exposed through XCTest. Inspect the actual rendered
      // fixture clock with on-device Vision rather than accepting an empty
      // preview or relying on remote accessibility roles.
      autoreleasepool {
        guard let image = files.screenshot().image.cgImage else { return false }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        do {
          try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
          let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
          return text.range(of: "00\\s*:\\s*00\\s*:\\s*0[1-3]\\s*[.,]\\s*[0-9]+",
            options: .regularExpression) != nil
        } catch { return false }
      }
    }
    func waitForDecodedFrame() -> Bool {
      let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in decodedFrame() }, object: nil)
      return XCTWaiter.wait(for: [condition], timeout: 20) == .completed
    }
    if format == "mp4", waitForDecodedFrame() {
      XCTAssertEqual(app.state, .runningBackground)
      capture("files-external-mp4-decoded-frame", from: files)
      files.terminate(); app.activate(); return
    }
    if !pause.exists {
      XCTAssertTrue(play.waitForExistence(timeout: 15))
      play.tap()
    }
    XCTAssertTrue(pause.waitForExistence(timeout: 5) ||
      (format == "mp4" && decodedFrame()), files.debugDescription)
    XCTAssertEqual(app.state, .runningBackground)
    capture("files-external-\(format)-playback", from: files)
    files.terminate()
    app.activate()
  }
}

/// Build lib/phase0_export_harness.dart first. No test-specific Flutter state
/// is fabricated: terminate the actual app after its native worker holds.
final class ExportRecoveryUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  override func setUpWithError() throws { continueAfterFailure = false }
  private func status(_ prefix: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
  }
  func testNativeExportRecovery() throws {
    app.terminate(); app.launch()
    for stage in ["selected", "writing", "copied", "verified"] {
      let start = app.buttons["Save test: " + stage].firstMatch
      XCTAssertTrue(start.waitForExistence(timeout: 30))
      XCTAssertTrue(start.isEnabled)
      start.tap()
      let open = app.buttons["Open"].firstMatch
      XCTAssertTrue(open.waitForExistence(timeout: 30), app.debugDescription)
      open.tap()
      XCTAssertTrue(status("Native gate: " + stage).waitForExistence(timeout: 20), app.debugDescription)
      app.terminate()
      app.launch()
      XCTAssertTrue(status("Recovery ready").waitForExistence(timeout: 30), app.debugDescription)
      app.buttons["Check earlier save"].firstMatch.tap()
      let outcome = stage == "selected" ? "unavailable" : stage == "writing" ? "incomplete" : "verified"
      XCTAssertTrue(status("Check result: " + outcome).waitForExistence(timeout: 30), app.debugDescription)
    }
  }
}

final class InputByteLimitUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private var run = ""
  private var folderName = ""
  override func setUpWithError() throws {
    guard let value = ProcessInfo.processInfo.environment["PHASE0_INPUT_LIMIT_RUN"],
      value.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil else {
      throw XCTSkip("Run only through the owned-device byte-limit qualifier")
    }
    guard let folder = ProcessInfo.processInfo.environment["PHASE0_INPUT_LIMIT_FOLDER"],
      ["Video Converter", "ClipSail Dev"].contains(folder) else {
      throw XCTSkip("Require the host-verified app document-folder name")
    }
    folderName = folder
    run = value; continueAfterFailure = false; app.terminate(); app.launch()
  }
  private func choose(_ kind: String) throws {
    let select = app.buttons["Select media"].firstMatch
    XCTAssertTrue(select.waitForExistence(timeout: 30))
    // Restoring a retained 500 MB input verifies its bytes asynchronously.
    // Existence alone does not mean the import owner is ready for a new picker.
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: select)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed)
    for _ in 0..<6 { if select.isHittable { break }; app.swipeUp() }
    XCTAssertTrue(select.isEnabled); select.tap()
    let prefix = "Phase0-Byte-Limit-" + kind + "-" + run
    let matches = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
    if matches.firstMatch.waitForExistence(timeout: 3) {
      try tapUnique(matches, prefix: prefix); return
    }
    let browse = app.buttons["Browse"].firstMatch
    if browse.waitForExistence(timeout: 3) { browse.tap() }
    let local = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
    if local.waitForExistence(timeout: 5), local.isHittable { local.tap() }
    let folder = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", folderName)).firstMatch
    XCTAssertTrue(folder.waitForExistence(timeout: 10), "Missing the host-bound app folder")
    XCTAssertTrue(folder.isHittable); folder.tap()
    XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 30), "Missing the unique synthetic byte-limit fixture")
    try tapUnique(matches, prefix: prefix)
  }
  private func tapUnique(_ matches: XCUIElementQuery, prefix: String) throws {
    let leaves = matches.allElementsBoundByIndex.filter {
      $0.isHittable && !$0.cells.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch.exists
    }
    XCTAssertEqual(leaves.count, 1, "Refuse ambiguous local test fixtures")
    try XCTUnwrap(leaves.first).tap()
  }
  private func status(_ prefix: String) {
    let value = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<30 {
      if value.waitForExistence(timeout: 3) { return }
      app.swipeUp()
    }
    XCTFail("Missing byte-limit outcome: \(app.debugDescription)")
  }
  func testKnownOversizeRejected() throws {
    try choose("Over")
    status("Choose a file no larger than 500 MB")
  }
  func testExactLimitImport() throws {
    try choose("Exact")
    status("Imported copy verified and inspected.")
  }
}

final class InputAcquisitionUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  override func setUpWithError() throws { continueAfterFailure = false; app.terminate(); app.launch() }
  private func tap(_ label: String) {
    let button = app.buttons[label].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 20))
    for _ in 0..<6 { if button.isHittable { break }; app.swipeUp() }
    button.tap()
  }
  private func status(_ prefix: String) {
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch.waitForExistence(timeout: 30), app.debugDescription)
  }
  private func convertImportedVideo() {
    tap("Convert video")
    let ready = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Imported copy verified and inspected.")).firstMatch
    let completed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Conversion passed:")).firstMatch
    // A Flutter scrolling animation may consume a tap immediately after the
    // button becomes visible. Retry only while the untouched ready state is
    // still present and the action is enabled; never start a second job.
    if !completed.waitForExistence(timeout: 2), ready.exists, app.buttons["Convert video"].isEnabled {
      tap("Convert video")
    }
    status("Conversion passed:")
  }
  func testFilesImportAndConvert() throws {
    tap("Select media")
    let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Phase0 Input Fixture")).firstMatch
    XCTAssertTrue(file.waitForExistence(timeout: 20), app.debugDescription)
    file.tap()
    status("Imported copy verified and inspected.")
    convertImportedVideo()
  }
  func testCanceledFilesPicker() throws {
    tap("Select media")
    let cancel = app.buttons["Cancel"].firstMatch
    if cancel.waitForExistence(timeout: 5) { cancel.tap() }
    else {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
      start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
    }
    status("Import canceled.")
  }
  func testPhotosImportAndConvert() throws {
    tap("Select video from Photos")
    // The host seeds a generated three-second test video. Refuse ambiguous
    // candidates rather than importing some other asset from a Photos library.
    let video = app.images.matching(NSPredicate(format: "label BEGINSWITH[c] %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)", "Video", "0:03", "three seconds"))
    XCTAssertTrue(video.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertEqual(video.count, 1, "Fixture selection is ambiguous")
    // iOS 26 exposes the remote picker thumbnail as not hittable despite its
    // visible frame. Use the center of this uniquely matched fixture element.
    video.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    status("Imported copy verified and inspected.")
    convertImportedVideo()
  }
}

/// Actual pending Photos picker lifecycle on an isolated, preflighted simulator.
/// The host snapshots between the termination and relaunch methods.
final class PhotosPickerLifecycleUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  override func setUpWithError() throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Requires host-verified isolated synthetic Photos library")
    #endif
    continueAfterFailure = false
  }
  private func tap(_ label: String) {
    let button = app.buttons[label].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 30), app.debugDescription)
    for _ in 0..<8 { if button.isHittable { break }; app.swipeUp() }
    XCTAssertTrue(button.isEnabled && button.isHittable, app.debugDescription)
    button.tap()
  }
  private func status(_ prefix: String) {
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
      .firstMatch.waitForExistence(timeout: 30), app.debugDescription)
  }
  private func fixture() -> XCUIElement {
    let videos = app.images.matching(NSPredicate(format:
      "label BEGINSWITH[c] %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)",
      "Video", "0:03", "three seconds"))
    XCTAssertTrue(videos.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertEqual(videos.count, 1, "Fixture selection is ambiguous")
    return videos.firstMatch
  }
  private func openPicker() {
    tap("Select video from Photos")
    _ = fixture()
  }
  private func homeAndResume() {
    XCUIDevice.shared.press(.home)
    let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.app.state == .runningBackground || self.app.state == .runningBackgroundSuspended
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 10), .completed)
    app.activate()
    XCTAssertEqual(app.state, .runningForeground)
    _ = fixture()
  }
  private func selectAndConvert() {
    fixture().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    status("Imported copy verified and inspected.")
    tap("Convert video")
    let completed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Conversion passed:")).firstMatch
    let ready = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Imported copy verified and inspected.")).firstMatch
    if !completed.waitForExistence(timeout: 2), ready.exists, app.buttons["Convert video"].isEnabled {
      tap("Convert video") // Only the untouched, still-ready action may retry.
    }
    status("Conversion passed:")
  }
  func testHomeResumeSelection() {
    app.terminate(); app.launch(); openPicker(); homeAndResume()
    selectAndConvert(); app.terminate()
  }
  func testHomeResumeCancellation() {
    app.terminate(); app.launch(); openPicker(); homeAndResume()
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.tap()
    status("Import canceled."); app.terminate()
  }
  func testTerminatePendingPhotosPicker() {
    app.terminate(); app.launch(); openPicker()
    app.terminate()
    XCTAssertEqual(app.state, .notRunning)
  }
  func testRelaunchInterruptedPhotosAndSelectAgain() {
    app.launch()
    status("An earlier import was interrupted.")
    XCTAssertFalse(app.buttons["Cancel"].exists, "Startup unexpectedly reopened a picker")
    openPicker(); selectAndConvert(); app.terminate()
  }
}

/// Explicit physical-device check. This only establishes provider availability;
/// it does not certify cloud downloads or read/write behavior.
final class CloudPickerAvailabilityUITests: XCTestCase {
  func testPhysicalLocalVideoAndAudioConversion() throws {
    #if targetEnvironment(simulator)
    throw XCTSkip("Explicit physical-device qualification")
    #else
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    func tap(_ label: String) {
      let action = app.buttons[label].firstMatch
      func scroll(_ down: Bool) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: down ? 0.85 : 0.2))
          .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: down ? 0.2 : 0.85)))
      }
      func settledTap() -> Bool {
        guard action.exists, action.isHittable, action.isEnabled else { return false }
        var previous = CGRect.null
        var stableSince = Date()
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
          guard action.exists, action.isHittable, action.isEnabled else { return false }
          let frame = action.frame
          if frame != previous { previous = frame; stableSince = Date(); return false }
          return Date().timeIntervalSince(stableSince) >= 0.6
        }, object: nil)
        guard XCTWaiter.wait(for: [settled], timeout: 5) == .completed else { return false }
        action.tap(); return true
      }
      for _ in 0..<4 {
        if settledTap() { return }
        scroll(false)
      }
      for _ in 0..<12 {
        if settledTap() { return }
        scroll(true)
      }
      XCTFail("Missing action: \(label): \(app.debugDescription)")
    }
    func completed(action: String, ready: String) {
      let passed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Conversion passed:")).firstMatch
      let untouched = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", ready)).firstMatch
      // Scrolling can consume a Flutter tap. Retry only the untouched Ready
      // state with an enabled action, never an already-started conversion.
      if !passed.waitForExistence(timeout: 2), untouched.exists, app.buttons[action].firstMatch.isEnabled {
        tap(action)
      }
      XCTAssertTrue(passed.waitForExistence(timeout: 60), app.debugDescription)
    }
    app.terminate(); app.launch()
    tap("Load test video"); tap("Convert video")
    completed(action: "Convert video", ready: "Media inspected. Ready to convert.")
    for format in ["MP3", "M4A"] {
      tap("Generate test WAV"); tap(format); tap("Convert audio")
      completed(action: "Convert audio", ready: "Media inspected. Ready to convert.")
    }
    app.terminate(); app.launch()
    let restoredResult = app.buttons["Open result"].firstMatch
    for _ in 0..<10 {
      if restoredResult.waitForExistence(timeout: 1) { break }
      app.swipeUp()
    }
    XCTAssertTrue(restoredResult.exists, app.debugDescription)
    #endif
  }

  func testICloudSyntheticVideoRoundTrip() throws {
    #if targetEnvironment(simulator)
    throw XCTSkip("Explicit signed-in physical iCloud Drive check")
    #else
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    func tap(_ label: String) {
      let action = app.buttons[label].firstMatch
      if label != "Open", !action.waitForExistence(timeout: 2) {
        // Flutter's ListView may omit offscreen actions from accessibility.
        for _ in 0..<5 { app.swipeDown() }
      }
      XCTAssertTrue(action.waitForExistence(timeout: 30), "Missing action: \(label)")
      if !action.isHittable {
        for _ in 0..<5 { app.swipeDown() }
        for _ in 0..<8 { if action.isHittable { break }; app.swipeUp() }
      }
      action.tap()
    }
    func status(_ prefix: String) {
      let text = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
      for _ in 0..<20 {
        if text.waitForExistence(timeout: 3) { return }
        app.swipeUp()
      }
      XCTFail("Missing status: \(prefix): \(app.debugDescription)")
    }
    func convert() {
      tap("Convert video")
      let passed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Conversion passed:")).firstMatch
      let ready = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Media inspected. Ready to convert.", "Imported copy verified and inspected. Ready to convert."])).firstMatch
      if !passed.waitForExistence(timeout: 2), ready.exists, app.buttons["Convert video"].isEnabled {
        tap("Convert video")
      }
      status("Conversion passed:")
    }
    func cloudRoot() {
      let browse = app.buttons["Browse"].firstMatch
      if browse.waitForExistence(timeout: 3) { browse.tap() }
      if !app.navigationBars["iCloud Drive"].exists {
        let cloud = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "iCloud Drive")).firstMatch
        XCTAssertTrue(cloud.waitForExistence(timeout: 15), app.debugDescription)
        cloud.tap()
      }
    }
    app.terminate(); app.launch()
    tap("Load test video"); convert()
    tap("Save copy")
    if !app.buttons["Open"].firstMatch.waitForExistence(timeout: 5), app.buttons["Save copy"].firstMatch.isEnabled {
      // Retry only an unchanged action that never entered native selection.
      tap("Save copy")
    }
    cloudRoot(); tap("Open"); status("Saved copy verified.")
    let saved = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved-export-")).firstMatch
    XCTAssertTrue(saved.waitForExistence(timeout: 10))
    let stem = "Converted-" + String(saved.identifier.dropFirst("saved-export-".count))
    tap("Select media")
    if !app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 5), app.buttons["Select media"].firstMatch.isEnabled {
      tap("Select media")
    }
    cloudRoot()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 15), app.debugDescription)
    search.tap()
    let clear = search.buttons["Clear text"].firstMatch
    if clear.exists { clear.tap() }
    search.typeText(stem + "\n")
    let matches = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", stem))
    XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 60), app.debugDescription)
    // Files may expose an outer search-result cell and its nested file cell
    // with the same label. Count distinct leaf file cells, retaining the
    // ambiguity guard if two actual files share this attempt identifier.
    let leaves = matches.allElementsBoundByIndex.filter {
      $0.isHittable && !$0.cells.matching(NSPredicate(format: "label BEGINSWITH %@", stem)).firstMatch.exists
    }
    XCTAssertEqual(leaves.count, 1, "Refuse ambiguous synthetic cloud files: \(app.debugDescription)")
    try XCTUnwrap(leaves.first).tap(); status("Imported copy verified and inspected.")
    convert()
    // Host independently compares the known app-owned saved result and this
    // committed input. Provider cache does not qualify cold download/upload.
    #endif
  }

  func testICloudDriveAvailability() throws {
    #if targetEnvironment(simulator)
    throw XCTSkip("Run this availability check explicitly on a signed-in physical iPhone")
    #else
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    let select = app.buttons["Select media"].firstMatch
    XCTAssertTrue(select.waitForExistence(timeout: 30)); select.tap()
    let browse = app.buttons["Browse"].firstMatch
    if browse.waitForExistence(timeout: 5) { browse.tap() }
    let cloud = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "iCloud Drive")).firstMatch
    XCTAssertTrue(cloud.waitForExistence(timeout: 15), app.debugDescription)
    let cancel = app.buttons["Cancel"].firstMatch
    if cancel.exists { cancel.tap() }
    #endif
  }
}

/// Build lib/phase0_input_harness.dart first. Only the uniquely named generated
/// fixture is selected; no Photos/cloud/user file is inspected here.
final class InputRecoveryUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  override func setUpWithError() throws { continueAfterFailure = false; app.terminate(); app.launch() }
  private func status(_ prefix: String) {
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch.waitForExistence(timeout: 20), app.debugDescription)
  }
  private func choose(_ phase: String) {
    status("Import recovery ready")
    let action = app.buttons[phase == "baseline" ? "Import baseline" : "Import test: " + phase].firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 20)); XCTAssertTrue(action.isEnabled); action.tap()
    let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Phase0 Import Recovery Fixture")).firstMatch
    XCTAssertTrue(file.waitForExistence(timeout: 15), app.debugDescription)
    if phase != "picker" { file.tap() }
  }
  func testBaselineImport() throws { choose("baseline"); status("Baseline import verified") }
  private func arm(_ phase: String) {
    choose(phase)
    if phase != "picker" { status("Native input gate: " + phase) }
    // Host waits for this unbuffered UI acknowledgment plus the native marker,
    // independently reads the real copy, then terminates the app via simctl.
    FileHandle.standardOutput.write(Data(("INPUT_RECOVERY_ARMED " + phase + "\n").utf8))
    let terminated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.app.state == .notRunning }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [terminated], timeout: 40), .completed)
  }
  func testArmPicker() throws { arm("picker") }
  func testArmWriting() throws { arm("writing") }
  func testArmVerified() throws { arm("verified") }
  func testArmCommitted() throws { arm("committed") }
}

/// Normal lab entry point. Exercises the reviewed JSON through actual system
/// destinations/share sheets; it never selects a share recipient.
class DiagnosticUITests: XCTestCase {
  fileprivate let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private let reviewed = " {\n  \"reviewed\": \"ios-only\", \"keep\": true\n}\n"
  override func setUpWithError() throws {
    continueAfterFailure = false; app.terminate(); app.launch()
    openPreview()
    tap("Clear report")
    let editor = app.textFields["Reviewed JSON report"].firstMatch
    for _ in 0..<3 { if editor.isHittable { break }; scroll(false) }
    XCTAssertTrue(editor.waitForExistence(timeout: 15), app.debugDescription)
    editor.tap(); XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    editor.typeText(reviewed)
    XCTAssertEqual(editor.value as? String, reviewed, "Reviewed text must remain exact")
  }
  func openPreview() { tap("Diagnostic report") }
  private func scroll(_ down: Bool) {
    // Scaffold's scroll viewport excludes the keyboard. Screen-normalized
    // drags can start on a key and mutate the exact reviewed text instead.
    let view = app.scrollViews.firstMatch
    XCTAssertTrue(view.waitForExistence(timeout:5))
    let frame = view.frame
    let top = frame.minY + 12, bottom = frame.maxY - 12
    let origin = app.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0))
    let a = origin.withOffset(CGVector(dx:frame.maxX - 4,dy:down ? bottom : top))
    let b = origin.withOffset(CGVector(dx:frame.maxX - 4,dy:down ? top : bottom))
    a.press(forDuration:0.1,thenDragTo:b)
  }
  private func tap(_ label: String) {
    let button = app.buttons[label].firstMatch
    if !button.waitForExistence(timeout: 2) { for _ in 0..<3 { scroll(false) } }
    XCTAssertTrue(button.waitForExistence(timeout: 20), "Missing report action: \(label): \(app.debugDescription)")
    for _ in 0..<8 { if button.isHittable { break }; scroll(true) }
    XCTAssertTrue(button.isHittable && button.isEnabled, "Report action must be usable: \(label)")
    button.tap()
  }
  private func status(_ prefix: String) {
    let text = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<3 { scroll(false) }
    for _ in 0..<10 { if text.waitForExistence(timeout: 2) { return }; scroll(true) }
    XCTFail("Missing report status: \(prefix): \(app.debugDescription)")
  }
  private func chooseSave() {
    tap("Save reviewed report")
    let open = app.buttons["Open"].firstMatch
    let untouched = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Review and redact this report")).firstMatch
    if !open.waitForExistence(timeout: 3), untouched.exists, app.buttons["Save reviewed report"].isEnabled { tap("Save reviewed report") }
    XCTAssertTrue(open.waitForExistence(timeout: 15), app.debugDescription)
  }
  func testReviewedSaveAndReadOnlyCheck() throws {
    chooseSave(); tap("Open"); status("Report saved and verified.")
    let latest = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "latest-diagnostic-")).firstMatch
    for _ in 0..<8 { if latest.exists { break }; scroll(true) }
    XCTAssertTrue(latest.exists)
    let id = String(latest.identifier.dropFirst("latest-diagnostic-".count))
    let check = app.descendants(matching: .any).matching(identifier: "check-report-" + id).firstMatch
    for _ in 0..<8 { if check.isHittable { break }; scroll(true) }
    XCTAssertTrue(check.exists); check.tap(); status("Earlier report copy verified.")
  }
  func testCanceledSaveAndShareRetainReport() throws {
    chooseSave()
    let cancel = app.buttons["Cancel"].firstMatch
    if cancel.exists { cancel.tap() }
    else {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
      start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
    }
    status("Report action canceled.")
    tap("Share reviewed report")
    XCTAssertTrue(app.buttons["Cancel report action"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    let close = app.buttons["Close"].firstMatch
    let hasClose = close.waitForExistence(timeout: 5)
    let sheet = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    sheet.name = "diagnostic-system-share-sheet"; sheet.lifetime = .keepAlways; add(sheet)
    if hasClose { close.tap() } else { app.swipeDown() }
    status("Report action canceled.")
  }
}

final class StorageUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private func scroll(_ down: Bool) {
    let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: down ? 0.85 : 0.2))
    let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: down ? 0.2 : 0.85))
    a.press(forDuration: 0.1, thenDragTo: b)
  }
  private func tap(_ label: String) {
    let button = app.buttons[label].firstMatch
    for _ in 0..<3 { if button.isHittable { break }; scroll(false) }
    XCTAssertTrue(button.waitForExistence(timeout: 20), "Missing storage action: \(label)")
    for _ in 0..<12 { if button.isHittable { break }; scroll(true) }
    button.tap()
  }
  private func status(_ prefix: String) {
    let state = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<3 { scroll(false) }
    for _ in 0..<15 { if state.waitForExistence(timeout: 2) { return }; scroll(true) }
    XCTFail("Missing storage state: \(prefix)")
  }
  func testReviewedCleanup() throws {
    continueAfterFailure = false; app.terminate(); app.launch()
    XCTAssertTrue(app.buttons["App storage"].firstMatch.waitForExistence(timeout: 30))
    tap("Generate test WAV"); status("Media inspected. Ready to convert.")
    tap("App storage"); status("Storage checked.")
    tap("Clear unused temporary copies"); tap("Keep copies")
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Unused temporary copies:")).firstMatch.exists)
    tap("Clear unused temporary copies"); tap("Clear copies"); status("Cleared ")
    let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    image.name = "reviewed-storage-cleanup"; image.lifetime = .keepAlways; add(image)
  }
}

/// One live app throughout both bounded mounts; no XCTest reinstall mid-run.
final class StorageCopyUITests: XCTestCase {
  func testActualCopyFailuresAndExplicitRetries() throws {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    func status(_ text: String) {
      XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 120), app.debugDescription)
    }
    status("Ready for bounded volume")
    FileHandle.standardOutput.write(Data("STORAGE_COPY_UI_READY\n".utf8))
    for operation in ["input-copy-baseline", "export-copy-baseline", "input-copy-full", "export-copy-full", "input-copy-retry", "export-copy-retry"] {
      let importing = operation.hasPrefix("input")
      status("Choose storage " + (importing ? "input" : "destination") + ": " + operation)
      let proceed = app.buttons["Continue storage picker"].firstMatch
      XCTAssertTrue(proceed.waitForExistence(timeout: 10)); proceed.tap()
      if importing {
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Phase0 Storage Copy Fixture")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 20), app.debugDescription); file.tap()
      } else {
        // Files refuses mounted destination roots on this simulator. The
        // explicit Debug handoff chooses a guarded app-owned native bookmark.
        // The host verifies actual coordinated writes, not provider selection.

      }
    }
    status("Storage copy UI complete")
  }
}

/// Product journey on the separately owned, synthetic-only Phase 1 simulator.
final class Phase1PhotosUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private func tap(_ label: String) {
    let action = app.descendants(matching: .any).matching(NSPredicate(format:
      "label == %@ OR label BEGINSWITH %@", label, label + "\n")).firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 20), app.debugDescription)
    for _ in 0..<8 { if action.isHittable { break }; app.swipeUp() }
    action.tap()
  }
  private func status(_ prefix: String) {
    let value = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<8 {
      if value.waitForExistence(timeout: 3) { return }
      app.swipeUp()
    }
    XCTFail("Missing status \(prefix): \(app.debugDescription)")
  }
  func testVideoSaveToPhotos() throws {
    continueAfterFailure = false
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], "ClipSail-Phase1-Photos",
      "Only use the owned Phase 1 Photos simulator")
    app.terminate(); app.launch()
    tap("Convert to MP4"); tap("Photos & videos")
    let video = app.images.matching(NSPredicate(format:
      "label BEGINSWITH[c] %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)", "Video", "0:03", "three seconds"))
    XCTAssertTrue(video.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertEqual(video.count, 1, "Refuse ambiguous Photos fixture selection")
    video.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    status("Imported copy verified.")
    tap("Continue"); tap("Convert video")
    status("Conversion complete"); tap("View result")
    status("Open video"); tap("Save a copy")
    tap("Save to\nFiles"); tap("Photos")
    let name = "Phase1-Photos-" + UUID().uuidString.lowercased() + ".mp4"
    let field = app.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
    // The dropdown's closing animation can consume the initial field tap.
    // Wait for actual keyboard focus before entering or claiming a name.
    for _ in 0..<3 {
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
      if app.keyboards.firstMatch.waitForExistence(timeout: 2) { break }
    }
    XCTAssertTrue(app.keyboards.firstMatch.exists, app.debugDescription)
    let old = field.value as? String ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + name)
    status("Will save as: " + name)
    tap("Save to Photos")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let alert = springboard.alerts.firstMatch
    if alert.waitForExistence(timeout: 5) {
      let allow = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Allow Access to Add Photos", "OK"])).firstMatch
      XCTAssertTrue(allow.waitForExistence(timeout: 5), springboard.debugDescription)
      allow.tap()
    }
    status("Saved to Photos.")
    tap("Check save status")
    status("Photos confirmed this save earlier.")
    XCTAssertFalse(app.buttons["Open saved copy"].exists)
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "phase1-photos-confirmed"; attachment.lifetime = .keepAlways; add(attachment)
  }
}

/// Three real product preset conversions; no library export or original changes.
final class Phase1CompressionUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private func tap(_ label: String, buttonOnly: Bool = false) {
    let predicate = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + "\n")
    let action = (buttonOnly ? app.buttons.matching(predicate) : app.descendants(matching: .any).matching(predicate)).firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 20), app.debugDescription)
    for _ in 0..<10 { if action.isHittable { break }; app.swipeUp() }
    action.tap()
  }
  private func status(_ prefix: String) {
    let value = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<10 { if value.waitForExistence(timeout: 3) { return }; app.swipeUp() }
    XCTFail("Missing status \(prefix): \(app.debugDescription)")
  }
  func testThreeCompressionPresets() throws {
    continueAfterFailure = false
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], "ClipSail-Phase1-Photos")
    for (label, preset) in [("Smaller", "smaller"), ("Balanced", "balanced"), ("Higher quality", "higherQuality")] {
      app.terminate(); app.launch()
      // First run lists identified task rows. After the first saved job the Library has only Add media, and the
      // action chooser takes the task after the pick. Saved-job loading can still insert activity above the cards.
      let row = app.descendants(matching: .any).matching(identifier: "clipsail.home.task.id-compress").firstMatch
      var chooser = false
      if row.waitForExistence(timeout: 20) {
        XCTAssertTrue(row.label.hasPrefix("Make smaller"), row.label); row.tap()
      } else { chooser = true; tap("Add media", buttonOnly: true) }
      let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Photos & videos")).firstMatch
      XCTAssertTrue(photos.waitForExistence(timeout: 10), app.debugDescription)
      tap("Photos & videos", buttonOnly: true)
      // This owned simulator's seed was independently identified in the Photos
      // journey. Exclude the later three-second output, and refuse ambiguity.
      let original = app.images.matching(NSPredicate(format:
        "label BEGINSWITH[c] %@ AND label CONTAINS %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)",
        "Video", "13:00", "0:03", "three seconds"))
      XCTAssertTrue(original.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
      XCTAssertEqual(original.count, 1)
      original.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      // A single task-first pick opens Setup at once; a media-first pick lands on the chooser. Continue is only
      // for a verified file card left behind by an earlier selection, and is tapped once.
      let setup = app.descendants(matching: .any).matching(identifier: "clipsail.route.configure").firstMatch
      let source = app.descendants(matching: .any).matching(identifier: "clipsail.route.source").firstMatch
      var chose = false, continued = false
      let end = Date().addingTimeInterval(120)
      while !setup.exists && Date() < end {
        if chooser, !chose, source.exists, source.label == "Choose an action" { chose = true; tap("Make smaller", buttonOnly: true) }
        else if !continued, app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Imported copy verified.")).firstMatch.exists,
          app.buttons["Continue"].exists { continued = true; tap("Continue", buttonOnly: true) }
        Thread.sleep(forTimeInterval: 0.3)
      }
      XCTAssertTrue(setup.exists, app.debugDescription)
      func input(_ action: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "clipsail.input.id-", "." + action)).firstMatch
      }
      for _ in 0..<10 { if input("quality-" + preset).waitForExistence(timeout: 1) { break }; app.swipeUp() }
      XCTAssertTrue(input("quality-" + preset).exists, app.debugDescription); input("quality-" + preset).tap()
      let start = input("start")
      for _ in 0..<10 { if start.exists && start.isHittable { break }; app.swipeUp() }
      XCTAssertEqual(start.label, "Make smaller"); start.tap() // Setup Start by id; exactly one tap per preset.
      status("Conversion complete"); tap("View result", buttonOnly: true)
      status("Open video")
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "compression-" + label; attachment.lifetime = .keepAlways; add(attachment)
    }
  }
}

/// One installed binary/container across both deaths; the host preserves the
/// mounted support volume and launches fresh app processes without reinstalling.
final class StorageCrashUITests: XCTestCase {
  func testFullVolumeImportBoundaries() throws {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    func log(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    func status(_ text: String) {
      XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 90), app.debugDescription)
    }
    func choose(_ operation: String, select: Bool) {
      status("Choose storage input: " + operation)
      let proceed = app.buttons["Continue storage picker"].firstMatch
      XCTAssertTrue(proceed.waitForExistence(timeout: 10)); proceed.tap()
      let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Phase0 Storage Copy Fixture")).firstMatch
      XCTAssertTrue(file.waitForExistence(timeout: 20), app.debugDescription)
      if select { file.tap() }
    }
    func terminated() {
      let stopped = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.state == .notRunning }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [stopped], timeout: 40), .completed)
    }
    status("Ready for bounded volume"); log("FULL_VOLUME_UI_READY picker")
    choose("input-copy-baseline", select: true)
    choose("input-crash-picker", select: false)
    log("FULL_VOLUME_UI_ARMED picker")
    terminated(); log("FULL_VOLUME_UI_STOPPED picker")
    // The next process is launched only by the host, against the same mounted
    // data. Observe readiness before it performs private recovery.
    status("Ready for bounded volume"); log("FULL_VOLUME_UI_READY copy")
    choose("input-crash-copy", select: true)
    log("FULL_VOLUME_UI_ARMED copy")
    terminated(); log("FULL_VOLUME_UI_STOPPED copy")
  }
}

final class Phase1TargetSizeUITests: XCTestCase {
  override func setUpWithError() throws {
    throw XCTSkip("Custom target sizes are deferred from launch; retain historical UI recipe and separate engine qualification")
  }
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private func tap(_ label: String, buttonOnly: Bool = false) {
    let predicate = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + "\n")
    let action = (buttonOnly ? app.buttons.matching(predicate) : app.descendants(matching: .any).matching(predicate)).firstMatch
    for _ in 0..<12 {
      if action.exists && action.isHittable { action.tap(); return }
      app.swipeUp()
    }
    XCTFail("Missing action \(label): \(app.debugDescription)")
  }
  private func status(_ prefix: String) {
    let value = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<10 { if value.waitForExistence(timeout: 3) { return }; app.swipeUp() }
    XCTFail("Missing status \(prefix): \(app.debugDescription)")
  }
  private func enter(_ text: String) {
    let field = app.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
    for _ in 0..<3 {
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
      if app.keyboards.firstMatch.waitForExistence(timeout: 2) { break }
    }
    XCTAssertTrue(app.keyboards.firstMatch.exists, app.debugDescription)
    let old = field.value as? String ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + text)
  }
  func testTargetMetAndExplicitLargerSave() throws {
    continueAfterFailure = false
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], "ClipSail-Phase1-Photos")
    for text in [".12", ".1"] {
      app.terminate(); app.launch()
      tap("Compress video"); tap("Photos & videos", buttonOnly: true)
      let original = app.images.matching(NSPredicate(format:
        "label BEGINSWITH[c] %@ AND label CONTAINS %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)",
        "Video", "13:00", "0:03", "three seconds"))
      XCTAssertTrue(original.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
      XCTAssertEqual(original.count, 1)
      original.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      status("Imported copy verified."); tap("Continue", buttonOnly: true)
      tap("Target size", buttonOnly: true); enter(text)
      status("Maximum size: 0" + text + " MB")
      tap("Compress video", buttonOnly: true)
      if text == ".12" {
        status("Conversion complete"); tap("View result", buttonOnly: true); status("Open video")
      } else {
        status("Size limit not met"); status("Measured result:")
        tap("Use larger result", buttonOnly: true); tap("Not now", buttonOnly: true)
        tap("Use larger result", buttonOnly: true); tap("View larger alternative", buttonOnly: true)
        status("Larger alternative")
        tap("Save a copy", buttonOnly: true)
        let name = "Phase1-Target-Larger-" + UUID().uuidString.lowercased() + ".mp4"
        enter(name); status("Will save as: " + name)
        tap("Choose destination", buttonOnly: true)
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20), app.debugDescription); open.tap()
        status("Saved copy verified.")
      }
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "target-result-" + text; attachment.lifetime = .keepAlways; add(attachment)
    }
  }
}

/// Product audio: Photos extraction, Files audio import, exact named exports.
final class Phase1AudioUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private func tap(_ label: String, buttonOnly: Bool = true) {
    let predicate = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + "\n")
    let action = (buttonOnly ? app.buttons.matching(predicate) : app.descendants(matching: .any).matching(predicate)).firstMatch
    for _ in 0..<12 {
      if action.waitForExistence(timeout: 1), action.isHittable { action.tap(); return }
      app.swipeUp()
    }
    XCTFail("Missing action \(label): \(app.debugDescription)")
  }
  private func status(_ prefix: String) {
    let value = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<10 { if value.waitForExistence(timeout: 3) { return }; app.swipeUp() }
    XCTFail("Missing status \(prefix): \(app.debugDescription)")
  }
  private func enter(_ name: String) {
    let field = app.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
    for _ in 0..<3 {
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
      if app.keyboards.firstMatch.waitForExistence(timeout: 2) { break }
    }
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    let old = field.value as? String ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + name)
  }
  func testExtractionAndAudioFileConversion() throws {
    continueAfterFailure = false
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], "ClipSail-Phase1-Photos")
    for target in ["mp3", "m4a"] {
      app.terminate(); app.launch()
      tap("Extract or convert audio", buttonOnly: false)
      if target == "mp3" {
        tap("Photos & videos")
        let original = app.images.matching(NSPredicate(format:
          "label BEGINSWITH[c] %@ AND label CONTAINS %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)",
          "Video", "13:00", "0:03", "three seconds"))
        XCTAssertTrue(original.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(original.count, 1)
        original.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      } else {
        tap("Files · video or audio")
        // Host seeds this known synthetic WAV once inside this owned app's Documents.
        let search = app.searchFields["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 20), app.debugDescription)
        search.tap(); search.typeText("Phase1-Audio-Input\n")
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Phase1-Audio-Input")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 30), app.debugDescription); file.tap()
      }
      status("Imported copy verified."); tap("Continue")
      tap(target == "mp3" ? "MP3 · widely supported" : "M4A · AAC audio")
      tap("Convert audio"); status("Conversion complete"); tap("View result")
      status("Listen to audio")
      tap("Listen to audio")
      let play = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Play")).firstMatch
      XCTAssertTrue(play.waitForExistence(timeout: 15), app.debugDescription)
      play.tap()
      let pause = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Pause")).firstMatch
      XCTAssertTrue(pause.waitForExistence(timeout: 5), app.debugDescription)
      let playback = XCTAttachment(screenshot: app.screenshot())
      playback.name = "phase1-audio-playing-" + target; playback.lifetime = .keepAlways; add(playback)
      let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Close"])).firstMatch
      XCTAssertTrue(done.waitForExistence(timeout: 20), app.debugDescription)
      done.tap()
      tap("Save a copy")
      let name = "Phase1-Audio-" + UUID().uuidString.lowercased() + "." + target
      enter(name); status("Will save as: " + name); tap("Choose destination")
      let open = app.buttons["Open"].firstMatch
      XCTAssertTrue(open.waitForExistence(timeout: 20), app.debugDescription); open.tap()
      status("Saved copy verified.")
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "phase1-audio-" + target; attachment.lifetime = .keepAlways; add(attachment)
    }
  }
}

/// Recent entry removal and explicit private deletion on the owned simulator.
final class Phase1RecentUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private var rowIdentifier: String?
  private func tap(_ label: String, buttonOnly: Bool = true) {
    let predicate = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + "\n")
    let item = (buttonOnly ? app.buttons.matching(predicate) : app.descendants(matching: .any).matching(predicate)).firstMatch
    for _ in 0..<14 {
      if item.waitForExistence(timeout: 1), item.isHittable { item.tap(); return }
      app.swipeUp()
    }
    XCTFail("Missing action \(label): \(app.debugDescription)")
  }
  private func status(_ prefix: String) {
    let value = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    for _ in 0..<12 { if value.waitForExistence(timeout: 2) { return }; app.swipeUp() }
    XCTFail("Missing status \(prefix): \(app.debugDescription)")
  }
  /// Opens the exact current row. The redesigned row has no separate Open
  /// result button: the row body itself opens the job (its inline tonal
  /// Restart/Review/Check button is hidden from accessibility).
  private func openCurrentRow() {
    guard let id = rowIdentifier else { XCTFail("Missing current-row binding"); return }
    let row = app.otherElements[id].firstMatch
    for _ in 0..<12 {
      if row.waitForExistence(timeout: 1), row.frame.height > 0 {
        let bodies = app.buttons.allElementsBoundByIndex.filter {
          $0.isHittable && !$0.label.hasPrefix("Manage entry") &&
            row.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        if bodies.count == 1 { bodies[0].tap(); return }
      }
      app.swipeDown()
    }
    XCTFail("Missing open target on exact current row: \(id): \(app.debugDescription)")
  }
  private func showRemovedEntries() {
    tap("More options")
    let removed = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Removed entries (")).firstMatch
    XCTAssertTrue(removed.waitForExistence(timeout: 10), app.debugDescription); removed.tap()
    status("Removed entries")
  }
  private func manage(_ choice: String) {
    guard let id = rowIdentifier else { XCTFail("Missing current-row binding"); return }
    let row = app.otherElements[id].firstMatch
    let actions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Manage entry"))
    for _ in 0..<12 {
      if row.waitForExistence(timeout: 1), row.frame.height > 0 {
        // iOS flattens Flutter's identifier container beside its controls.
        // Bind the observed button bounds to the exact identifier's card.
        let candidates = actions.allElementsBoundByIndex.filter {
          $0.isHittable && row.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        if candidates.count == 1 { candidates[0].tap(); tap(choice, buttonOnly: false); return }
      }
      app.swipeDown()
    }
    XCTFail("Missing management action on exact current row: \(id): \(app.debugDescription)")
  }
  private func deletedCurrentRow() {
    guard let id = rowIdentifier else { XCTFail("Missing current-row binding"); return }
    let row = app.otherElements[id].firstMatch
    let states = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "App result deleted"))
    for _ in 0..<12 {
      if row.waitForExistence(timeout: 2), row.frame.height > 0 {
        let candidates = states.allElementsBoundByIndex.filter {
          $0.frame.height > 0 && $0.frame.height <= row.frame.height + 1 &&
          row.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        if candidates.count == 1 { return }
      }
      app.swipeDown()
    }
    XCTFail("Exact current Recent row did not recover Deleted: \(app.debugDescription)")
  }
  func testRecentRemovalAndPrivateDeletion() throws {
    continueAfterFailure = false
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], "ClipSail-Phase1-Photos")
    app.terminate(); app.launch()
    tap("Extract or convert audio", buttonOnly: false); tap("Photos & videos")
    let original = app.images.matching(NSPredicate(format:
      "label BEGINSWITH[c] %@ AND label CONTAINS %@ AND (label CONTAINS %@ OR label CONTAINS[c] %@)",
      "Video", "13:00", "0:03", "three seconds"))
    XCTAssertTrue(original.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertEqual(original.count, 1)
    original.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    status("Imported copy verified."); tap("Continue"); tap("MP3 · widely supported")
    tap("Convert audio"); status("Conversion complete"); tap("View result"); status("Listen to audio")
    tap("Save a copy")
    let name = "Phase1-Recent-" + UUID().uuidString.lowercased() + ".mp3"
    let field = app.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    for _ in 0..<3 {
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
      if app.keyboards.firstMatch.waitForExistence(timeout: 2) { break }
    }
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    let old = field.value as? String ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + name)
    status("Will save as: " + name); tap("Choose destination")
    let open = app.buttons["Open"].firstMatch
    XCTAssertTrue(open.waitForExistence(timeout: 20)); open.tap(); status("Saved copy verified.")
    tap("Convert another file"); tap("Library", buttonOnly: false); status("Library")
    let current = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recent-job-")).firstMatch
    XCTAssertTrue(current.waitForExistence(timeout: 30), app.debugDescription)
    rowIdentifier = current.identifier
    let binding = XCTAttachment(string: current.identifier)
    binding.name = "phase1-recent-row-binding"; binding.lifetime = .keepAlways; add(binding)
    openCurrentRow(); status("Listen to audio")
    let back = app.buttons["Back"].firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 10)); back.tap(); status("Library")
    // Removal no longer asks for confirmation: it hides the entry and offers
    // Undo, which replaces the old Keep entry cancel path.
    // Undo restores silently (no second snackbar); the same entry must be back
    // in Library and still open.
    manage("Remove from Library"); status("Removed from Library"); tap("Undo")
    openCurrentRow(); status("Listen to audio"); tap("Back"); status("Library")
    manage("Remove from Library"); status("Removed from Library")
    showRemovedEntries()
    openCurrentRow(); status("Listen to audio"); tap("Back")
    status("Removed entries")
    manage("Restore to Library"); status("Restored to Library"); tap("Back to Library")
    manage("Delete app-owned result"); tap("Keep result")
    manage("Delete app-owned result"); tap("Delete app result"); status("App-owned result deleted.")
    deletedCurrentRow()
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "phase1-recent-deleted"; attachment.lifetime = .keepAlways; add(attachment)
    app.terminate(); app.launch(); tap("Library", buttonOnly: false)
    deletedCurrentRow()
  }
}


final class Phase1RetentionUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private func tap(_ label: String, prefix: Bool = false) {
    let predicate = NSPredicate(format: prefix ? "label BEGINSWITH %@" : "label == %@ OR label BEGINSWITH %@", argumentArray: prefix ? [label] : [label, label + "\n"])
    let item = app.descendants(matching: .any).matching(predicate).firstMatch
    for _ in 0..<14 {
      if item.waitForExistence(timeout: 1), item.isHittable { item.tap(); return }
      app.swipeUp()
    }
    XCTFail("Missing action \(label): \(app.debugDescription)")
  }
  private func status(_ label: String) {
    let item = app.descendants(matching: .any).matching(NSPredicate(format:"label BEGINSWITH %@",label)).firstMatch
    for _ in 0..<12 { if item.waitForExistence(timeout:2) { return }; app.swipeUp() }
    XCTFail("Missing status \(label): \(app.debugDescription)")
  }
  func testExpiryShowsReselectGuidance() {
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], "ClipSail-Phase1-Photos")
    continueAfterFailure = false
    app.launch()
    tap("Settings"); tap("App storage",prefix:true)
    status("Storage checked."); status("Managed storage:")
    let usage = XCTAttachment(screenshot:app.screenshot()); usage.name="phase1-retention-storage"; usage.lifetime = .keepAlways; add(usage)
    tap("Back")
    tap("Library"); tap("More options"); tap("Removed entries (",prefix:true)
    let row = app.otherElements.matching(NSPredicate(format:"identifier BEGINSWITH %@","recent-job-retention-expired-")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout:15))
    let rowId = row.identifier
    let binding = XCTAttachment(string:rowId); binding.name="phase1-retention-row-binding"; binding.lifetime = .keepAlways; add(binding)
    // The redesigned row has no "Review job" button; its body opens the job.
    // The inline Restart/Review button is hidden from accessibility.
    let matches = app.buttons.allElementsBoundByIndex.filter { !$0.label.hasPrefix("Manage entry") && $0.isHittable && row.frame.contains(CGPoint(x:$0.frame.midX,y:$0.frame.midY)) }
    XCTAssertEqual(matches.count,1); matches[0].tap()
    status("The staged input has expired")
    XCTAssertEqual(app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","Restart conversion")).count,0)
    let expired = XCTAttachment(screenshot:app.screenshot()); expired.name="phase1-retention-expired"; expired.lifetime = .keepAlways; add(expired)
    app.terminate(); app.launch()
    tap("Library"); tap("More options"); tap("Removed entries (",prefix:true)
    let restoredRow = app.otherElements[rowId].firstMatch
    XCTAssertTrue(restoredRow.waitForExistence(timeout:15))
    let restoredActions = app.buttons.allElementsBoundByIndex.filter {
      !$0.label.hasPrefix("Manage entry") && $0.isHittable && restoredRow.frame.contains(CGPoint(x:$0.frame.midX,y:$0.frame.midY))
    }
    XCTAssertEqual(restoredActions.count,1); restoredActions[0].tap()
    status("The staged input has expired")
    XCTAssertEqual(app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","Restart conversion")).count,0)
    let relaunch = XCTAttachment(screenshot:app.screenshot()); relaunch.name="phase1-retention-relaunch"; relaunch.lifetime = .keepAlways; add(relaunch)
  }
}


final class Phase1DiagnosticUITests: DiagnosticUITests {
  private func productTap(_ label: String, prefix: Bool = false) {
    let predicate = NSPredicate(format: prefix ? "label BEGINSWITH %@" : "label == %@ OR label BEGINSWITH %@", argumentArray: prefix ? [label] : [label,label + "\n"])
    for _ in 0..<16 {
      let item = app.descendants(matching:.any).matching(predicate).firstMatch
      if item.waitForExistence(timeout:1), item.isHittable { item.tap(); return }
      app.swipeUp()
    }
    XCTFail("Missing product help action \(label): \(app.debugDescription)")
  }
  private func productStatus(_ label: String) {
    if label == "hello@clipsail.app" {
      for _ in 0..<16 {
        let contact = app.descendants(matching:.any).matching(identifier:"support-contact-email").firstMatch
        if contact.waitForExistence(timeout:1) {
          XCTAssertEqual(contact.value as? String,label,"Support email must expose the exact selectable value")
          return
        }
        app.swipeUp()
      }
      XCTFail("Missing support email: \(app.debugDescription)"); return
    }
    for _ in 0..<16 {
      let item = app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@ OR value == %@",label,label)).firstMatch
      if item.waitForExistence(timeout:1) { return }; app.swipeUp()
    }
    XCTFail("Missing help text \(label): \(app.debugDescription)")
  }
  override func openPreview() {
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"],"ClipSail-Phase1-Photos")
    productTap("Settings"); productTap("Privacy",prefix:true)
    productStatus("Processing stays on your device"); productTap("Back")
    app.swipeDown(); productTap("Contact support",prefix:true)
    productStatus("hello@clipsail.app")
    let help = XCTAttachment(screenshot:app.screenshot()); help.name="phase1-help-contact"; help.lifetime = .keepAlways; add(help)
    productTap("Back"); productStatus("Version ")
    app.swipeDown(); productTap("Create support report",prefix:true)
  }
}

/// Native accessibility roles and read-only navigation; no media picker actions.
final class Phase1AccessibilityUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
  private func button(_ label: String) -> XCUIElement {
    for _ in 0..<24 {
      let node = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + "\n")).firstMatch
      // A lazily built card can initially expose only a sliver at the
      // viewport edge. Reveal its usable bounds before measuring/activating.
      if node.waitForExistence(timeout: 0.5), node.isHittable,
         node.frame.height >= 43.5, node.frame.width >= 43.5 { return node }
      app.swipeUp()
    }
    XCTFail("Missing accessible button \(label): \(app.debugDescription)")
    return app.buttons.firstMatch
  }
  private func back() {
    let node = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Back")).firstMatch
    XCTAssertTrue(node.waitForExistence(timeout: 5)); XCTAssertTrue(node.isHittable)
    node.tap()
  }
  func testNavigationRolesAndContactTargets() {
    continueAfterFailure = false
    XCTAssertEqual(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], "ClipSail-Phase1-Photos")
    app.terminate(); app.launch()
    // First-run Home: one identified row per task (NativeUiIds.homeTask), then that task's source page.
    for (id, task) in [("video", "Convert to MP4"), ("compress", "Make smaller"), ("audio", "Extract audio")] {
      let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Photos & videos")).firstMatch
      XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "clipsail.home.task.id-" + id).firstMatch.waitForExistence(timeout: 30), app.debugDescription)
      for _ in 0..<3 {
        button(task).tap()
        if photos.waitForExistence(timeout: 3) || app.descendants(matching: .any).matching(identifier: "clipsail.route.source").firstMatch.exists { break }
      }
      XCTAssertTrue(photos.waitForExistence(timeout: 60), app.debugDescription)
      _ = button("Photos & videos")
      _ = button(id == "audio" ? "Files · video or audio" : "Files")
      let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "accessible-source-" + task; shot.lifetime = .keepAlways; add(shot)
      back()
    }
    // Bottom tabs carry the tab role, which XCTest does not report as a button.
    // Wait out the return transition before looking for the one visible tab.
    var tabs: [XCUIElement] = []
    let tabDeadline = Date().addingTimeInterval(10)
    repeat {
      tabs = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Settings"))
        .allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY > app.frame.height * 0.75 }
    } while tabs.count != 1 && Date() < tabDeadline
    XCTAssertEqual(tabs.count, 1, app.debugDescription)
    XCTAssertGreaterThanOrEqual(tabs[0].frame.height, 43.5); tabs[0].tap()
    button("Privacy").tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Processing stays on your device")).firstMatch.waitForExistence(timeout: 5))
    back(); app.swipeDown(); button("Contact support").tap()
    for _ in 0..<24 {
      let contact = app.descendants(matching: .any).matching(identifier: "support-contact-email").firstMatch
      if contact.waitForExistence(timeout: 0.5), contact.isHittable, contact.frame.height >= 43.5 {
        XCTAssertEqual(contact.value as? String, "hello@clipsail.app")
        XCTAssertGreaterThanOrEqual(contact.frame.height, 43.5)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "accessible-help-contact"; shot.lifetime = .keepAlways; add(shot)
        return
      }
      app.swipeUp()
    }
    XCTFail("Support contact missing: \(app.debugDescription)")
  }
}

/// Host retains one bounded private volume across each real process death.
/// This test selects actual local folders and observes termination only; host
/// assertions separately verify full-volume recovery, receipts and copy bytes.
final class ExportFullVolumeUITests: XCTestCase {
  func testLocalExportDeathBoundaries() throws {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    func log(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    XCTAssertTrue(app.staticTexts["Ready for bounded volume"].firstMatch.waitForExistence(timeout: 90))
    log("EXPORT_FULL_UI_READY")
    for phase in ["selected", "writing", "copied", "verified"] {
      XCTAssertTrue(app.staticTexts["Choose export crash: " + phase].firstMatch.waitForExistence(timeout: 120), app.debugDescription)
      let proceed = app.buttons["Continue storage picker"].firstMatch
      XCTAssertTrue(proceed.waitForExistence(timeout: 10)); proceed.tap()
      let open = app.buttons["Open"].firstMatch
      XCTAssertTrue(open.waitForExistence(timeout: 25), app.debugDescription)
      open.tap()
      log("EXPORT_FULL_UI_SELECTED " + phase)
      let stopped = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.state == .notRunning }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [stopped], timeout: 45), .completed)
      log("EXPORT_FULL_UI_STOPPED " + phase)
    }
  }
}


final class PerformanceUITests: XCTestCase {
  func testUserStartedMeasurement() throws {
    #if !PERFORMANCE_LAB || targetEnvironment(simulator)
    throw XCTSkip("Opted-in physical Release performance qualification")
    #else
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.example.videoConverter")
    app.terminate(); app.launch()
    let start = app.buttons["Start performance conversion"]
    XCTAssertTrue(start.waitForExistence(timeout: 45), app.debugDescription)
    let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: start)
    XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 45), .completed)
    start.tap()
    XCTAssertTrue(app.staticTexts["Performance measurement recorded"].waitForExistence(timeout: 240), app.debugDescription)
    app.terminate()
    #endif
  }
}
