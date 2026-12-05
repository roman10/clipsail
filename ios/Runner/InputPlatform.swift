import CryptoKit
import Darwin
import Flutter
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The same bound applies to provider metadata and every actual copy chunk.
enum InputByteLimit {
  static let maximum: Int64 = 500_000_000
  static func acceptsReported(_ bytes: Int64?) -> Bool {
    guard let bytes else { return true }
    return bytes >= 0 && bytes <= maximum
  }
  static func acceptsChunk(copied: Int64, count: Int) -> Bool {
    copied >= 0 && copied <= maximum && count >= 0 && Int64(count) <= maximum - copied
  }
}

enum StorageFault: Error {
  case unavailable, insufficient
  var category: String { self == .insufficient ? "insufficientStorage" : "storageUnavailable" }
}
enum StorageCapacity {
  static let reserve: Int64 = 16 * 1024 * 1024
  static func available(_ directory: URL) throws -> Int64 {
    do {
      var query = directory
      query.removeAllCachedResourceValues()
      let values = try query.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
      let known = [values.volumeAvailableCapacityForImportantUsage,
        values.volumeAvailableCapacity.map { Int64($0) }].compactMap { $0 }.filter { $0 >= 0 }
      guard let capacity = known.min() else { throw StorageFault.unavailable }
      return capacity
    } catch { throw StorageFault.unavailable }
  }
  static func isFull(_ error: Error) -> Bool {
    var current: NSError? = error as NSError
    for _ in 0..<8 {
      guard let value = current else { return false }
      if value.domain == NSPOSIXErrorDomain && value.code == Int(ENOSPC) ||
          value.domain == NSCocoaErrorDomain && value.code == NSFileWriteOutOfSpaceError { return true }
      current = value.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }
  static func require(_ directory: URL, bytes: Int64 = 0) throws {
    let capacity = try available(directory)
    if bytes < 0 || capacity < reserve || bytes > capacity - reserve { throw StorageFault.insufficient }
  }
}

#if DEBUG
/// Timing only: the native filesystem supplies the actual error.
enum StorageIoGate {
  private static let lock = NSLock()
  private static var kind: String?, attempt: String?
  private static var held = false, pause = true, boundedDestination = false
  static func configure(_ operation: String, id: String, pause: Bool = true, boundedDestination: Bool = false) throws {
    guard ["input", "export"].contains(operation),
      id.range(of: "^[A-Za-z0-9-]{8,120}$", options: .regularExpression) != nil else { throw CocoaError(.fileReadCorruptFile) }
    lock.lock(); defer { lock.unlock() }; kind = operation; attempt = id; held = false
    Self.pause = pause; Self.boundedDestination = boundedDestination
  }
  private static func directory() throws -> URL {
    try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("phase0-storage-harness", isDirectory: true)
  }
  private static func write(_ name: String, _ value: [String: Any]) throws {
    try JSONSerialization.data(withJSONObject: value).write(to: directory().appendingPathComponent(name + ".json"), options: .atomic)
  }
  static func controlledExportDirectory(_ id: String) throws -> URL? {
    lock.lock(); let matches = kind == "export" && attempt == id && boundedDestination; lock.unlock()
    if !matches { return nil }
    let target = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Exports", isDirectory: true)
    let values = try target.resourceValues(forKeys: [.volumeTotalCapacityKey, .isDirectoryKey])
    guard values.isDirectory == true, let total = values.volumeTotalCapacity, total > 32*1024*1024 && total <= 64*1024*1024,
      let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: target.appendingPathComponent(".phase0-bounded-volume.json"))) as? [String: Any],
      let bootstrap = try JSONSerialization.jsonObject(with: Data(contentsOf: directory().appendingPathComponent("bootstrap.json"))) as? [String: Any],
      marker["run"] as? String == bootstrap["run"] as? String,
      marker["maximumBytes"] as? Int == 64*1024*1024 else { throw CocoaError(.fileWriteUnknown) }
    return target
  }
  static func beforeWrite(_ operation: String, id: String, copied: Int64, flush: () throws -> Void = {}) throws {
    lock.lock()
    let matches = kind == operation && attempt == id && !held && pause && copied > 0
    if matches { held = true }; lock.unlock()
    if !matches { return }
    try flush()
    try write("io-gate", ["kind": operation, "attempt": id, "pid": ProcessInfo.processInfo.processIdentifier, "copied": copied, "held": true])
    let release = try directory().appendingPathComponent("io-release.json")
    let deadline = Date().addingTimeInterval(45)
    while Date() < deadline {
      if let data = try? Data(contentsOf: release), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], value["attempt"] as? String == id { return }
      Thread.sleep(forTimeInterval: 0.025)
    }
    throw CocoaError(.fileWriteUnknown)
  }
  static func failed(_ operation: String, id: String, error: Error) {
    lock.lock(); let matches = kind == operation && attempt == id && held; lock.unlock()
    if matches { try? write("io-failure", ["kind": operation, "attempt": id, "nativeEnospc": StorageCapacity.isFull(error), "syntheticStorageFault": error is StorageFault]) }
  }
}
#endif

