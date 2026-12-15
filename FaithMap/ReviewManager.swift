import StoreKit
import UIKit
import WebKit

/// Faith Map review-prompt bridge.
///
/// Owner ruling (2026-12-10): the App Store review prompt belongs to
/// the release AFTER 1.0.1, and when it ships it must ask politely —
/// after the user has opened the app a few times, at a calm moment
/// (back on Home after a finished session), never mid-lesson or
/// mid-prayer, and never more than once from us: Apple's own
/// 3-per-year cap sits underneath, but our once-asked suppression is
/// persisted in UserDefaults and does not rely on it.
///
/// Two trigger paths, both gated by the same conditions
/// (openCount >= requiredOpens, never asked):
///   1. Web signal — the web app posts
///      window.webkit.messageHandlers.review.postMessage({action: "calmMoment"})
///      when the user lands back on Learn Home with a lesson completed
///      this session (see app/native-app.ts reviewCalmMoment).
///   2. Native fallback — a foreground return after the app spent a
///      real stretch in the background (>= 45 s), which is the shell's
///      own approximation of "returned to the app calmly".
///
/// "Opens" are counted here in the shell (scene activations), because
/// the web layer reloads inside one shell session and cannot see
/// cold starts. An activation counts at most once per 60 s so quick
/// app-switcher bounces do not inflate the count.
class ReviewManager: NSObject {
    static let shared = ReviewManager()

    private weak var webView: WKWebView?

    private let defaults = UserDefaults.standard
    private let openCountKey = "fm.review.openCount"
    private let lastCountedAtKey = "fm.review.lastCountedAt"
    private let lastBackgroundAtKey = "fm.review.lastBackgroundAt"
    private let askedAtKey = "fm.review.askedAt"

    /// Opens required before we may ask (owner: "~3 app opens").
    private let requiredOpens = 3
    /// Minimum gap between counted activations.
    private let countGap: TimeInterval = 60
    /// Minimum background stretch for the native fallback trigger.
    private let fallbackBackgroundGap: TimeInterval = 45

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    private var openCount: Int { defaults.integer(forKey: openCountKey) }
    private var asked: Bool { defaults.object(forKey: askedAtKey) != nil }

    // MARK: - Scene lifecycle (called from SceneDelegate)

    func sceneDidBecomeActive() {
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: lastCountedAtKey)
        if now - last >= countGap {
            defaults.set(openCount + 1, forKey: openCountKey)
            defaults.set(now, forKey: lastCountedAtKey)
        }
        // Native fallback: a genuine return (the app was backgrounded
        // for a while) is a calm moment on its own. First launch has
        // no background stamp and never triggers here.
        let backgroundAt = defaults.double(forKey: lastBackgroundAtKey)
        if backgroundAt > 0, now - backgroundAt >= fallbackBackgroundGap {
            defaults.set(0, forKey: lastBackgroundAtKey)
            askIfEligible()
        }
    }

    func sceneDidEnterBackground() {
        defaults.set(Date().timeIntervalSince1970, forKey: lastBackgroundAtKey)
    }

    // MARK: - JS message handling

    func handleJSMessage(_ body: [String: Any]) {
        guard let action = body["action"] as? String else { return }
        switch action {
        case "calmMoment":
            askIfEligible()
        default:
            break
        }
    }

    // MARK: - Asking

    private func askIfEligible() {
        guard !asked, openCount >= requiredOpens else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let scene = self.activeScene() else { return }
            // Stamp BEFORE calling: requestReview may silently show
            // nothing (Apple decides), and the owner's rule is that
            // we ask once either way.
            self.defaults.set(Date().timeIntervalSince1970, forKey: self.askedAtKey)
            if #available(iOS 18.0, *) {
                AppStore.requestReview(in: scene)
            } else {
                SKStoreReviewController.requestReview(in: scene)
            }
        }
    }

    private func activeScene() -> UIWindowScene? {
        if let scene = webView?.window?.windowScene {
            return scene
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}
