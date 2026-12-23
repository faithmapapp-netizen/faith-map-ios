import UIKit
import UserNotifications
import WebKit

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
        //
        // Feature-announcement push (Build 27): install the
        // notification-center delegate so announcement taps can be
        // routed into the web app. Installing a delegate requests
        // NO authorization and shows NO prompt — registration only
        // happens when the web app asks through the push bridge,
        // after the existing notification flow's authorization.
        UNUserNotificationCenter.current().delegate = PushBridge.shared
        // A cold launch FROM an announcement tap carries the
        // notification in the launch options; hold its deep link
        // until the web page is ready to consume it.
        if let remote = launchOptions?[.remoteNotification] as? [String: Any],
           let link = remote["link"] as? String {
            PushBridge.shared.holdTapLink(link)
        }
        return true
    }

    // MARK: - APNs registration (Build 27)

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushBridge.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Registration failure is not user-actionable in the shell:
        // no token is forwarded, the web app simply has no push
        // registration for this device until a later ask succeeds.
        print("[Push] APNs registration failed: \(error)")
    }

    // MARK: UISceneSession Lifecycle
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
}

/// Feature-announcement remote-push bridge (Build 27).
///
/// The shell's local NotificationManager schedules ON-DEVICE
/// reminders (daily verse / fasting) and is untouched by this
/// bridge. This bridge is the server-triggered path the local
/// manager cannot be: APNs registration + announcement taps.
///
/// Web -> shell: window.webkit.messageHandlers.push.postMessage:
///   {action: 'register'} — ask for remote notifications. System
///     authorization is requested through the SAME
///     UNUserNotificationCenter flow the local notification bridge
///     uses ([.alert, .sound, .badge]); only an authorized (or
///     provisional) status leads to registerForRemoteNotifications.
///   {action: 'getToken'} — re-dispatch the current APNs token, if
///     one is held, so a freshly loaded page can register it.
///
/// Shell -> web:
///   CustomEvent('faithmap-push', {detail: {type: 'token', token}})
///     — the APNs device token (hex). The web app owns identity:
///     it ties the token to the signed-in account by POSTing it to
///     /api/push/register with the user's own Firebase token. The
///     shell never sends the token anywhere itself.
///   CustomEvent('faithmap-announcement', {detail: {link}}) plus a
///     window.__fmAnnouncement stash — an announcement tap's deep
///     link (a surface key chosen by the owner at send time). The
///     stash mirrors the widget link's __fmOpenVerse pattern: on a
///     cold launch the event can beat the page's listener, so the
///     web consumer checks the stash on mount.
///
/// Announcement payloads from our server carry
/// {aps: {alert: {title, body}, sound}, fm_announcement: true,
/// link: '<surface key>'}. Anything without the fm_announcement
/// marker (the local reminders) keeps its existing behavior:
/// no foreground banner from this delegate, and taps simply open
/// the app as they always have.
class PushBridge: NSObject {
    static let shared = PushBridge()

    private weak var webView: WKWebView?
    private var pendingTapLink: String?
    private static let tokenDefaultsKey = "fm-apns-token"

    var currentToken: String? {
        UserDefaults.standard.string(forKey: Self.tokenDefaultsKey)
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    // MARK: - APNs token

    func didRegister(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(token, forKey: Self.tokenDefaultsKey)
        dispatchToken()
    }

    // MARK: - JS message handling

    func handleJSMessage(_ body: [String: Any]) {
        guard let action = body["action"] as? String else { return }
        switch action {
        case "register":
            registerForAnnouncements()
        case "getToken":
            dispatchToken()
        default:
            break
        }
    }

    /// Authorization goes through the existing notification flow:
    /// the same center and the same options the local bridge's
    /// requestAuthorization uses. Registration with APNs happens
    /// only on an authorized/provisional outcome; a denial is a
    /// quiet no-op (the in-app announcement card still reaches the
    /// user — it is the push's companion, by design).
    private func registerForAnnouncements() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                    if granted {
                        DispatchQueue.main.async {
                            UIApplication.shared.registerForRemoteNotifications()
                        }
                    }
                }
            default:
                break
            }
        }
    }

    // MARK: - Announcement taps

    /// Hold a tap's deep link until the web page can consume it.
    func holdTapLink(_ link: String) {
        pendingTapLink = link
        dispatchPendingTapIfNeeded()
    }

    /// Called by WebViewController once the app page has loaded.
    /// Dispatches the held link (stash + event) exactly once.
    func dispatchPendingTapIfNeeded() {
        guard let link = pendingTapLink, webView != nil else { return }
        pendingTapLink = nil
        dispatchAnnouncement(link: link)
    }

    // MARK: - Web dispatch

    private func dispatchToken() {
        guard let token = currentToken else { return }
        dispatch(event: "faithmap-push", detail: ["type": "token", "token": token], stash: nil)
    }

    private func dispatchAnnouncement(link: String) {
        dispatch(event: "faithmap-announcement", detail: ["link": link], stash: "window.__fmAnnouncement")
    }

    /// Send an event into the web app. The detail payload is JSON
    /// so announcement text can never break the JS. When `stash`
    /// names a window variable, the payload is assigned there
    /// first — the cold-launch safety the widget link uses.
    private func dispatch(event: String, detail: [String: Any], stash: String?) {
        guard let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        var js = "window.dispatchEvent(new CustomEvent('\(event)', {detail: \(json)}))"
        if let stash = stash {
            js = "\(stash)=\(json);" + js
        }
        DispatchQueue.main.async {
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

extension PushBridge: UNUserNotificationCenterDelegate {
    /// Foreground presentation: announcement pushes banner like
    /// any system notification. Anything else (the local
    /// reminders) returns no options, preserving the behavior the
    /// app has always had in the foreground.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.content.userInfo["fm_announcement"] != nil {
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([])
        }
    }

    /// A tap on an announcement holds its deep link for the web
    /// app; a tap on anything else just opens the app (the
    /// default, unchanged).
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        if userInfo["fm_announcement"] != nil, let link = userInfo["link"] as? String {
            holdTapLink(link)
        }
        completionHandler()
    }
}
