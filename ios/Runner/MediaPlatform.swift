import CryptoKit
import Darwin
import Flutter
import AVKit
import UIKit
import Photos

/// Provider URLs/bookmarks remain native, private references. All media I/O runs
/// off the UI thread, and a save exclusively creates a new file.
final class MediaPlatform: NSObject, FlutterPlugin, FlutterStreamHandler,
  UIDocumentPickerDelegate {
  private final class MediaPlayerController: AVPlayerViewController {
    var onDismiss: (() -> Void)?
    var readiness: NSKeyValueObservation?
    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if isBeingDismissed || presentingViewController == nil {
        player?.pause(); onDismiss?(); onDismiss = nil
      }
    }
  }
  private final class Attempt {
    let id: String
    let name: String
    let lock = NSLock()
    var canceled = false
    var committed = false
    var directory: URL?
    var destination: String?
    var rememberFolder = false
    var folderBookmark: Data?
    var folderLabel: String?
    var coordinator: NSFileCoordinator?
    init(_ id: String, _ name: String) { self.id = id; self.name = name }
    func check() throws {
      lock.lock(); defer { lock.unlock() }
      if canceled { throw Failure.canceled }
    }
  }
  private enum Failure: Error { case canceled, verification, invalid }
  private let worker = DispatchQueue(label: "video-converter.file-actions", qos: .userInitiated)
  private let journal = ExportJournal()
  private var events: FlutterEventSink?
  private var attempts: [String: Attempt] = [:]
  private var choice: FlutterResult?
  private var choiceAttempt: Attempt?
  private weak var choicePicker: UIDocumentPickerViewController?
  private var shareResult: FlutterResult?
  private var shareAttempt: String?
  private weak var activitySheet: UIActivityViewController?
  #if DEBUG
  private let testLock = NSLock()
  private var testPhase: String?
  private var reachedTestPhase: String?
  #endif
  #if DEBUG
  // Unit-test fixture only: no method-channel exposure, journal or provider I/O.
  // Actual picker presentation remains covered by native UI qualification.
  func installPickerIdentityFixture(_ picker: UIDocumentPickerViewController,
    completion: @escaping FlutterResult) {
    precondition(choice == nil && choiceAttempt == nil)
    let state = Attempt("picker-" + UUID().uuidString, "identity-test.mp3")
    choicePicker = picker; choiceAttempt = state; choice = completion
  }
  #endif
  private func testGate(_ phase: String, id: String) throws {
    #if DEBUG
    testLock.lock()
    let hold = testPhase == phase
    if hold { reachedTestPhase = phase }
    testLock.unlock()
    if !hold { return }
    let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: true).appendingPathComponent("phase0-export-harness", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["phase": phase, "attempt": id])
      .write(to: root.appendingPathComponent("gate.json"), options: .atomic)
    _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 45)
    throw Failure.canceled
    #endif
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = MediaPlatform()
    let methods = FlutterMethodChannel(name: "video_converter/media_platform", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(instance, channel: methods)
    FlutterEventChannel(name: "video_converter/media_platform_events", binaryMessenger: registrar.messenger())
      .setStreamHandler(instance)
  }
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.events = events; return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? { events = nil; return nil }
  private func rootController() throws -> UIViewController {
    guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
      root.presentedViewController == nil else { throw Failure.invalid }
    return root
  }
  private func source(_ args: [String: Any]) throws -> URL {
    guard let path = args["path"] as? String else { throw Failure.invalid }
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
    let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: true).resolvingSymlinksInPath().path + "/"
    guard url.path.hasPrefix(root) else { throw Failure.invalid }
    let relative = String(url.path.dropFirst(root.count))
    let media = relative.hasPrefix("results/") && url.deletingLastPathComponent().lastPathComponent.hasPrefix("result-") &&
      ["result.mp4", "result.mp3", "result.m4a", "result.wav"].contains(url.lastPathComponent)
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    let report = relative.range(of: "^diagnostics/report-[a-z0-9-]{8,100}/diagnostics\\.json$", options: .regularExpression) != nil &&
      (1...65536).contains(values.fileSize ?? 0)
    guard values.isRegularFile == true, media || report else { throw Failure.invalid }
    return url
  }
  private func identifier(_ args: [String: Any]) throws -> String {
    guard let id = args["attempt"] as? String,
      id.range(of: "^[A-Za-z0-9-]{8,120}$", options: .regularExpression) != nil else { throw Failure.invalid }
    return id
  }
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "storageCapacity":
        worker.async {
          do {
            guard let path = args["path"] as? String else { throw StorageFault.unavailable }
            let directory = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let roots = [support, cache, URL(fileURLWithPath: NSTemporaryDirectory())].map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
            guard roots.contains(where: { directory.path == $0 || directory.path.hasPrefix($0 + "/") }),
              (try directory.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw StorageFault.unavailable }
            let capacity = try StorageCapacity.available(directory)
            DispatchQueue.main.async { result(capacity) }
          } catch { DispatchQueue.main.async { result(FlutterError(code: "storageUnavailable", message: nil, details: nil)) } }
        }
      case "openProjectLink":
        guard let address = args["url"] as? String,
          [
            "https://clipsail.app",
            "https://github.com/roman10/clipsail",
            "https://clipsail.app/privacy",
            "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/",
          ].contains(address),
          let url = URL(string: address) else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
      case "diagnosticEnvironment":
        result(["osVersion": UIDevice.current.systemVersion,
          "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
          "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""])
      #if DEBUG
      case "configureStorageIoTest":
        guard let operation = args["kind"] as? String, let id = args["attempt"] as? String else { throw Failure.invalid }
        try StorageIoGate.configure(operation, id: id, pause: args["pause"] as? Bool ?? true, boundedDestination: args["boundedDestination"] as? Bool ?? false); result(nil)
      case "configureExportTest":
        guard let phase = args["phase"] as? String, ["selected", "writing", "copied", "verified"].contains(phase) else { throw Failure.invalid }
        testLock.lock(); testPhase = phase; reachedTestPhase = nil; testLock.unlock()
        result(nil)
      case "exportTestStatus":
        testLock.lock(); let phase = reachedTestPhase; testLock.unlock()
        result(phase)
      #endif
      case "rememberedFolderLabel":
        // Private cached display text only, never resolves the bookmark or accesses a provider.
        result(rememberedFolderRecord()?.label)
      case "chooseSave":
        let file = try source(args)
        guard choice == nil, shareResult == nil else {
          result(FlutterError(code: "busy", message: nil, details: nil)); return
        }
        let id = try identifier(args)
        guard let name = args["name"] as? String, !name.hasPrefix("."),
          name.range(of: "^[A-Za-z0-9.-]{1,160}$", options: .regularExpression) != nil else { throw Failure.invalid }
        let target = args["target"] as? String ?? "files"
        guard target == "files" || target == "library" else { throw Failure.invalid }
        if target == "library" {
          guard file.pathExtension == "mp4", name.hasSuffix(".mp4"), args["mime"] as? String == "video/mp4" else { throw Failure.invalid }
          let state = Attempt(id, name)
          attempts[id] = state
          chooseLibrary(args, file: file, state: state, result: result)
          return
        }
        let root = try rootController()
        let state = Attempt(id, name)
        state.rememberFolder = args["rememberFolder"] as? Bool == true
        attempts[id] = state
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self; picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let exports = documents.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        picker.directoryURL = exports
        choice = result; choiceAttempt = state; choicePicker = picker
        worker.async {
          do {
            try self.journal.prepare(id, source: self.sourceKey(file), name: name, args: args)
            if state.rememberFolder, args["useRememberedFolder"] as? Bool == true,
              let token = self.validRememberedChoice(state) {
              // Validation above performs no creation. Selected is committed before Dart/copy.
              try state.check()
              state.destination = token
              try self.journal.update(id, phase: "selected", destination: token)
              try self.testGate("selected", id: id)
              DispatchQueue.main.async { if self.choiceAttempt === state { self.finishChoice(token) } }
              return
            }
            #if DEBUG
            let bounded = try StorageIoGate.controlledExportDirectory(id)
            #endif
            DispatchQueue.main.async {
              if self.choiceAttempt === state {
                #if DEBUG
                if let bounded = bounded { self.documentPicker(picker, didPickDocumentsAt: [bounded]); return }
                #endif
                root.present(picker, animated: true)
              }
            }
          } catch {
            DispatchQueue.main.async {
              if self.choiceAttempt === state {
                self.finishChoice(FlutterError(code: "outcomeUnknown", message: nil, details: nil))
              }
            }
          }
        }
      case "writeCopy":
        let id = try identifier(args)
        guard let state = attempts[id], let destination = args["destination"] as? String,
          state.destination == destination else { throw Failure.invalid }
        if destination == "photos:" + id {
          worker.async { self.writeLibrary(args, state: state, result: result) }
        } else { worker.async { self.write(args, state: state, result: result) } }
      case "checkSave":
        let id = try identifier(args)
        guard attempts[id] == nil else {
          result(FlutterError(code: "busy", message: nil, details: nil)); return
        }
        let state = Attempt(id, "")
        attempts[id] = state
        worker.async { self.checkSave(args, state: state, result: result) }
      case "cancelExport":
        let id = try identifier(args)
        if let state = attempts[id] {
          state.lock.lock()
          if !state.committed { state.canceled = true }
          let coordinator = state.coordinator
          state.lock.unlock()
          coordinator?.cancel()
        }
        if choiceAttempt?.id == id {
          let picker = choicePicker
          finishChoice(nil)
          picker?.dismiss(animated: true)
        }
        if shareAttempt == id {
          let sheet = activitySheet
          finishShare("canceled")
          sheet?.dismiss(animated: true)
        }
        result(nil)
      case "share":
        let file = try source(args)
        let root = try rootController()
        let id = try identifier(args)
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { [weak self] _, completed, _, error in
          if error != nil { self?.finishShare(FlutterError(code: "failed", message: nil, details: nil)) }
          else { self?.finishShare(completed ? "handedOff" : "canceled") }
        }
        if let popover = sheet.popoverPresentationController {
          popover.sourceView = root.view
          popover.sourceRect = CGRect(x: root.view.bounds.midX, y: root.view.bounds.midY, width: 1, height: 1)
        }
        shareResult = result; shareAttempt = id; activitySheet = sheet
        root.present(sheet, animated: true)
      case "open":
        let root = try rootController()
        let original = try source(args)
        guard original.pathExtension != "json" else { throw Failure.invalid }
        var scope: URL?
        var file = original
        if let token = args["destination"] as? String {
          let target = try resolve(token)
          if target.0.startAccessingSecurityScopedResource() { scope = target.0 }
          file = target.0.appendingPathComponent(target.1)
        }
        guard FileManager.default.fileExists(atPath: file.path) else {
          scope?.stopAccessingSecurityScopedResource()
          result(FlutterError(code: "destinationUnavailable", message: nil, details: nil)); return
        }
        let selectedScope = scope
        let asset = AVURLAsset(url: file)
        Task { @MainActor in
          do {
            guard try await asset.load(.isPlayable) else { throw Failure.invalid }
            let preview = MediaPlayerController()
            let item = AVPlayerItem(asset: asset)
            preview.player = AVPlayer(playerItem: item)
            var replied = false
            let finish: (Bool) -> Void = { [weak preview] ready in
              guard !replied else { return }
              replied = true; preview?.readiness = nil
              if ready { result(nil) }
              else {
                preview?.dismiss(animated: true)
                result(FlutterError(code: "unavailableViewer", message: nil, details: nil))
              }
            }
            preview.onDismiss = {
              selectedScope?.stopAccessingSecurityScopedResource()
              finish(false)
            }
            root.present(preview, animated: true)
            preview.readiness = item.observe(\.status, options: [.initial, .new]) { item, _ in
              DispatchQueue.main.async {
                if item.status == .readyToPlay { finish(true) }
                else if item.status == .failed { finish(false) }
              }
            }
            // Do not leave a permanently loading player or claim open success
            // when platform playback never becomes ready.
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { finish(false) }
          } catch {
            selectedScope?.stopAccessingSecurityScopedResource()
            result(FlutterError(code: "unavailableViewer", message: nil, details: nil))
          }
        }
      default: result(FlutterMethodNotImplemented)
      }
    } catch {
      result(FlutterError(code: code(error), message: nil, details: nil))
    }
  }
  private func finishChoice(_ value: Any?) {
    let result = choice
    if !(value is String), let state = choiceAttempt {
      attempts.removeValue(forKey: state.id)
      // Keep uncertain errors distinct from a real picker cancellation.
      if value == nil { worker.async { try? self.journal.update(state.id, phase: "canceled") } }
    }
    choice = nil; choiceAttempt = nil; choicePicker = nil
    result?(value)
  }
  private func finishShare(_ value: Any?) {
    let result = shareResult
    shareResult = nil; shareAttempt = nil; activitySheet = nil
    result?(value)
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard controller === choicePicker else { return }
    finishChoice(nil)
  }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard controller === choicePicker else { return }
    guard let folder = urls.first, let state = choiceAttempt else { finishChoice(nil); return }
    let scoped = folder.startAccessingSecurityScopedResource()
    worker.async {
      defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
      do {
        let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let token = try JSONSerialization.data(withJSONObject: ["bookmark": bookmark.base64EncodedString(), "name": state.name])
          .base64EncodedString()
        state.directory = folder; state.destination = token
        if state.rememberFolder {
          state.folderBookmark = bookmark
          state.folderLabel = self.safeFolderLabel(folder.lastPathComponent)
        }
        try self.journal.update(state.id, phase: "selected", destination: token)
        try self.testGate("selected", id: state.id)
        DispatchQueue.main.async { if self.choiceAttempt === state { self.finishChoice(token) } }
      } catch {
        DispatchQueue.main.async {
          if self.choiceAttempt === state { self.finishChoice(FlutterError(code: "outcomeUnknown", message: nil, details: nil)) }
        }
      }
    }
  }
  // Library transactions are not folder copies. Keep their OS confirmation
  // distinct from independently read-back file bytes, and never request reads.
  private func chooseLibrary(_ args: [String: Any], file: URL, state: Attempt, result: @escaping FlutterResult) {
    worker.async {
      do {
        try self.journal.prepare(state.id, source: self.sourceKey(file), name: state.name, args: args)
        try state.check()
        DispatchQueue.main.async {
          PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            self.worker.async {
              do {
                try state.check()
                guard status == .authorized else {
                  DispatchQueue.main.async {
                    self.attempts.removeValue(forKey: state.id)
                    result(FlutterError(code: "permissionDenied", message: nil, details: nil))
                  }
                  return
                }
                let token = "photos:" + state.id
                try self.journal.update(state.id, phase: "selected", destination: token)
                state.destination = token
                DispatchQueue.main.async { result(token) }
              } catch { self.finishLibraryFailure(error, state: state, result: result, choosing: true) }
            }
          }
        }
      } catch { self.finishLibraryFailure(error, state: state, result: result, choosing: true) }
    }
  }
  private func finishLibraryFailure(_ error: Error, state: Attempt, result: @escaping FlutterResult, choosing: Bool = false) {
    state.lock.lock(); let committed = state.committed; let canceled = state.canceled; state.lock.unlock()
    if !committed { try? journal.update(state.id, phase: canceled ? "canceled" : "interrupted") }
    DispatchQueue.main.async {
      self.attempts.removeValue(forKey: state.id)
      if canceled && !committed {
        if choosing { result(nil) } else { result(["outcome": "canceled"]) }
      } else { result(FlutterError(code: committed ? "outcomeUnknown" : self.code(error), message: nil, details: nil)) }
    }
  }
  private func writeLibrary(_ args: [String: Any], state: Attempt, result: @escaping FlutterResult) {
    do {
      let file = try source(args)
      guard file.pathExtension == "mp4",
        let entry = try journal.bound(state.id, source: sourceKey(file), args: args),
        entry["target"] as? String == "library", entry["phase"] as? String == "selected",
        entry["destination"] as? String == state.destination,
        let bytes = entry["bytes"] as? NSNumber, let hash = entry["sha256"] as? String else { throw Failure.invalid }
      let actual = try digest(file, state: state)
      guard actual.0 == bytes.int64Value, actual.1 == hash else { throw Failure.verification }
      try state.check()
      var preparationError: Error?
      PHPhotoLibrary.shared().performChanges({
        do {
          try state.check()
          let request = PHAssetCreationRequest.forAsset()
          guard let placeholder = request.placeholderForCreatedAsset else { throw Failure.invalid }
          // Record the placeholder before adding a resource. Even after a crash,
          // recovery never assumes this journal means Photos committed it.
          try self.journal.update(state.id, phase: "committing", assetIdentifier: placeholder.localIdentifier)
          let options = PHAssetResourceCreationOptions()
          options.shouldMoveFile = false
          options.originalFilename = state.name
          request.addResource(with: .video, fileURL: file, options: options)
        } catch { preparationError = error }
      }, completionHandler: { success, error in
        self.worker.async {
          if let preparationError = preparationError {
            self.finishLibraryFailure(preparationError, state: state, result: result); return
          }
          guard success else {
            self.finishLibraryFailure(error ?? Failure.invalid, state: state, result: result); return
          }
          // PhotoKit cannot cancel an in-flight transaction. Its successful
          // commit wins over a late cancellation; never delete a Photos asset.
          state.lock.lock(); state.committed = true; state.lock.unlock()
          do {
            try self.journal.update(state.id, phase: "confirmed")
            DispatchQueue.main.async {
              self.attempts.removeValue(forKey: state.id)
              result(["outcome": "saved", "confirmation": "systemConfirmed"])
            }
          } catch { self.finishLibraryFailure(error, state: state, result: result) }
        }
      })
    } catch { finishLibraryFailure(error, state: state, result: result) }
  }
  private func sourceKey(_ file: URL) throws -> String {
    let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: true).resolvingSymlinksInPath().path + "/"
    guard file.path.hasPrefix(root) else { throw Failure.invalid }
    return String(file.path.dropFirst(root.count))
  }
  private func safeFolderLabel(_ raw: String) -> String {
    let text = String(raw.components(separatedBy: CharacterSet.controlCharacters).joined().prefix(128))
    return text.isEmpty ? "Saved folder" : text
  }
  private func rememberedFolderRecord() -> (bookmark: Data, label: String)? {
    guard let record = UserDefaults.standard.dictionary(forKey: "verified-export-folder-v1"),
      Set(record.keys) == Set(["version", "bookmark", "label"]),
      record["version"] as? Int == 1, let bookmark = record["bookmark"] as? Data,
      !bookmark.isEmpty, bookmark.count <= 65536, let label = record["label"] as? String,
      safeFolderLabel(label) == label else { return nil }
    return (bookmark, label)
  }
  /** Only called after an explicit Save and its Prepared journal, on the worker. */
  private func validRememberedChoice(_ state: Attempt) -> String? {
    do {
      guard let record = rememberedFolderRecord() else { return nil }
      let token = try JSONSerialization.data(withJSONObject: ["bookmark": record.bookmark.base64EncodedString(), "name": state.name]).base64EncodedString()
      let (folder, _) = try resolve(token)
      let scoped = folder.startAccessingSecurityScopedResource()
      defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
      let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard values.isDirectory == true, values.isSymbolicLink != true,
        FileManager.default.isWritableFile(atPath: folder.path) else { return nil }
      state.directory = folder; state.folderBookmark = record.bookmark; state.folderLabel = record.label
      return token
    } catch { return nil } // No creation attempted: select a folder again instead.
  }
  private func resolve(_ token: String) throws -> (URL, String) {
    guard token.count < 131072, let bytes = Data(base64Encoded: token),
      let values = try JSONSerialization.jsonObject(with: bytes) as? [String: String],
      let raw = values["bookmark"], let bookmark = Data(base64Encoded: raw), let name = values["name"],
      !name.hasPrefix("."), name.range(of: "^[A-Za-z0-9.-]{1,160}$", options: .regularExpression) != nil else { throw Failure.invalid }
    var stale = false
    let folder = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
    guard !stale, folder.isFileURL else { throw Failure.invalid }
    return (folder, name)
  }
  private func digest(_ file: URL, state: Attempt) throws -> (Int64, String) {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hash = SHA256(); var bytes: Int64 = 0
    while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
      try state.check(); hash.update(data: data); bytes += Int64(data.count)
    }
    return (bytes, hash.finalize().map { String(format: "%02x", $0) }.joined())
  }
  private func removeCreated(_ target: URL) -> Bool {
    var coordinationError: NSError?
    var removed = false
    NSFileCoordinator().coordinate(writingItemAt: target, options: .forDeleting, error: &coordinationError) { url in
      do { try FileManager.default.removeItem(at: url); removed = true } catch { removed = false }
    }
    return removed && coordinationError == nil
  }
  private func write(_ args: [String: Any], state: Attempt, result: @escaping FlutterResult) {
    var created: URL?
    var scope: URL?
    do {
      let file = try source(args)
      guard let token = state.destination, let expected = args["bytes"] as? NSNumber,
        let expectedHash = args["sha256"] as? String else { throw Failure.invalid }
      guard let entry = try journal.bound(state.id, source: sourceKey(file), args: args),
        entry["destination"] as? String == token, entry["phase"] as? String == "selected" else { throw Failure.invalid }
      let destination = try resolve(token)
      if destination.0.startAccessingSecurityScopedResource() { scope = destination.0 }
      let target = destination.0.appendingPathComponent(destination.1)
      try state.check()
      let coordinator = NSFileCoordinator()
      state.lock.lock(); state.coordinator = coordinator; state.lock.unlock()
      var coordinationError: NSError?
      var writeError: Error?
      coordinator.coordinate(writingItemAt: target, options: [], error: &coordinationError) { url in
        do {
          try state.check()
          try self.journal.update(state.id, phase: "creating")
          let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
          guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
          created = url
          let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
          defer { try? output.close() }
          try self.journal.update(state.id, phase: "writing")
          let input = try FileHandle(forReadingFrom: file)
          defer { try? input.close() }
          var hash = SHA256(); var bytes: Int64 = 0; var lastEvent = Date.distantPast
          while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
            try state.check()
            #if DEBUG
            try StorageIoGate.beforeWrite("export", id: state.id, copied: bytes, flush: { try output.synchronize() })
            #endif
            try output.write(contentsOf: data); hash.update(data: data); bytes += Int64(data.count)
            if bytes == Int64(data.count) { try self.testGate("writing", id: state.id) }
            if Date().timeIntervalSince(lastEvent) > 0.05 || bytes == expected.int64Value {
              lastEvent = Date()
              let copied = bytes
              DispatchQueue.main.async { self.events?(["type": "exportProgress", "attempt": state.id,
                "bytes": copied, "total": expected.int64Value]) }
            }
          }
          try output.synchronize()
          let copiedHash = hash.finalize().map { String(format: "%02x", $0) }.joined()
          guard bytes == expected.int64Value, copiedHash == expectedHash else { throw Failure.verification }
          let actual = try self.digest(url, state: state)
          guard actual.0 == bytes, actual.1 == expectedHash else { throw Failure.verification }
          try self.testGate("copied", id: state.id)
        } catch { writeError = error }
      }
      if let error = writeError { throw error }
      if let error = coordinationError { throw error }
      state.lock.lock()
      if state.canceled { state.lock.unlock(); throw Failure.canceled }
      state.committed = true; state.coordinator = nil
      state.lock.unlock()
      try journal.update(state.id, phase: "verified")
      if state.rememberFolder, let bookmark = state.folderBookmark, bookmark.count <= 65536 {
        UserDefaults.standard.set(["version": 1, "bookmark": bookmark,
          "label": state.folderLabel ?? "Saved folder"], forKey: "verified-export-folder-v1")
      }
      try testGate("verified", id: state.id)
      DispatchQueue.main.async {
        self.attempts.removeValue(forKey: state.id)
        result(["outcome": "saved", "bytes": expected.int64Value, "sha256": expectedHash])
      }
    } catch {
      #if DEBUG
      StorageIoGate.failed("export", id: state.id, error: error)
      #endif
      state.lock.lock(); let wasCanceled = state.canceled; let committed = state.committed; state.lock.unlock()
      let cleanupPending = committed ? false : created.map { !removeCreated($0) } ?? false
      if !committed { try? journal.update(state.id, phase: "interrupted", cleanupPending: cleanupPending) }
      let canceled = wasCanceled || (error as? Failure) == .canceled
      DispatchQueue.main.async {
        self.attempts.removeValue(forKey: state.id)
        if canceled { result(["outcome": "canceled", "cleanupPending": cleanupPending]) }
        else { result(FlutterError(code: committed ? "outcomeUnknown" : self.code(error), message: nil, details: ["cleanupPending": cleanupPending])) }
      }
    }
    scope?.stopAccessingSecurityScopedResource()
  }
  private func checkSave(_ args: [String: Any], state: Attempt, result: @escaping FlutterResult) {
    var scope: URL?
    defer {
      scope?.stopAccessingSecurityScopedResource()
      DispatchQueue.main.async { self.attempts.removeValue(forKey: state.id) }
    }
    do {
      let file = try source(args)
      guard let entry = try journal.bound(state.id, source: sourceKey(file), args: args),
        let token = entry["destination"] as? String else {
        DispatchQueue.main.async { result(["status": "unknown"]) }; return
      }
      if entry["target"] as? String == "library" {
        try state.check()
        // Add-only access deliberately cannot re-read the library. A prior
        // durable OS confirmation proves that transaction, not current presence.
        let confirmed = entry["phase"] as? String == "confirmed"
        DispatchQueue.main.async { result(["status": confirmed ? "systemConfirmed" : "unknown"]) }
        return
      }
      let destination = try resolve(token)
      if destination.0.startAccessingSecurityScopedResource() { scope = destination.0 }
      let target = destination.0.appendingPathComponent(destination.1)
      let coordinator = NSFileCoordinator()
      state.lock.lock(); state.coordinator = coordinator; state.lock.unlock()
      var coordinationError: NSError?
      var readError: Error?
      var actual: (Int64, String)?
      coordinator.coordinate(readingItemAt: target, options: [], error: &coordinationError) { url in
        do { actual = try self.digest(url, state: state) } catch { readError = error }
      }
      if let error = readError { throw error }
      if let error = coordinationError { throw error }
      try state.check()
      guard let actual = actual, let expected = entry["bytes"] as? NSNumber else { throw Failure.invalid }
      let verified = actual.0 == expected.int64Value && actual.1 == entry["sha256"] as? String
      DispatchQueue.main.async {
        result(["status": verified ? "verified" : "incomplete", "destination": token,
          "bytes": actual.0, "sha256": actual.1])
      }
    } catch {
      state.lock.lock(); let canceled = state.canceled; state.lock.unlock()
      DispatchQueue.main.async {
        if canceled { result(["status": "canceled"]) }
        else { result(FlutterError(code: self.code(error) == "permissionDenied" ? "permissionDenied" : "destinationUnavailable", message: nil, details: nil)) }
      }
    }
  }
  private func code(_ error: Error) -> String {
    if let failure = error as? Failure {
      return failure == .verification ? "verificationFailed" : "invalidResult"
    }
    if StorageCapacity.isFull(error) { return "insufficientStorage" }
    let e = error as NSError
    if e.domain == PHPhotosErrorDomain {
      if e.code == PHPhotosError.notEnoughSpace.rawValue { return "insufficientStorage" }
      if [PHPhotosError.accessRestricted.rawValue, PHPhotosError.accessUserDenied.rawValue].contains(e.code) { return "permissionDenied" }
    }
    if e.domain == NSPOSIXErrorDomain {
      if e.code == Int(EEXIST) { return "alreadyExists" }
      if e.code == Int(ENOSPC) { return "insufficientStorage" }
      if e.code == Int(EACCES) || e.code == Int(EPERM) { return "permissionDenied" }
    }
    if e.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(e.code) {
      return "permissionDenied"
    }
    return "failed"
  }
}

