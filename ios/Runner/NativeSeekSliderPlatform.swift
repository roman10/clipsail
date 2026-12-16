import Flutter
import UIKit
import CoreFoundation

/// A real adjustable UIKit leaf. The Dart owner retains all playback/seek policy.
final class NativeSeekSliderPlatform: NSObject {
  static let viewType = "app.clipsail/native_seek_slider"

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.register(NativeSeekSliderFactory(messenger: registrar.messenger()), withId: viewType)
  }
}

private struct NativeSeekSliderState: Equatable {
  let semanticId: String
  let positionUs: Int64
  let durationUs: Int64
  let enabled: Bool
  let revision: Int64

  init?(_ arguments: Any?) {
    guard let value = arguments as? [String: Any],
      Set(value.keys) == Set(["semanticId", "positionUs", "durationUs", "enabled", "revision"]),
      let identifier = value["semanticId"] as? String,
      !identifier.isEmpty, identifier.utf8.count <= 512,
      !identifier.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      let position = Self.integer(value["positionUs"]),
      let duration = Self.integer(value["durationUs"]), duration > 0,
      position >= 0, position <= duration,
      let revision = Self.integer(value["revision"]), revision >= 0,
      let enabled = value["enabled"] as? NSNumber,
      CFGetTypeID(enabled) == CFBooleanGetTypeID()
    else { return nil }
    self.semanticId = identifier
    positionUs = position
    durationUs = duration
    self.enabled = enabled.boolValue
    self.revision = revision
  }

  private static func integer(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      !["f", "d"].contains(String(cString: number.objCType))
    else { return nil }
    let result = number.int64Value
    // Exact integer transport and Double normalization, including unsigned input.
    guard result >= 0, result <= 9_007_199_254_740_991,
      number.stringValue == String(result) else { return nil }
    return result
  }
}

private final class NativeSeekSliderFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) { self.messenger = messenger; super.init() }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    NativeSeekSliderView(frame: frame, viewId: viewId, arguments: args, messenger: messenger)
  }
}

/// Derive spoken time from the actual UIKit thumb, including public native
/// adjustments. Setting an AX value alone never changes playback position.
private final class NativeSeekSlider: UISlider {
  var durationUs: Int64 = 0
  var onRelease: (() -> Void)?

  override var accessibilityValue: String? {
    get {
      String(format: "%.1f seconds in range", locale: Locale(identifier: "en_US_POSIX"),
             Double(value) * Double(durationUs) / 1_000_000)
    }
    set { super.accessibilityValue = newValue }
  }

  /// Distance from the thumb's center to the finger when the drag began.
  private var grab: CGFloat = 0

  private func thumbCenter(_ value: Float) -> CGFloat {
    thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: value).midX
  }

  override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    grab = touch.location(in: self).x - thumbCenter(value)
    return super.beginTracking(touch, with: event)
  }

  // Recent iOS versions add an elastic pan to the slider. It moves the thumb less
  // than the finger, so a long drag stopped short. A seek control needs the thumb
  // under the finger: leave that pan out and place the thumb from the touch itself.
  override func addGestureRecognizer(_ recognizer: UIGestureRecognizer) {
    if recognizer is UIPanGestureRecognizer { return }
    super.addGestureRecognizer(recognizer)
  }

  override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    let start = thumbCenter(minimumValue), end = thumbCenter(maximumValue)
    guard start != end else { return true }
    let fraction = Float((touch.location(in: self).x - grab - start) / (end - start))
    let next = min(maximumValue, max(minimumValue, fraction))
    if next != value {
      setValue(next, animated: false)
      sendActions(for: .valueChanged)
    }
    return true
  }

  override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
    let last = value
    super.endTracking(touch, with: event)
    if value != last { setValue(last, animated: false) }
    onRelease?()
  }

  override func cancelTracking(with event: UIEvent?) {
    super.cancelTracking(with: event)
    onRelease?()
  }
}

private final class NativeSeekSliderView: NSObject, FlutterPlatformView {
  private let slider: NativeSeekSlider
  private let channel: FlutterMethodChannel
  private var state: NativeSeekSliderState?
  private var armed = false
  private var disposed = false
  private var releasedUs: Int64?
  private var release = 0

