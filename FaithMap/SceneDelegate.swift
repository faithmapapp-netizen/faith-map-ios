import UIKit
import WebKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = WebViewController()
        window.makeKeyAndVisible()
        self.window = window
    }

    // Review-prompt bookkeeping (ReviewManager): the shell counts
    // app opens and remembers background stints so the prompt can
    // fire at a calm moment after ~3 opens, once.
    func sceneDidBecomeActive(_ scene: UIScene) {
        ReviewManager.shared.sceneDidBecomeActive()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        ReviewManager.shared.sceneDidEnterBackground()
    }
}