/// Application Support metadata. Never contains a command or grants permission
/// to replay an export. Atomic rename leaves the previous or next complete JSON.
private final class ExportJournal {
  private let lock = NSRecursiveLock()
  private func file(_ id: String) throws -> URL {
    guard id.range(of: "^[A-Za-z0-9-]{8,120}$", options: .regularExpression) != nil else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: true).appendingPathComponent("export-journal", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root.appendingPathComponent(id + ".json")
  }
  func read(_ id: String) throws -> [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    let url = try file(id)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= 200_000, let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
      value["schemaVersion"] as? Int == 1, value["attempt"] as? String == id else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }
  func prepare(_ id: String, source: String, name: String, args: [String: Any]) throws {
    lock.lock(); defer { lock.unlock() }
    guard try read(id) == nil, let bytes = args["bytes"] as? NSNumber, bytes.int64Value > 0,
      let hash = args["sha256"] as? String,
      hash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw CocoaError(.fileReadCorruptFile) }
    try write(id, ["schemaVersion": 1, "attempt": id, "source": source, "name": name,
      "bytes": bytes, "sha256": hash, "phase": "prepared", "target": args["target"] as? String ?? "files"])
  }
  func update(_ id: String, phase: String, destination: String? = nil, cleanupPending: Bool = false, assetIdentifier: String? = nil) throws {
    lock.lock(); defer { lock.unlock() }
    guard var value = try read(id) else { throw CocoaError(.fileReadCorruptFile) }
    value["phase"] = phase; value["cleanupPending"] = cleanupPending
    if let destination = destination { value["destination"] = destination }
    if let assetIdentifier = assetIdentifier { value["assetIdentifier"] = assetIdentifier }
    try write(id, value)
  }
  func bound(_ id: String, source: String, args: [String: Any]) throws -> [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    guard let value = try read(id) else { return nil }
    guard value["source"] as? String == source, let bytes = value["bytes"] as? NSNumber,
      bytes == args["bytes"] as? NSNumber, value["sha256"] as? String == args["sha256"] as? String else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }
  private func write(_ id: String, _ value: [String: Any]) throws {
    let destination = try file(id)
    let temporary = destination.appendingPathExtension("tmp")
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    try handle.write(contentsOf: data)
    try handle.synchronize()
    guard Darwin.rename(temporary.path, destination.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
  }
}
