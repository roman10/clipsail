import BackgroundTasks
import Flutter
import UIKit
import ffmpegkit
#if PERFORMANCE_LAB
import Darwin
#endif

/// User-started processing only. Never queues/restarts a saved conversion.
final class ProcessingLifecycle: NSObject, FlutterPlugin {
  private static let shared = ProcessingLifecycle()
  private var channel: FlutterMethodChannel?
  private var token: String?
  private var identifier: String?
  private var task: BGTask?
  private var pending: FlutterResult?
  private var foregroundOnly = false
  private var stopping = false
  private var cleanup = UIBackgroundTaskIdentifier.invalid
  private var backgroundObserver: NSObjectProtocol?
  private var sceneObserver: NSObjectProtocol?
  private var lastStop: String?
  private var admission = "notRequested"
  private var submissionErrorCode: Int?
  private var reportedPercent = 0
  private var backgroundTransitions = 0
  private var expirationCallbacks = 0
  static func register(with registrar: FlutterPluginRegistrar) {
    let instance = shared
    let channel = FlutterMethodChannel(name: "video_converter/processing_lifecycle", binaryMessenger: registrar.messenger())
    instance.channel = channel
    registrar.addMethodCallDelegate(instance, channel: channel)
    if instance.backgroundObserver == nil {
      instance.backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak instance] _ in
        guard let instance = instance, instance.token != nil else { return }
        instance.backgroundTransitions += 1
        if instance.foregroundOnly || instance.pending != nil { instance.stop() }
      }
      instance.sceneObserver = NotificationCenter.default.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main) { [weak instance] _ in
        guard let instance = instance, instance.token != nil,
          !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }) else { return }
        instance.backgroundTransitions += 1
        if instance.foregroundOnly || instance.pending != nil { instance.stop() }
      }
    }
  }
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    #if PERFORMANCE_LAB
    if call.method == "performanceMetrics" {
      var vm = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
      let code = withUnsafeMutablePointer(to: &vm) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
      }
      var usage = rusage()
      let peakEnd = MemoryLayout<task_vm_info_data_t>.offset(of: \.ledger_purgeable_nonvolatile)!
      guard code == KERN_SUCCESS, Int(count) * MemoryLayout<integer_t>.size >= peakEnd,
        getrusage(RUSAGE_SELF, &usage) == 0 else {
        result(FlutterError(code: "metricsUnavailable", message: "Own-process metrics unavailable.", details: nil)); return
      }
      func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
      result(["uptimeSeconds": ProcessInfo.processInfo.systemUptime,
        "cpuSeconds": seconds(usage.ru_utime) + seconds(usage.ru_stime),
        "residentBytes": vm.resident_size, "processLifetimePeakResidentBytes": vm.resident_size_peak,
        "footprintBytes": vm.phys_footprint, "processLifetimePeakFootprintBytes": vm.ledger_phys_footprint_peak,
        "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
        "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled]); return
    }
    #endif
    if call.method == "policy" {
      if #available(iOS 26.0, *) { result("continuedProcessing") } else { result("foregroundOnly") }
      return
    }
    #if DEBUG || PROCESSING_LIFECYCLE_LAB
    if call.method == "snapshot" {
      result(["activeToken": token ?? "", "continuedTaskRunning": task != nil, "foregroundOnly": foregroundOnly, "lastStop":lastStop ?? "",
        "admission": admission, "submissionErrorCode": submissionErrorCode ?? 0,
        "reportedPercent": reportedPercent, "backgroundTransitions": backgroundTransitions, "expirationCallbacks": expirationCallbacks]); return
    }
    #endif
    guard let args = call.arguments as? [String:Any], let id = args["token"] as? String,
      id.range(of: "^[A-Za-z0-9-]{8,160}$", options: .regularExpression) != nil else {
      result(FlutterError(code: "lifecycleUnavailable", message: "Processing could not start.", details: nil)); return
    }
    switch call.method {
    case "begin":
      guard token == nil, UIApplication.shared.applicationState == .active else {
        result(FlutterError(code: "lifecycleUnavailable", message: "Open the app before starting processing.", details: nil)); return
      }
      token = id; stopping = false; lastStop = nil; pending = result
      admission = "foregroundOnlyUnsupportedOS"; submissionErrorCode = nil
      reportedPercent = 0; backgroundTransitions = 0; expirationCallbacks = 0
      if #available(iOS 26.0, *) { beginContinued(id) } else { useForeground(id) }
    case "progress":
      if token == id && !stopping, let percent = args["percent"] as? Int, (0...99).contains(percent), let stage = args["stage"] as? String {
        reportedPercent = max(reportedPercent, percent)
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
          task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(percent))
          task.updateTitle((Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "ClipSail"), subtitle: stage == "correction" ? "Adjusting size: final attempt" : stage == "validating" ? "Validating result" : "Converting media")
        }
      }
      result(nil)
    case "finish":
      finish(id, success: args["success"] as? Bool ?? false); result(nil)
    case "stopReason": result(token == id ? lastStop : nil)
    default: result(FlutterMethodNotImplemented)
    }
  }
  private func useForeground(_ id: String) {
    guard token == id else { return }
    foregroundOnly = true
    if UIApplication.shared.applicationState != .active { stop() }
    pending?("foregroundOnly"); pending = nil
  }
  @available(iOS 26.0, *) private func beginContinued(_ id: String) {
    let name = Bundle.main.bundleIdentifier! + ".processing." + UUID().uuidString
    identifier = name
    // Register the exact unique identifier, not a wildcard launch handler.
    let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { [weak self] value in
      guard let self = self, self.token == id, self.identifier == name, !self.stopping,
        let current = value as? BGContinuedProcessingTask else { value.setTaskCompleted(success: false); return }
      self.task = current; self.foregroundOnly = false
      self.admission = "continuedProcessing"
      current.progress.totalUnitCount = 100
      current.progress.completedUnitCount = 0
      current.expirationHandler = { [weak self] in DispatchQueue.main.async {
        guard let self = self, self.token == id, self.identifier == name else { return }
        self.expirationCallbacks += 1
        self.stop()
      } }
      self.pending?("continuedProcessing"); self.pending = nil
    }
    guard registered else { admission = "registrationDenied"; identifier = nil; useForeground(id); return }
    admission = "awaitingLaunch"
    let request = BGContinuedProcessingTaskRequest(identifier: name, title: (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "ClipSail"), subtitle: "Preparing conversion")
    request.strategy = .fail // No queued work after the user leaves the app.
    do { try BGTaskScheduler.shared.submit(request) }
    catch {
      admission = "submissionDenied"; submissionErrorCode = (error as NSError).code
      identifier = nil; useForeground(id); return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self = self, self.token == id, self.identifier == name, self.pending != nil else { return }
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: name)
      self.admission = "launchTimedOut"
      self.identifier = nil; self.useForeground(id)
    }
  }
  private func stop() {
    guard let id = token, !stopping else { return }
    stopping = true; lastStop = "interrupted"
    // Legacy allowance is used only to stop native work and persist recovery,
    // never as an alternate long-running encoder entitlement.
    if cleanup == .invalid {
      cleanup = UIApplication.shared.beginBackgroundTask(withName: "Stop media processing") { [weak self] in
        guard let self = self, self.token == id, self.stopping else { return }
        FFmpegKit.cancel()
        self.completeSystemTask(success: false)
      }
    }
    FFmpegKit.cancel()
    channel?.invokeMethod("stop", arguments: ["token":id, "reason":"interrupted"])
    if pending != nil { pending?("foregroundOnly"); pending = nil }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      guard let self = self, self.token == id, self.stopping else { return }
      self.completeSystemTask(success: false)
    }
  }
  private func completeSystemTask(success: Bool) {
    if success, #available(iOS 26.0, *), let current = task as? BGContinuedProcessingTask {
      current.progress.completedUnitCount = current.progress.totalUnitCount
    }
    task?.setTaskCompleted(success: success); task = nil
    if let name = identifier { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: name); identifier = nil }
    if cleanup != .invalid { UIApplication.shared.endBackgroundTask(cleanup); cleanup = .invalid }
  }
  private func finish(_ id: String, success: Bool) {
    guard token == id else { return }
    pending?(FlutterError(code: "lifecycleUnavailable", message: "Processing stopped before starting.", details: nil)); pending = nil
    completeSystemTask(success: success && !stopping)
    token = nil; foregroundOnly = false
  }
}
