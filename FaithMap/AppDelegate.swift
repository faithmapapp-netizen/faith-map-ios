import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Native audio: NOTHING is configured at launch. The 1.0.1
        // shell activated the .playback AVAudioSession here, which
        // seized audio focus on open — opening Faith Map stopped
        // Spotify, cut in-call audio, and claimed Now Playing with
        // nothing playing (owner report, 2026-12-17).
        // AudioBridgeManager now activates the session (and registers
        // remote commands) only when the web player reports actual
        // playback, and releases it on pause / stop / clear.
        return true
    }

    // MARK: UISceneSession Lifecycle
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
}
