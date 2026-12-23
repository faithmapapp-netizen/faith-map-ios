import UIKit
import WebKit
import WidgetKit

/// Faith Map iOS wrapper — WKWebView loading the production web app.
/// No browser chrome: installs with app icon and splash, feels native.
/// Includes StoreKit 2 bridge for native Apple in-app purchases.
class WebViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {

    private var webView: WKWebView!

    // Production URL — v2 app entry
    private let appURL = URL(string: "https://havenmedia.app/?view=learn")!

    override func loadView() {
        let config = WKWebViewConfiguration()
        // App-bound domains (Build 14): Info.plist's WKAppBoundDomains lists
        // the hosts this web view may navigate to (the app itself, its audio
        // CDN, the Firebase auth handler, and Stripe checkout/portal, which
        // the web app reaches by in-page navigation). Opting into the limit
        // is what unlocks service workers in WKWebView — the web app's
        // offline reading (cached shell + per-track scripture) depends on
        // one. External link taps keep routing to Safari in
        // decidePolicyFor below, exactly as before.
        config.limitsNavigationsToAppBoundDomains = true
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        // Enable local storage / IndexedDB for offline progress
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        // StoreKit JS bridge — web app calls window.webkit.messageHandlers.storekit.postMessage(...)
        config.userContentController.add(self, name: "storekit")
        // Native Apple Sign-In bridge — web app calls window.webkit.messageHandlers.appleAuth.postMessage(...)
        config.userContentController.add(self, name: "appleAuth")
        // OAuth via system browser — web app calls window.webkit.messageHandlers.oauthAuth.postMessage(...)
        config.userContentController.add(self, name: "oauthAuth")
        // Local notifications bridge — web app calls window.webkit.messageHandlers.notifications.postMessage(...)
        config.userContentController.add(self, name: "notifications")
        // Native audio bridge — web player reports playback state via window.webkit.messageHandlers.audioBridge.postMessage(...)
        config.userContentController.add(self, name: "audioBridge")
        // Review prompt bridge — web app signals calm moments via window.webkit.messageHandlers.review.postMessage(...)
        config.userContentController.add(self, name: "review")
        // Watch session bridge (Moments, 2026-12-21) — the web app
        // may report its signed-in session via
        // window.webkit.messageHandlers.watchBridge.postMessage(
        // {action: 'session', idToken, plusActive, signedIn}) so the
        // shell can hand identity/entitlement to the Apple Watch.
        // No web code posts this yet; the handler is the native half
        // of the hand-off (see WatchSessionManager's gap note).
        config.userContentController.add(self, name: "watchBridge")
        // Feature-announcement push bridge (Build 27) — the web app
        // asks the shell to register for APNs remote notifications
        // via window.webkit.messageHandlers.push.postMessage(
        // {action: 'register' | 'getToken'}); the shell answers with
        // 'faithmap-push' token events and routes announcement taps
        // in as 'faithmap-announcement' events. See PushBridge in
        // AppDelegate.swift. The local 'notifications' bridge above
        // (on-device reminders) is a separate path, unchanged.
        config.userContentController.add(self, name: "push")
        // Qibla compass bridge (Build 18) — the web compass calls
        // window.FaithMapNative.startHeading()/stopHeading() directly
        // (feature-detected function calls, not postMessage), so a
        // document-start user script defines those functions and
        // forwards them to this handler; HeadingManager replies with
        // 'faith-map-heading' events. See HeadingManager.swift.
        config.userContentController.add(self, name: "heading")
        let headingBridgeScript = WKUserScript(source: """
            window.FaithMapNative = window.FaithMapNative || {};
            window.FaithMapNative.startHeading = function() { window.webkit.messageHandlers.heading.postMessage({action: 'startHeading'}); };
            window.FaithMapNative.stopHeading = function() { window.webkit.messageHandlers.heading.postMessage({action: 'stopHeading'}); };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(headingBridgeScript)

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.bounces = false
        view = webView

        if #available(iOS 15.0, *) {
            StoreKitManager.shared.attach(webView: webView)
        }
        NotificationManager.shared.attach(webView: webView)
        PushBridge.shared.attach(webView: webView)
        AudioBridgeManager.shared.attach(webView: webView)
        WatchSessionManager.shared.activate()
        ReviewManager.shared.attach(webView: webView)
        HeadingManager.shared.attach(webView: webView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        AppleAuthManager.shared.attach(webView: webView, viewController: self)
        syncSharedTrackFromWeb()
    }

    // MARK: - Shared track + widget sync (Moments, 2026-12-21)

    /// The web app owns the user's faith track (localStorage key
    /// 'fm-faith-track', app/faith-tracks.ts in faith-map-web; the
    /// default when unset is DEFAULT_TRACK_ID, 'christianity').
    /// The widget and the watch cannot read web storage, so the
    /// shell mirrors the value into the App Group
    /// (SharedVerseStore) whenever the page has loaded or the app
    /// comes forward. On an actual change it also invalidates every
    /// widget timeline (FINAL-SPEC §2.1 track-switch checklist) and
    /// pushes the new track to the watch.
    func syncSharedTrackFromWeb() {
        guard let webView = webView else { return }
        webView.evaluateJavaScript("localStorage.getItem('fm-faith-track')") { [weak self] result, _ in
            let track = (result as? String) ?? SharedVerseStore.defaultTrackID
            if SharedVerseStore.setTrack(track) {
                WidgetCenter.shared.reloadAllTimelines()
                self?.onSharedTrackChanged()
            }
        }
    }

    /// Hook for the watch sync (WatchSessionManager, same target).
    /// Kept as a separate method so the track path never depends on
    /// WatchConnectivity being active.
    private func onSharedTrackChanged() {
        WatchSessionManager.shared.syncContext()
    }

    // MARK: - Widget deep links

    /// Handles the app's registered URL scheme
    /// (CFBundleURLTypes in Info.plist: app.havenmedia.faithmap).
    /// The widget's widgetURL is
    /// app.havenmedia.faithmap://today?track=..&bookId=..&chapter=..&verse=..
    /// The link is stored in the App Group and, once the page has
    /// loaded, dispatched into the web view as a
    /// 'faithmap-open-verse' CustomEvent — the same event pattern
    /// the other bridges use. The web app consumes the event in
    /// app/bible-app.tsx (widget-redesign build, 2026-12-22): it
    /// validates the payload against the book catalog and opens the
    /// reader on the exact passage (openPassage), and for
    /// action=listen links it also forwards a startChapter audio
    /// command, which re-checks Plus server-side before playing.
    /// The payload is ALSO stashed on window.__fmOpenVerse before
    /// the event fires: on a cold launch the event can beat the web
    /// app's listener registration, and the consumer checks the
    /// stash on mount so a tap is never lost.
    func handleDeepLink(_ url: URL) {
        guard url.scheme == "app.havenmedia.faithmap", url.host == "today" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var values: [String: String] = [:]
        for item in items {
            if let value = item.value { values[item.name] = value }
        }
        // A widget tap must never switch the user's track by itself:
        // the widget only ever links the track it read from the App
        // Group, but if the two disagree the app-side value wins and
        // the timelines refresh instead.
        if let track = values["track"], track != SharedVerseStore.currentTrack {
            if SharedVerseStore.setTrack(track) {
                WidgetCenter.shared.reloadAllTimelines()
                onSharedTrackChanged()
            }
        }
        SharedVerseStore.savePendingVerseLink(values)
        dispatchPendingVerseLinkIfNeeded()
    }

    private var pageLoaded = false

    private func dispatchPendingVerseLinkIfNeeded() {
        guard pageLoaded, let values = SharedVerseStore.consumePendingVerseLink(),
              let data = try? JSONSerialization.data(withJSONObject: values),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.__fmOpenVerse=\(json);window.dispatchEvent(new CustomEvent('faithmap-open-verse', {detail: \(json)}))"
        DispatchQueue.main.async {
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - WKScriptMessageHandler

    private var webAuthManager: WebAuthManager?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if message.name == "storekit" {
            if #available(iOS 15.0, *) {
                StoreKitManager.shared.handleJSMessage(body)
            }
        } else if message.name == "appleAuth" {
            AppleAuthManager.shared.handleJSMessage(body)
        } else if message.name == "notifications" {
            NotificationManager.shared.handleJSMessage(body)
        } else if message.name == "audioBridge" {
            AudioBridgeManager.shared.handleJSMessage(body)
        } else if message.name == "review" {
            ReviewManager.shared.handleJSMessage(body)
        } else if message.name == "heading" {
            HeadingManager.shared.handleJSMessage(body)
        } else if message.name == "push" {
            PushBridge.shared.handleJSMessage(body)
        } else if message.name == "watchBridge" {
            if body["action"] as? String == "session" {
                WatchSessionManager.shared.updateWebSession(
                    idToken: body["idToken"] as? String,
                    plusActive: body["plusActive"] as? Bool,
                    signedIn: body["signedIn"] as? Bool
                )
            }
        } else if message.name == "oauthAuth" {
            let provider = body["provider"] as? String ?? "google"
            if webAuthManager == nil {
                webAuthManager = WebAuthManager(webView: webView)
            }
            webAuthManager?.startOAuth(provider: provider)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Build 12 — poster launch hold (cold start only, see showLaunchSplash).
        showLaunchSplash()
        // The web view loads underneath the splash — the hold never delays it.
        // Build 15 — the load goes through the bundled bootstrap page,
        // whose client-side hop is what the service worker can serve
        // offline (see loadBootstrap).
        loadBootstrap()
    }

    // MARK: - Launch poster hold (Build 12)

    /// Minimum time the poster stays up on cold start.
    private let splashMinDuration: TimeInterval = 3.0
    /// Hard cap: a slow network must never trap the user behind the poster.
    private let splashMaxDuration: TimeInterval = 5.0
    private var splashOverlay: UIView?
    private var splashMinElapsed = false
    private var splashLoadFinished = false
    private var splashDismissed = false

    /// Presents the same LaunchPoster treatment as LaunchScreen.storyboard
    /// (composed poster image, aspect-fit, on the poster's sky tone #1A4C79)
    /// above the web view, so the transition from the system launch screen is
    /// seamless. Runs once from viewDidLoad — this controller is created once
    /// per scene connection, i.e. cold start only: returning from the
    /// background or navigating inside the app never re-shows the poster.
    private func showLaunchSplash() {
        let overlay = UIView(frame: webView.bounds)
        overlay.backgroundColor = UIColor(red: 26.0 / 255.0, green: 76.0 / 255.0, blue: 121.0 / 255.0, alpha: 1.0)
        let imageView = UIImageView(image: UIImage(named: "LaunchPoster"))
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: overlay.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: overlay.bottomAnchor)
        ])
        overlay.translatesAutoresizingMaskIntoConstraints = false
        webView.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: webView.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: webView.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: webView.bottomAnchor)
        ])
        splashOverlay = overlay

        // Minimum-hold gate: after 3s, dismissal only waits on the first load.
        DispatchQueue.main.asyncAfter(deadline: .now() + splashMinDuration) { [weak self] in
            self?.splashMinElapsed = true
            self?.dismissLaunchSplashIfReady()
        }
        // Hard cap: dismiss at 5s even if the first load is still pending.
        DispatchQueue.main.asyncAfter(deadline: .now() + splashMaxDuration) { [weak self] in
            self?.dismissLaunchSplash()
        }
    }

    private func dismissLaunchSplashIfReady() {
        guard splashMinElapsed, splashLoadFinished else { return }
        dismissLaunchSplash()
    }

    private func dismissLaunchSplash() {
        guard !splashDismissed, let overlay = splashOverlay else { return }
        splashDismissed = true
        splashOverlay = nil
        if UIAccessibility.isReduceMotionEnabled {
            overlay.removeFromSuperview()
        } else {
            UIView.animate(withDuration: 0.35, animations: {
                overlay.alpha = 0
            }, completion: { _ in
                overlay.removeFromSuperview()
            })
        }
    }

    // MARK: - Bootstrap hop + offline safety net (Build 15)

    /// Cold start loads the bundled bootstrap page, which immediately
    /// hops to the app URL with a client-side location.replace.
    /// WKWebView does not let a service worker intercept the shell's own
    /// native loadRequest: Build 14's airplane-mode test showed the
    /// worker alive in-page (Profile showed real offline cache sizes)
    /// yet the cold start still landed on WebKit's error page, because
    /// the first document always went to the network. A navigation
    /// initiated from an existing page is the kind a service worker can
    /// serve, so the first document is a local file and the app URL is
    /// only ever reached through the hop. The poster overlay covers it.
    private func loadBootstrap() {
        if let bootstrapURL = Bundle.main.url(forResource: "bootstrap", withExtension: "html") {
            webView.loadFileURL(bootstrapURL, allowingReadAccessTo: bootstrapURL.deletingLastPathComponent())
        } else {
            // Bootstrap missing from the bundle (should never happen):
            // fall back to the direct load rather than a dead screen.
            webView.load(URLRequest(url: appURL))
        }
    }

    private var offlineOverlay: UIView?

    /// Shown when the app-URL load itself fails — an offline cold start
    /// the service worker could not serve. A friendly native state with
    /// a retry, instead of WebKit's black "This page couldn't load"
    /// page. Cleared by any successful load (didFinish), so it can
    /// never trap the user.
    private func showOfflineOverlay() {
        guard offlineOverlay == nil else { return }
        let overlay = UIView(frame: webView.bounds)
        overlay.backgroundColor = UIColor(red: 26.0 / 255.0, green: 76.0 / 255.0, blue: 121.0 / 255.0, alpha: 1.0)

        let label = UILabel()
        label.text = "No connection. Reconnect and tap Try again to open Faith Map."
        label.textColor = .white
        label.font = UIFont.systemFont(ofSize: 17, weight: .medium)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        let button = UIButton(type: .system)
        button.setTitle("Try again", for: .normal)
        button.setTitleColor(UIColor(red: 26.0 / 255.0, green: 76.0 / 255.0, blue: 121.0 / 255.0, alpha: 1.0), for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        button.backgroundColor = .white
        button.layer.cornerRadius = 10
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(retryFromOfflineOverlay), for: .touchUpInside)

        overlay.addSubview(label)
        overlay.addSubview(button)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        webView.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: webView.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: webView.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
            label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: overlay.centerYAnchor, constant: -36),
            label.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -32),
            button.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            button.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 20),
            button.widthAnchor.constraint(equalToConstant: 180),
            button.heightAnchor.constraint(equalToConstant: 48)
        ])
        offlineOverlay = overlay
    }

    private func hideOfflineOverlay() {
        offlineOverlay?.removeFromSuperview()
        offlineOverlay = nil
    }

    @objc private func retryFromOfflineOverlay() {
        hideOfflineOverlay()
        loadBootstrap()
    }

    /// True when a failed navigation was the app-URL load itself (the
    /// bootstrap hop's target), as opposed to a later in-app request.
    private func isAppURLFailure(_ error: Error) -> Bool {
        let failing = (error as NSError).userInfo[NSURLErrorFailingURLStringErrorKey] as? String
        guard let failingURL = failing.flatMap({ URL(string: $0) }) else { return false }
        return failingURL.host == appURL.host
            && (failingURL.query?.contains("view=learn") ?? false)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        splashLoadFinished = true
        dismissLaunchSplashIfReady()
        // Any successful load clears the offline safety net.
        hideOfflineOverlay()
        // The app page (not the local bootstrap file) is the first
        // load that can answer track / deep-link questions.
        if webView.url?.host?.contains("havenmedia.app") == true {
            pageLoaded = true
            syncSharedTrackFromWeb()
            dispatchPendingVerseLinkIfNeeded()
            // A cold launch from an announcement tap: deliver the
            // held deep link now that the page can consume it.
            PushBridge.shared.dispatchPendingTapIfNeeded()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A failed first load also ends the wait (the 3s minimum still applies);
        // the user then sees the web view's own state instead of the poster —
        // or, when the app load itself failed, the offline overlay.
        splashLoadFinished = true
        dismissLaunchSplashIfReady()
        if isAppURLFailure(error) {
            showOfflineOverlay()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        splashLoadFinished = true
        dismissLaunchSplashIfReady()
        if isAppURLFailure(error) {
            showOfflineOverlay()
        }
    }

    // Keep navigation inside the app for faith-map domains; open externals in Safari
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Build 15 bootstrap: the bundled file page is loaded from disk;
        // file URLs have no host, so allow them explicitly before the
        // host checks below. Its hop target (havenmedia.app) is allowed
        // by the host check as before.
        if let url = navigationAction.request.url, url.isFileURL {
            decisionHandler(.allow)
            return
        }
        // Web-initiated Safari hand-off: the Qibla compass (and any future
        // surface) marks a havenmedia.app link with ?out=safari when the
        // destination must open in Safari instead of inside the shell —
        // e.g. the live compass, which WKWebView cannot sensor-feed.
        if let url = navigationAction.request.url,
           url.host?.contains("havenmedia.app") == true,
           navigationAction.navigationType == .linkActivated,
           URLComponents(url: url, resolvingAgainstBaseURL: false)?
               .queryItems?.contains(where: { $0.name == "out" && $0.value == "safari" }) == true {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        if let url = navigationAction.request.url, let host = url.host {
            if host.contains("havenmedia.app") || host.contains("havenmedia.workers.dev") {
                decisionHandler(.allow)
                return
            }
            // External links (Stripe checkout, etc.) open in Safari
            if navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }
}
