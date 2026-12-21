import UIKit
import WebKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }

        let window = UIWindow(windowScene: windowScene)
        let root = WebViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window

        // Cold launch from a widget tap: the URL arrives in the
        // connection options, not through scene(_:openURLContexts:).
        for context in connectionOptions.urlContexts {
            root.handleDeepLink(context.url)
        }
    }

    // Warm-start widget taps (app.havenmedia.faithmap://today?...).
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let root = window?.rootViewController as? WebViewController else { return }
        for context in URLContexts {
            root.handleDeepLink(context.url)
        }
    }

    // Review-prompt bookkeeping (ReviewManager): the shell counts
    // app opens and remembers background stints so the prompt can
    // fire at a calm moment after ~3 opens, once.
    func sceneDidBecomeActive(_ scene: UIScene) {
        ReviewManager.shared.sceneDidBecomeActive()
        // Coming forward is a cheap moment to re-mirror the web
        // app's current track into the App Group for widget/watch.
        (window?.rootViewController as? WebViewController)?.syncSharedTrackFromWeb()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        ReviewManager.shared.sceneDidEnterBackground()
    }
}