  init(frame: CGRect, viewId: Int64, arguments: Any?, messenger: FlutterBinaryMessenger) {
    slider = NativeSeekSlider(frame: frame)
    channel = FlutterMethodChannel(name: "app.clipsail/native_seek_slider/\(viewId)", binaryMessenger: messenger)
    super.init()
    slider.minimumValue = 0
    slider.maximumValue = 1
    slider.isEnabled = false
    slider.accessibilityLabel = "Preview position"
    slider.addTarget(self, action: #selector(changed), for: .valueChanged)
    // After UIKit has finished this touch, so the control no longer tracks.
    slider.onRelease = { [weak self] in DispatchQueue.main.async { self?.released() } }
    if let initial = NativeSeekSliderState(arguments) { apply(initial) }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self, !self.disposed else {
        result(FlutterError(code: "disposed", message: "Seek control unavailable", details: nil)); return
      }
      guard Thread.isMainThread else {
        result(FlutterError(code: "thread", message: "Seek control unavailable", details: nil)); return
      }
      guard call.method == "update" else { result(FlutterMethodNotImplemented); return }
      guard let next = NativeSeekSliderState(call.arguments), let current = self.state,
        next.semanticId == current.semanticId,
        next.revision > current.revision || next == current
      else {
        result(FlutterError(code: "invalid_state", message: "Seek state rejected", details: nil)); return
      }
      self.apply(next)
      // Dart installs its handler before this explicit handshake. Creation alone
      // cannot emit a user event into an unowned channel.
      self.armed = true
      result(nil)
    }
  }

  func view() -> UIView { slider }

  private func apply(_ next: NativeSeekSliderState) {
    state = next
    slider.isEnabled = next.enabled
    slider.accessibilityIdentifier = next.semanticId
    slider.durationUs = next.durationUs
    // The finger owns the thumb during a drag, and the release owns it until the
    // Dart side has taken that position. Playback progress must not move it.
    guard !slider.isTracking, releasedUs == nil else { return }
    slider.setValue(Float(Double(next.positionUs) / Double(next.durationUs)), animated: false)
  }

  private var usable: Bool {
    Thread.isMainThread && !disposed && armed && state?.enabled == true && slider.isEnabled
      && UIApplication.shared.applicationState == .active
      && slider.window?.windowScene?.activationState == .foregroundActive
      && slider.value.isFinite
  }

  private func position(_ current: NativeSeekSliderState) -> Int64 {
    let normalized = min(1.0, max(0.0, Double(slider.value)))
    return min(current.durationUs, max(0, Int64((normalized * Double(current.durationUs)).rounded())))
  }

  @objc private func changed() {
    guard usable, let current = state else { return }
    releasedUs = nil
    channel.invokeMethod("onChanged", arguments: [
      "semanticId": current.semanticId, "positionUs": position(current), "revision": current.revision,
    ])
  }

  /// Dart ignores an event whose revision it has already replaced. During a drag
  /// the next event covers that; the last one has no successor, so it is offered
  /// again with the newer revision until taken, within a small bound.
  private func released() {
    guard usable, let current = state else { restore(); return }
    let target = position(current)
    releasedUs = target
    release += 1
    offer(target, release: release, range: current.durationUs, attempts: 8)
  }

  private func offer(_ target: Int64, release id: Int, range: Int64, attempts: Int) {
    guard id == release, releasedUs == target, !slider.isTracking else { return }
    guard attempts > 0, usable, let current = state, current.durationUs == range else { restore(); return }
    channel.invokeMethod("onChanged", arguments: [
      "semanticId": current.semanticId, "positionUs": target, "revision": current.revision,
    ]) { [weak self] reply in
      guard let self = self, id == self.release, self.releasedUs == target else { return }
      if (reply as? NSNumber)?.boolValue == true {
        // The next update carries the position Dart now owns.
        self.releasedUs = nil
      } else {
        self.offer(target, release: id, range: range, attempts: attempts - 1)
      }
    }
  }

  /// Nothing took the release: show the last position Dart reported.
  private func restore() {
    releasedUs = nil
    if let current = state { apply(current) }
  }

  deinit {
    disposed = true
    channel.setMethodCallHandler(nil)
    slider.removeTarget(self, action: nil, for: .allEvents)
  }
}
