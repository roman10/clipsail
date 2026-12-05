import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    let files = connectionOptions.urlContexts.map { $0.url }.filter { $0.isFileURL }
    if !files.isEmpty { InputPlatform.receiveInbound(files) }
  }
  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    InputPlatform.scanSharedInbox()
  }
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    // Media files are acquired privately; provider URLs never cross into Dart.
    let files = URLContexts.filter { $0.url.isFileURL }
    if !files.isEmpty { InputPlatform.receiveInbound(files.map { $0.url }) }
    if files.isEmpty { super.scene(scene, openURLContexts: URLContexts) }
  }
}
