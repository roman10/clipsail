import UIKit
import Darwin
import UniformTypeIdentifiers
import CryptoKit

/// One explicit item is acquired from NSItemProvider, inside its borrowed-file
/// callback lifetime. The main app later verifies this private handoff again.
final class ShareViewController: UIViewController {
  private let stack = UIStackView()
  private var importing = false
  private let maximum: Int64 = 500_000_000
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    stack.axis = .vertical; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
    ])
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
    let title = UILabel(); title.numberOfLines = 0
    title.accessibilityIdentifier = "inbound-share-status"
    title.font = .preferredFont(forTextStyle: .body); title.adjustsFontForContentSizeCategory = true
    title.text = providers.count > 1 ? "Choose one media file to send to ClipSail." : "Send this media file to ClipSail."
    stack.addArrangedSubview(title)
    if providers.isEmpty || providers.count > 32 {
      title.text = "Choose between 1 and 32 media files, then share again."
    } else {
      // Preserve every attachment in the choice UI; unsupported items are
      // visible and disabled rather than silently skipped.
      for (index, provider) in providers.enumerated() {
        let type = MediaInputTypes.representationType(
          identifiers: provider.registeredTypeIdentifiers, suggestedName: provider.suggestedName)
        let button = UIButton(type: .system)
        button.accessibilityIdentifier = "inbound-share-send-\(index)"
        let name = Self.sharedDisplayName(provider.suggestedName)
        let label = name?.isEmpty == false ? name! : "Media \(index + 1)"
        button.setTitle(type == nil ? "\(label) — unsupported" : "Send \(label)", for: .normal)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.isEnabled = type != nil
        button.addAction(UIAction { [weak self] _ in
          guard let self, let type, !self.importing else { return }
          self.importing = true
          for case let button as UIButton in self.stack.arrangedSubviews { button.isEnabled = false }
          title.text = "Copying media… Keep this window open."
          self.acquire(provider, type: type, title: title)
        }, for: .touchUpInside)
        stack.addArrangedSubview(button)
      }
    }
    let cancel = UIButton(type: .system); cancel.accessibilityIdentifier = "inbound-share-cancel"; cancel.setTitle("Cancel", for: .normal)
    cancel.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
    cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    stack.addArrangedSubview(cancel)
  }
  private func acquire(_ provider: NSItemProvider, type: String, title: UILabel) {
    provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, error in
      guard let self else { return }
      do {
        guard let url, error == nil else { throw CocoaError(.fileReadUnknown) }
        try self.copy(url, displayName: Self.sharedDisplayName(provider.suggestedName) ?? url.lastPathComponent)
        DispatchQueue.main.async {
          title.text = "Media saved for ClipSail. Open ClipSail to review it; conversion starts only when you choose Convert."
          let done = UIButton(type: .system); done.accessibilityIdentifier = "inbound-share-done"; done.setTitle("Done", for: .normal)
          done.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
          done.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
          self.stack.addArrangedSubview(done)
        }
      } catch {
        let message: String
        if let cocoa = error as? CocoaError, cocoa.code == .fileReadTooLarge {
          message = "This media file is larger than 500 MB. Choose a smaller file and share again. The original is unchanged."
        } else {
          message = "Media could not be copied. Choose a readable media file no larger than 500 MB, check available storage, and share again. The original is unchanged."
        }
        DispatchQueue.main.async {
          title.text = message
          let done = UIButton(type: .system); done.accessibilityIdentifier = "inbound-share-done"; done.setTitle("Close", for: .normal)
          done.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
          done.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
          self.stack.addArrangedSubview(done)
        }
      }
    }
  }
  static func sharedDisplayName(_ value: Any?) -> String? {
    guard let value = value as? String else { return nil }
    let scalars = value.unicodeScalars.prefix(128).filter {
      !CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != "\\"
    }
    let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }
  private func copy(_ url: URL, displayName: String?) throws {
    let sourceValues = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true,
      let reported = sourceValues.fileSize, reported > 0 else { throw CocoaError(.fileReadCorruptFile) }
    guard Int64(reported) <= maximum else { throw CocoaError(.fileReadTooLarge) }
    guard let group = Bundle.main.object(forInfoDictionaryKey: "ClipSailAppGroup") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { throw CocoaError(.fileWriteNoPermission) }
    let root = container.appendingPathComponent("inbound", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
    let lockFD = Darwin.open(root.appendingPathComponent(".inbound.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, mode_t(0o600))
    guard lockFD >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    defer { flock(lockFD, LOCK_UN); Darwin.close(lockFD) }
    guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileWriteUnknown) }
    let existing = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    guard existing.filter({ $0.lastPathComponent.hasPrefix("ready-") || $0.lastPathComponent.hasPrefix("claimed-") || $0.lastPathComponent.hasPrefix("pending-") }).count < 4 else { throw CocoaError(.fileWriteOutOfSpace) }
    let id = UUID().uuidString
    let pending = root.appendingPathComponent("pending-" + id, isDirectory: true)
    try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: false)
    var committed = false
    defer { if !committed { try? FileManager.default.removeItem(at: pending) } }
    let target = pending.appendingPathComponent("source.media")
    FileManager.default.createFile(atPath: target.path, contents: nil)
    let input = try FileHandle(forReadingFrom: url), output = try FileHandle(forWritingTo: target)
    defer { try? input.close(); try? output.close() }
    var bytes: Int64 = 0, hash = SHA256()
    while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
      guard Int64(data.count) <= maximum - bytes else { throw CocoaError(.fileReadTooLarge) }
      var capacityURL = pending; capacityURL.removeAllCachedResourceValues()
      let values = try capacityURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
      let capacity = [values.volumeAvailableCapacityForImportantUsage, values.volumeAvailableCapacity.map { Int64($0) }].compactMap { $0 }.filter { $0 >= 0 }.min()
      guard let capacity, capacity >= Int64(data.count) + 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
      try output.write(contentsOf: data); bytes += Int64(data.count); hash.update(data: data)
    }
    guard bytes > 0, bytes == Int64(reported) else { throw CocoaError(.fileReadCorruptFile) }
    try output.synchronize()
    let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
    var receipt: [String: Any] = ["schemaVersion": 1, "id": id, "file": "source.media", "bytes": bytes, "sha256": digest]
    if let name = Self.sharedDisplayName(displayName) { receipt["displayName"] = name }
    let receiptURL = pending.appendingPathComponent("delivery.json")
    try JSONSerialization.data(withJSONObject: receipt).write(to: receiptURL, options: .atomic)
    let receiptHandle = try FileHandle(forWritingTo: receiptURL); try receiptHandle.synchronize(); try receiptHandle.close()
    try FileManager.default.moveItem(at: pending, to: root.appendingPathComponent("ready-" + id))
    committed = true
  }
}