/// Provider URLs are borrowed only for this import. Only private committed
/// receipts cross the boundary into conversion. Bounded display labels are
/// presentation metadata only and never authorize a path or provider access.
final class InputPlatform: NSObject, FlutterPlugin, FlutterStreamHandler,
  UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
  private final class Attempt {
    let id: String, kind: String
    let callback: FlutterResult
    let lock = NSLock()
    var canceled = false, committed = false, finished = false, ownsPending = false
    var io: FileHandle?
    var coordinator: NSFileCoordinator?
    var providerProgress: Progress?
    var batchID: String?
    init(_ id: String, _ kind: String, _ callback: @escaping FlutterResult) {
      self.id = id; self.kind = kind; self.callback = callback
    }
    func check() throws {
      lock.lock(); defer { lock.unlock() }
      if canceled { throw Fault.category("canceled") }
    }
  }
  private enum Fault: Error { case category(String) }
  private struct BatchSource {
    let url: URL?
    let provider: NSItemProvider?
    let scoped: Bool
  }
  private final class BatchState {
    let id: String, kind: String
    let limit: Int
    let callback: FlutterResult
    var canceled = false, picking = true, finished = false
    var sources: [BatchSource] = []
    var entries: [[String: Any]] = []
    init(_ id: String, _ kind: String, _ limit: Int, _ callback: @escaping FlutterResult) {
      self.id = id; self.kind = kind; self.limit = limit; self.callback = callback
    }
  }
  private static var batchState: BatchState?
  private final class Delivery {
    let id = UUID().uuidString
    let urls: [URL]
    let scoped: [Bool]
    var selected: Int?
    var url: URL { urls[selected ?? 0] }
    var sharedDirectory: URL?
    var displayName: String?
    var status = "waiting", attempt: String?, error: String?
    convenience init(_ url: URL) { self.init([url]) }
    init(_ urls: [URL]) {
      self.urls = urls; scoped = urls.map { $0.startAccessingSecurityScopedResource() }
      selected = urls.count == 1 ? 0 : nil
      status = urls.count > 1 ? "choosing" : "waiting"
    }
    func release() { for (index, url) in urls.enumerated() { if scoped[index] { url.stopAccessingSecurityScopedResource() } } }
  }
  private static var inbox: [Delivery] = []
  // Access only on worker. Reserve before publishing to main: a later scan can
  // otherwise queue an interrupted delivery while a successful main callback
  // deletes its handoff and clears the delivery's mutable sharedDirectory.
  private static var sharedScanClaims = Set<String>()
  private static weak var shared: InputPlatform?
  private var inboundEvents: FlutterEventSink?
  private final class InboxStream: NSObject, FlutterStreamHandler {
    weak var owner: InputPlatform?
    init(_ owner: InputPlatform) { self.owner = owner }
    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? { owner?.inboundEvents = events; events(NSNull()); return nil }
    func onCancel(withArguments arguments: Any?) -> FlutterError? { owner?.inboundEvents = nil; return nil }
  }
  private var inboxStream: InboxStream?
  /// Open In URLs are borrowed only until a private input receipt commits.
  /// A cold scene can arrive before the Flutter registrar exists.
  static func receiveInbound(_ url: URL) { receiveInbound([url]) }
  static func receiveInbound(_ urls: [URL]) {
    let item = Delivery(urls)
    if urls.isEmpty || urls.count > 32 || urls.contains(where: { !$0.isFileURL }) || inbox.filter({ ["choosing", "waiting", "importing"].contains($0.status) }).count >= 4 {
      item.status = "failed"; item.error = "unavailable"; item.release()
    }
    inbox.append(item); shared?.drainInbound(); shared?.inboundEvents?(NSNull())
  }
  /// Discard only recognized regular shared private files; unexpected layouts
  /// and links are retained. This never targets a provider or app input/result.
  private static func discardSharedHandoff(_ directory: URL) throws {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "ClipSailAppGroup") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
      directory.deletingLastPathComponent().standardizedFileURL == container.appendingPathComponent("inbound", isDirectory: true).standardizedFileURL else { throw Fault.category("failed") }
    let parent = directory.deletingLastPathComponent()
    let parentValues = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard parentValues.isDirectory == true, parentValues.isSymbolicLink != true else { throw Fault.category("failed") }
    let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard values.isDirectory == true, values.isSymbolicLink != true else { throw Fault.category("failed") }
    let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    for child in children {
      let attributes = try child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard ["source.media", "delivery.json"].contains(child.lastPathComponent), attributes.isRegularFile == true,
        attributes.isSymbolicLink != true else { throw Fault.category("failed") }
    }
    try FileManager.default.removeItem(at: directory)
  }
  /// Presentation only; never used to construct an import or provider path.
  static func sharedDisplayName(_ value: Any?) -> String? {
    guard let value = value as? String else { return nil }
    let scalars = value.unicodeScalars.prefix(128).filter {
      !CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != "\\"
    }
    let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }
  /// Only a receipt-committed extension handoff is eligible. Claimed handoffs
  /// surviving process death are surfaced as interrupted, never auto-replayed.
  static func scanSharedInbox() {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "ClipSailAppGroup") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return }
    worker.async {
      let root = container.appendingPathComponent("inbound", isDirectory: true)
      guard let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        rootValues.isDirectory == true, rootValues.isSymbolicLink != true else { return }
      // A live extension owns this lock from before pending creation through
      // commit. Never offer its partially written file for discard/import.
      let lockFD = Darwin.open(root.appendingPathComponent(".inbound.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, mode_t(0o600))
      guard lockFD >= 0 else { return }
      defer { flock(lockFD, LOCK_UN); Darwin.close(lockFD) }
      guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { return }
      guard let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
      // Keep ownership while its directory exists (including failed imports).
      // Missing directories cannot be scanned again; pruning them bounds this
      // set to the inbox on disk, rather than all shares in the process lifetime.
      sharedScanClaims.formIntersection(Set(children.map { $0.standardizedFileURL.path }))
      for original in children {
        guard !sharedScanClaims.contains(original.standardizedFileURL.path) else { continue }
        let name = original.lastPathComponent
        let ready = name.hasPrefix("ready-")
        let pending = name.hasPrefix("pending-")
        guard ready || pending || name.hasPrefix("claimed-") else { continue }
        let id = String(name.dropFirst(ready ? 6 : 8))
        guard (try? InputStore.identifier(id)) != nil else { continue }
        do {
          let values = try original.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
          guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
          if pending {
            // Pending extension copies were never committed. Expose an explicit
            // discard; never open/import or resume their source bytes.
            sharedScanClaims.insert(original.standardizedFileURL.path)
            DispatchQueue.main.async {
              guard !inbox.contains(where: { $0.sharedDirectory == original }) else { return }
              let item = Delivery(original.appendingPathComponent("source.media"))
              item.sharedDirectory = original; item.status = "failed"; item.error = "canceled"
              inbox.append(item); shared?.inboundEvents?(NSNull())
            }
            continue
          }
          let receiptURL = original.appendingPathComponent("delivery.json")
          let source = original.appendingPathComponent("source.media")
          let sourceValues = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
          let receiptValues = try receiptURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
          guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true,
            receiptValues.isRegularFile == true, receiptValues.isSymbolicLink != true,
            let receiptSize = receiptValues.fileSize, receiptSize < 4096,
            let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any],
            receipt["schemaVersion"] as? Int == 1, receipt["id"] as? String == id,
            receipt["file"] as? String == "source.media", let bytes = receipt["bytes"] as? Int64,
            bytes > 0, bytes <= InputByteLimit.maximum, Int64(sourceValues.fileSize ?? -1) == bytes,
            let sha = receipt["sha256"] as? String else { continue }
          let handle = try FileHandle(forReadingFrom: source)
          defer { try? handle.close() }
          var digest = SHA256(), count: Int64 = 0
          while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            count += Int64(data.count); guard count <= bytes else { throw CocoaError(.fileReadCorruptFile) }
            digest.update(data: data)
          }
          guard count == bytes, digest.finalize().map({ String(format: "%02x", $0) }).joined() == sha else { continue }
          let claimed = root.appendingPathComponent("claimed-" + id, isDirectory: true)
          if ready { try FileManager.default.moveItem(at: original, to: claimed) }
          sharedScanClaims.insert(claimed.standardizedFileURL.path)
          DispatchQueue.main.async {
            guard !inbox.contains(where: { $0.sharedDirectory == claimed }) else { return }
            let item = Delivery(claimed.appendingPathComponent("source.media"))
            item.sharedDirectory = claimed
            item.displayName = Self.sharedDisplayName(receipt["displayName"])
            if !ready { item.status = "failed"; item.error = "canceled" }
            inbox.append(item); shared?.drainInbound(); shared?.inboundEvents?(NSNull())
          }
        } catch { continue }
      }
    }
  }
  private func drainInbound() {
    guard Self.batchState == nil, let item = Self.inbox.first(where: { $0.status == "waiting" && $0.selected != nil }) else { return }
    Self.owner.lock()
    guard Self.active == nil else { Self.owner.unlock(); return }
    let id = UUID().uuidString
    let state = Attempt(id, "files") { value in
      if let error = value as? FlutterError { item.status = "failed"; item.error = error.code }
      else if value as? Bool == true { item.status = "staged" }
      else { item.status = "failed"; item.error = "canceled" }
      item.release()
      // The shared handoff is app-owned. Retain failed/interrupted handoffs until
      // explicit dismissal; never retry provider access or encode on startup.
      if item.status == "staged", let directory = item.sharedDirectory {
        try? Self.discardSharedHandoff(directory)
        item.sharedDirectory = nil
      }
      self.inboundEvents?(NSNull()); self.drainInbound()
    }
    Self.active = state; local = state; Self.owner.unlock()
    item.status = "importing"; item.attempt = id; inboundEvents?(NSNull())
    Self.worker.async {
      do {
        try self.store.prepare(id, kind: "files"); state.ownsPending = true
        self.stage(state, url: item.url, displayName: item.displayName ?? item.url.lastPathComponent)
      } catch { self.fail(state, error) }
    }
  }
  private static let owner = NSLock()
  private static var active: Attempt?
  private static let worker = DispatchQueue(label: "video-converter.inputs", qos: .userInitiated)
  private let store = InputStore()
  private var events: FlutterEventSink?
  private var local: Attempt?
  private weak var picker: UIViewController?
  #if DEBUG
  private let testLock = NSLock()
  private var testPhase: String?
  private var reachedTestPhase: String?
  #endif
  private func testGate(_ phase: String, id: String) throws {
    #if DEBUG
    testLock.lock(); let hold = testPhase == phase; testLock.unlock()
    if !hold { return }
    let directory = try store.root().appendingPathComponent("phase0-input-harness", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let marker = directory.appendingPathComponent("gate.json")
    var value: [String: Any] = ["phase": phase, "attempt": id, "pid": ProcessInfo.processInfo.processIdentifier, "held": true]
    try store.write(marker, value)
    testLock.lock(); reachedTestPhase = phase; testLock.unlock()
    defer {
      testLock.lock(); reachedTestPhase = nil; testLock.unlock()
      value["held"] = false; try? store.write(marker, value)
    }
    _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 45)
    throw Fault.category("canceled")
    #endif
  }
  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = InputPlatform()
    shared = instance
    instance.inboxStream = InboxStream(instance)
    FlutterEventChannel(name: "video_converter/inbound_events", binaryMessenger: registrar.messenger()).setStreamHandler(instance.inboxStream)
    instance.drainInbound()
    scanSharedInbox()
    registrar.addMethodCallDelegate(instance, channel: FlutterMethodChannel(
      name: "video_converter/input_platform", binaryMessenger: registrar.messenger()))
    FlutterEventChannel(name: "video_converter/input_events", binaryMessenger: registrar.messenger()).setStreamHandler(instance)
  }
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.events = events; return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? { events = nil; return nil }
  private func event(_ state: Attempt, _ phase: String, _ bytes: Int64 = 0, _ total: Int64? = nil) {
    DispatchQueue.main.async {
      self.events?(["attempt": state.id, "phase": phase, "bytes": bytes, "batch": state.batchID as Any? ?? NSNull(), "total": total.map { NSNumber(value: $0) as Any } ?? NSNull()])
    }
  }
  private func root() throws -> UIViewController {
    guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
      root.presentedViewController == nil else { throw Fault.category("busy") }
    return root
  }
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      #if DEBUG
      case "configureInputTest":
        guard let phase = args["phase"] as? String, ["none", "picker", "writing", "verified", "committed"].contains(phase) else { throw Fault.category("failed") }
        testLock.lock(); testPhase = phase; reachedTestPhase = nil; testLock.unlock()
        result(nil)
      case "inputTestStatus":
        testLock.lock(); let phase = reachedTestPhase; testLock.unlock(); result(phase)
      #endif
      case "inboundList":
        result(Self.inbox.map { item -> [String: Any] in
          ["id": item.id, "status": item.status, "count": min(item.urls.count, 32),
           "names": item.status == "choosing" ? item.urls.prefix(32).map { String(String.UnicodeScalarView($0.lastPathComponent.unicodeScalars.prefix(128))) } : [],
           "attempt": item.attempt as Any? ?? NSNull(), "error": item.error as Any? ?? NSNull()]
        })
      case "inboundChoose":
        guard let item = Self.inbox.first(where: { $0.id == args["id"] as? String }),
          item.status == "choosing", let index = args["index"] as? Int,
          item.urls.indices.contains(index) else { throw Fault.category("unavailable") }
        item.selected = index; item.status = "waiting"; drainInbound(); inboundEvents?(NSNull()); result(nil)
      case "inboundDismiss":
        if let index = Self.inbox.firstIndex(where: { $0.id == args["id"] as? String }) {
          guard Self.inbox[index].status != "importing" else { throw Fault.category("busy") }
          let item = Self.inbox[index]
          if let directory = item.sharedDirectory { try Self.discardSharedHandoff(directory) }
          if ["choosing", "waiting"].contains(item.status) { item.release() }
          Self.inbox.remove(at: index)
        }
        inboundEvents?(NSNull()); result(nil)
      case "acquireMany":
        let root = try root()
        guard let raw = args["batch"] as? String, let kind = args["kind"] as? String,
          let limit = args["limit"] as? Int, (1...20).contains(limit), ["files", "photos"].contains(kind) else { throw Fault.category("failed") }
        let id = try InputStore.identifier(raw)
        Self.owner.lock()
        guard Self.active == nil && Self.batchState == nil else { Self.owner.unlock(); throw Fault.category("busy") }
        let batch = BatchState(id, kind, limit, result)
        let state = Attempt(id, kind) { value in
          if let error = value as? FlutterError { self.finishBatch(batch, canceled: error.code == "canceled", error: error.code == "canceled" ? nil : error.code) }
          else { self.finishBatch(batch, canceled: true) }
        }
        state.batchID = id
        Self.batchState = batch; Self.active = state; local = state; Self.owner.unlock()
        event(state, "choosing")
        if kind == "photos" {
          var config = PHPickerConfiguration(); config.filter = .videos; config.selectionLimit = limit
          config.preferredAssetRepresentationMode = .current
          let picker = PHPickerViewController(configuration: config); picker.delegate = self; self.picker = picker
          root.present(picker, animated: true)
        } else {
          let picker = UIDocumentPickerViewController(forOpeningContentTypes: MediaInputTypes.documentTypes, asCopy: false)
          picker.allowsMultipleSelection = limit > 1; picker.delegate = self; self.picker = picker
          picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
          root.present(picker, animated: true)
        }
      case "acquire":
        let root = try root()
        guard let raw = args["attempt"] as? String, let kind = args["kind"] as? String,
          ["files", "photos"].contains(kind) else { throw Fault.category("failed") }
        let id = try InputStore.identifier(raw)
        let state = Attempt(id, kind, result)
        Self.owner.lock()
        guard Self.active == nil && Self.batchState == nil else {
          Self.owner.unlock(); throw Fault.category("busy")
        }
        Self.active = state; local = state; Self.owner.unlock()
        Self.worker.async {
          do {
            try self.store.prepare(id, kind: kind); state.ownsPending = true; try state.check()
            DispatchQueue.main.async {
              do {
                try state.check(); self.event(state, "choosing")
                if kind == "photos" {
                  var config = PHPickerConfiguration()
                  config.filter = .videos; config.selectionLimit = 1
                  config.preferredAssetRepresentationMode = .current
                  let picker = PHPickerViewController(configuration: config)
                  picker.delegate = self; self.picker = picker
                  root.present(picker, animated: true)
                } else {
                  let picker = UIDocumentPickerViewController(forOpeningContentTypes: MediaInputTypes.documentTypes, asCopy: false)
                  picker.allowsMultipleSelection = false; picker.delegate = self
                  picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                  self.picker = picker; root.present(picker, animated: true)
                }
                Self.worker.async { do { try self.testGate("picker", id: state.id) } catch { self.fail(state, error) } }
              } catch { Self.worker.async { self.fail(state, error) } }
            }
          } catch { self.fail(state, error) }
        }
      case "cancelInput":
        let requested = args["attempt"] as? String
        if let batch = Self.batchState, batch.id == requested { batch.canceled = true }
        if let state = local, state.id == requested || state.batchID == requested {
          state.lock.lock()
          if !state.committed { state.canceled = true }
          let io = state.io, coordinator = state.coordinator, progress = state.providerProgress
          state.lock.unlock()
          DispatchQueue.global(qos: .userInitiated).async { try? io?.close() }
          DispatchQueue.global(qos: .userInitiated).async { coordinator?.cancel(); progress?.cancel() }
          if let picker = picker {
            self.picker = nil
            picker.dismiss(animated: true)
            Self.worker.async { self.fail(state, Fault.category("canceled")) }
          } else if progress != nil && io == nil && coordinator == nil {
            // A provider need not deliver its load callback promptly after
            // cancellation. A later callback still observes the canceled flag.
            Self.worker.async { self.fail(state, Fault.category("canceled")) }
          }
        }
        result(nil)
      case "recoverInputs":
        Self.owner.lock(); let busy = Self.active != nil; Self.owner.unlock()
        if Self.batchState != nil || busy && !Self.inbox.contains(where: { $0.status == "importing" }) { throw Fault.category("busy") }
        Self.worker.async {
          do {
            let value = try self.store.recover()
            DispatchQueue.main.async { result(value) }
          } catch { DispatchQueue.main.async { result(FlutterError(code: "failed", message: nil, details: nil)) } }
        }
      default: result(FlutterMethodNotImplemented)
      }
    } catch { result(FlutterError(code: code(error), message: nil, details: nil)) }
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard picker === controller else { return }
    picker = nil
    if let state = local { Self.worker.async { self.fail(state, Fault.category("canceled")) } }
  }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard picker === controller else { return }
    picker = nil
    if let batch = Self.batchState, batch.picking, local?.batchID == batch.id {
      releaseBatchPicker(batch)
      guard urls.count <= batch.limit else { finishBatch(batch, error: "tooMany"); return }
      batch.sources = urls.map { BatchSource(url: $0, provider: nil, scoped: $0.startAccessingSecurityScopedResource()) }
      if urls.isEmpty { finishBatch(batch, canceled: true) } else { nextBatchItem(batch) }
      return
    }
    guard let state = local, let url = urls.first else { return }
    let scoped = url.startAccessingSecurityScopedResource()
    Self.worker.async {
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      self.stage(state, url: url, displayName: url.lastPathComponent)
    }
  }
  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard self.picker === picker else { picker.dismiss(animated: true); return }
    self.picker = nil
    if let batch = Self.batchState, batch.picking, local?.batchID == batch.id {
      picker.dismiss(animated: true); releaseBatchPicker(batch)
      guard results.count <= batch.limit else { finishBatch(batch, error: "tooMany"); return }
      batch.sources = results.map { BatchSource(url: nil, provider: $0.itemProvider, scoped: false) }
      if results.isEmpty { finishBatch(batch, canceled: true) } else { nextBatchItem(batch) }
      return
    }
    guard let state = local else { picker.dismiss(animated: true); return }
    picker.dismiss(animated: true)
    guard let provider = results.first?.itemProvider else {
      Self.worker.async { self.fail(state, Fault.category("canceled")) }; return
    }
    event(state, "waiting")
    let displayName = provider.suggestedName.map { String(String.UnicodeScalarView($0.unicodeScalars.prefix(128))) }
    let progress = provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, error in
      guard let url = url, error == nil else {
        Self.worker.async { self.fail(state, error ?? Fault.category("unavailable")) }; return
      }
      // The system deletes this temporary file when the completion returns.
      // Complete the private copy within that lifetime, off the UI thread.
      if Thread.isMainThread { Self.worker.sync { self.stage(state, url: url, displayName: displayName) } }
      else { self.stage(state, url: url, displayName: displayName) }
    }
    state.lock.lock(); state.providerProgress = progress; let canceled = state.canceled; state.lock.unlock()
    if canceled { DispatchQueue.global(qos: .userInitiated).async { progress.cancel() } }
  }
  private func releaseBatchPicker(_ batch: BatchState) {
    batch.picking = false
    if let state = local, state.batchID == batch.id {
      state.lock.lock(); state.finished = true; state.lock.unlock()
      Self.owner.lock(); if Self.active === state { Self.active = nil }; Self.owner.unlock()
      local = nil
    }
  }
  private func finishBatch(_ batch: BatchState, canceled: Bool = false, error: String? = nil) {
    guard !batch.finished else { return }; batch.finished = true
    Self.owner.lock(); if Self.batchState === batch { Self.batchState = nil }; Self.owner.unlock()
    for source in batch.sources { if source.scoped { source.url?.stopAccessingSecurityScopedResource() } }
    if let error { batch.callback(FlutterError(code: error, message: nil, details: nil)) }
    else { batch.callback(["entries": batch.entries, "canceled": canceled || batch.canceled]) }
    drainInbound()
  }
  private func nextBatchItem(_ batch: BatchState) {
    guard !batch.finished else { return }
    if batch.canceled {
      for index in batch.entries.count..<batch.sources.count {
        batch.entries.append(["index": index, "status": "canceled", "error": "canceled"])
      }
      finishBatch(batch, canceled: true); return
    }
    let index = batch.entries.count
    guard index < batch.sources.count else { finishBatch(batch); return }
    let source = batch.sources[index]
    let id = UUID().uuidString
    let state = Attempt(id, batch.kind) { value in
      if let error = value as? FlutterError { batch.entries.append(["index": index, "status": "failed", "error": error.code]) }
      else if value as? Bool == true { batch.entries.append(["index": index, "status": "staged", "attempt": id]) }
      else { batch.entries.append(["index": index, "status": "canceled", "error": "canceled"]) }
      self.nextBatchItem(batch)
    }
    state.batchID = batch.id
    Self.owner.lock(); Self.active = state; local = state; Self.owner.unlock()
    Self.worker.async {
      do {
        try self.store.prepare(id, kind: batch.kind); state.ownsPending = true; try state.check()
        if let url = source.url { self.stage(state, url: url, displayName: url.lastPathComponent) }
        else if let provider = source.provider, provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
          let displayName = provider.suggestedName.map { String(String.UnicodeScalarView($0.unicodeScalars.prefix(128))) }
          let progress = provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, error in
            guard let url, error == nil else { Self.worker.async { self.fail(state, error ?? Fault.category("unavailable")) }; return }
            // Borrowed representation must be copied before this callback returns.
            if Thread.isMainThread { Self.worker.sync { self.stage(state, url: url, displayName: displayName) } }
            else { self.stage(state, url: url, displayName: displayName) }
          }
          state.lock.lock(); state.providerProgress = progress; let canceled = state.canceled; state.lock.unlock()
          if canceled { DispatchQueue.global(qos: .userInitiated).async { progress.cancel() } }
        } else { self.fail(state, Fault.category("unavailable")) }
      } catch { self.fail(state, error) }
    }
  }
  private func stage(_ state: Attempt, url: URL, displayName: String?) {
    do {
      try state.check(); try store.phase(state.id, "copying"); event(state, "waiting")
      let coordinator = NSFileCoordinator()
      state.lock.lock(); state.coordinator = coordinator; state.lock.unlock()
      var coordinationError: NSError?
      var copyError: Error?
      coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
        do {
          try state.check()
          let input = try FileHandle(forReadingFrom: source)
          state.lock.lock(); state.io = input; state.lock.unlock()
          defer { try? input.close(); state.lock.lock(); state.io = nil; state.lock.unlock() }
          let reported = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value
          let total = reported.flatMap { $0 > 0 ? $0 : nil }
          guard InputByteLimit.acceptsReported(total) else { throw Fault.category("tooLarge") }
          try StorageCapacity.require(self.store.root(), bytes: total ?? 0)
          let target = try self.store.pending(state.id).appendingPathComponent("source.media")
          let fd = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
          guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
          let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
          defer { try? output.close() }
          var hash = SHA256(); var bytes: Int64 = 0; var last = Date.distantPast
          while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
            // Bound actual bytes even for unknown or understated lengths,
            // before writing a chunk that crosses the private-copy limit.
            guard InputByteLimit.acceptsChunk(copied: bytes, count: data.count) else { throw Fault.category("tooLarge") }
            try state.check(); try StorageCapacity.require(self.store.root(), bytes: Int64(data.count))
            #if DEBUG
            try StorageIoGate.beforeWrite("input", id: state.id, copied: bytes)
            #endif
            try output.write(contentsOf: data); hash.update(data: data); bytes += Int64(data.count)
            if bytes == Int64(data.count) { try output.synchronize(); try self.testGate("writing", id: state.id) }
            if Date().timeIntervalSince(last) > 0.05 { last = Date(); self.event(state, "copying", bytes, total) }
          }
          try output.synchronize()
          guard bytes > 0, total == nil || total == bytes else { throw Fault.category("changed") }
          try state.check(); self.event(state, "verifying", bytes, total)
          let sha = hash.finalize().map { String(format: "%02x", $0) }.joined()
          let actual = try self.store.digest(target, check: state.check)
          guard actual.0 == bytes, actual.1 == sha else { throw Fault.category("verificationFailed") }
          var receipt: [String: Any] = ["schemaVersion": 1, "attempt": state.id, "kind": state.kind,
            "file": "source.media", "bytes": bytes, "sha256": sha]
          // Private presentation metadata only; never an access reference.
          if let name = displayName { receipt["displayName"] = String(String.UnicodeScalarView(name.unicodeScalars.prefix(128))) }
          try self.store.write(try self.store.pending(state.id).appendingPathComponent("input.json"), receipt)
          try self.testGate("verified", id: state.id)
          state.lock.lock()
          do {
            if state.canceled { throw Fault.category("canceled") }
            let destination = try self.store.committed(state.id)
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw Fault.category("failed") }
            try FileManager.default.moveItem(at: self.store.pending(state.id), to: destination)
            state.committed = true; state.lock.unlock()
          } catch { state.lock.unlock(); throw error }
          try self.testGate("committed", id: state.id)
        } catch { copyError = error }
      }
      if let error = copyError { throw error }
      if let error = coordinationError { throw error }
      state.lock.lock(); let committed = state.committed; state.coordinator = nil; state.lock.unlock()
      guard committed else { throw Fault.category("failed") }
      try? store.phase(state.id, "staged")
      finish(state, staged: true)
    } catch { fail(state, error) }
  }
  private func fail(_ state: Attempt, _ error: Error) {
    #if DEBUG
    StorageIoGate.failed("input", id: state.id, error: error)
    #endif
    state.lock.lock(); let committed = state.committed, canceled = state.canceled; state.lock.unlock()
    if committed { finish(state, staged: true); return }
    let category = canceled ? "canceled" : code(error)
    if state.ownsPending {
      try? store.removePending(state.id)
      try? store.phase(state.id, category == "canceled" ? "canceled" : "failed", error: category)
    }
    finish(state, staged: false, error: category == "canceled" ? nil : category)
  }
  private func finish(_ state: Attempt, staged: Bool, error: String? = nil) {
    state.lock.lock()
    if state.finished { state.lock.unlock(); return }
    state.finished = true; state.lock.unlock()
    Self.owner.lock(); if Self.active === state { Self.active = nil }; Self.owner.unlock()
    DispatchQueue.main.async {
      if self.local === state { self.local = nil }
      if let error = error { state.callback(FlutterError(code: error, message: nil, details: nil)) }
      else { state.callback(staged) }
      self.drainInbound()
    }
  }
  private func code(_ error: Error) -> String {
    if case Fault.category(let code) = error { return code }
    if let fault = error as? StorageFault { return fault.category }
    if StorageCapacity.isFull(error) { return "insufficientStorage" }
    let error = error as NSError
    if error.domain == NSPOSIXErrorDomain {
      if error.code == Int(ENOSPC) { return "insufficientStorage" }
      if [Int(EACCES), Int(EPERM)].contains(error.code) { return "permissionDenied" }
      if error.code == Int(ENOENT) { return "unavailable" }
    }
    if error.domain == NSCocoaErrorDomain {
      if error.code == NSFileWriteOutOfSpaceError { return "insufficientStorage" }
      if [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code) { return "permissionDenied" }
      if error.code == NSFileReadNoSuchFileError { return "unavailable" }
    }
    return "failed"
  }
}

