import Flutter
import UIKit
import StoreKit
#if !DEBUG
import ffmpeg_kit_next_flutter
import video_player_avfoundation
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    #if DEBUG
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    #else
    // Podfile verifies this exact runtime-plugin set. Dev-only registration
    // stays in Debug; no generated registrant or test framework ships.
    guard let ffmpegRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "FFmpegKitFlutterPlugin") else {
      preconditionFailure("FFmpeg runtime registrar unavailable")
    }
    FFmpegKitFlutterPlugin.register(with: ffmpegRegistrar)
    guard let previewRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "VideoPlayerPlugin") else {
      preconditionFailure("Private preview registrar unavailable")
    }
    VideoPlayerPlugin.register(with: previewRegistrar)
    #endif
    let communityBuild = Bundle.main.object(forInfoDictionaryKey: "ClipSailCommunityBuild") as? String == "YES"
    if !communityBuild,
      let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ReviewPlatform") {
      let channel = FlutterMethodChannel(name: "video_converter/reviews", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "prepare" || call.method == "request" else {
          result(FlutterMethodNotImplemented); return
        }
        // Use the foreground Flutter scene, never an arbitrary background window.
        guard UIApplication.shared.applicationState == .active,
          let root = registrar.viewController,
          let scene = root.viewIfLoaded?.window?.windowScene,
          scene.activationState == .foregroundActive,
          root.presentedViewController == nil else {
          result(call.method == "prepare" ? false : nil); return
        }
        if call.method == "request" {
          if #available(iOS 16.0, *) { AppStore.requestReview(in: scene) }
          else { SKStoreReviewController.requestReview(in: scene) }
          result(nil) // An API attempt; StoreKit controls display and quotas.
        } else { result(true) }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NativeSeekSliderPlatform") {
      NativeSeekSliderPlatform.register(with: registrar)
    }
    if !communityBuild,
      let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CommercePlatform") {
      CommercePlatform.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MediaPlatform") {
      MediaPlatform.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "InputPlatform") {
      InputPlatform.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ProcessingLifecycle") {
      ProcessingLifecycle.register(with: registrar)
    }
  }
}
