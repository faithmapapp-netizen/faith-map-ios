import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Native audio package (1.0.1): prepare the system side of
        // chapter narration before the web view loads — spoken-word
        // playback session + lock-screen / CarPlay remote commands,
        // both bridged to the web player by AudioBridgeManager.
        AudioBridgeManager.shared.configureAudioSession()
        AudioBridgeManager.shared.configureRemoteCommands()
        return true
    }

    // MARK: UISceneSession Lifecycle
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
}