private final class InputStore {
  static func identifier(_ id: String) throws -> String {
    guard id.range(of: "^[A-Za-z0-9-]{8,120}$", options: .regularExpression) != nil else { throw CocoaError(.fileReadCorruptFile) }
    return id
  }
  func root() throws -> URL {
    try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
  }
  private func owned(_ url: URL, type: FileAttributeType? = nil) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType != .typeSymbolicLink,
      type == nil || attributes[.type] as? FileAttributeType == type else { throw CocoaError(.fileReadCorruptFile) }
  }
  private func directory(_ name: String) throws -> URL {
    let url = try root().appendingPathComponent(name, isDirectory: true)
    if !FileManager.default.fileExists(atPath: url.path) { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
    try owned(url, type: .typeDirectory); return url
  }
  func pending(_ id: String) throws -> URL {
    let url = try directory("inputs").appendingPathComponent("pending-import-" + Self.identifier(id), isDirectory: true)
    if FileManager.default.fileExists(atPath: url.path) { try owned(url, type: .typeDirectory) }
    return url
  }
  func committed(_ id: String) throws -> URL {
    let url = try directory("inputs").appendingPathComponent("import-" + Self.identifier(id), isDirectory: true)
    if FileManager.default.fileExists(atPath: url.path) { try owned(url, type: .typeDirectory) }
    return url
  }
  private func record(_ id: String) throws -> URL { try directory("input-attempts").appendingPathComponent(Self.identifier(id) + ".json") }
  func prepare(_ id: String, kind: String) throws {
    let record = try record(id), pending = try pending(id), committed = try committed(id)
    guard ![record, pending, committed].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw CocoaError(.fileWriteFileExists) }
    try write(record, ["schemaVersion": 1, "attempt": id, "kind": kind, "phase": "choosing"])
    try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: false)
  }
  private func read(_ url: URL) throws -> [String: Any] {
    try owned(url, type: .typeRegular)
    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 4096,
      let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
      value["schemaVersion"] as? Int == 1 else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }
  func write(_ url: URL, _ value: [String: Any]) throws {
    if FileManager.default.fileExists(atPath: url.path) { try owned(url, type: .typeRegular) }
    let temp = url.appendingPathExtension("tmp")
    let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var committed = false
    defer {
      try? handle.close()
      if !committed {
        do { try owned(temp, type: .typeRegular); try FileManager.default.removeItem(at: temp) }
        catch { /* Preserve the original write failure. */ }
      }
    }
    try handle.write(contentsOf: JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])); try handle.synchronize()
    guard Darwin.rename(temp.path, url.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    committed = true
  }
  func phase(_ id: String, _ phase: String, error: String? = nil) throws {
    let url = try record(id); var value = try read(url)
    value["phase"] = phase; value["error"] = error
    try write(url, value)
  }
  func digest(_ url: URL, check: () throws -> Void = {}) throws -> (Int64, String) {
    try owned(url, type: .typeRegular)
    let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }
    var hash = SHA256(); var bytes: Int64 = 0
    while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty { try check(); hash.update(data: data); bytes += Int64(data.count) }
    return (bytes, hash.finalize().map { String(format: "%02x", $0) }.joined())
  }
  func removePending(_ id: String) throws {
    let url = try pending(id)
    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
  }
  func recover() throws -> [String: Any] {
    var attempts: [String] = []; var interrupted = 0; var warnings = 0
    let metadata = try directory("input-attempts")
    for temp in try FileManager.default.contentsOfDirectory(at: metadata, includingPropertiesForKeys: nil) {
      guard temp.lastPathComponent.range(of: "^[A-Za-z0-9-]{8,120}\\.json\\.tmp$", options: .regularExpression) != nil else { continue }
      do { try owned(temp, type: .typeRegular); try FileManager.default.removeItem(at: temp) }
      catch { warnings += 1 }
    }
    for record in try FileManager.default.contentsOfDirectory(at: metadata, includingPropertiesForKeys: nil) where record.pathExtension == "json" {
      do {
        let id = try Self.identifier(record.deletingPathExtension().lastPathComponent), value = try read(record)
        guard value["attempt"] as? String == id, let kind = value["kind"] as? String, ["files", "photos"].contains(kind),
          let phase = value["phase"] as? String, ["choosing", "copying", "staged", "canceled", "failed", "interrupted"].contains(phase) else { throw CocoaError(.fileReadCorruptFile) }
        let candidate = try committed(id)
        if FileManager.default.fileExists(atPath: candidate.path) {
          let receipt = try read(candidate.appendingPathComponent("input.json")), actual = try digest(candidate.appendingPathComponent("source.media"))
          guard receipt["attempt"] as? String == id, receipt["kind"] as? String == kind, receipt["file"] as? String == "source.media",
            let bytes = receipt["bytes"] as? NSNumber, bytes.int64Value > 0, actual.0 == bytes.int64Value,
            actual.1 == receipt["sha256"] as? String else { throw CocoaError(.fileReadCorruptFile) }
          attempts.append(id)
          if phase != "staged" { try self.phase(id, "staged") }
        } else {
          // Reclaim only this unpublished private copy before allocating a
          // metadata revision, including when the volume is completely full.
          try removePending(id)
          if ["choosing", "copying", "staged"].contains(phase) { try self.phase(id, "interrupted"); interrupted += 1 }
        }
      } catch { warnings += 1 }
    }
    return ["attempts": attempts, "interrupted": interrupted, "retainedWarnings": warnings]
  }
}
