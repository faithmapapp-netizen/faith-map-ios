import Foundation
import WatchConnectivity

/// Phone side of WatchConnectivity (Moments build, 2026-12-21).
///
/// Phone -> Watch (applicationContext, latest-value-wins):
///   track       — the user's faith track (SharedVerseStore)
///   signedIn    — whether the web app has reported a signed-in session
///   plusActive  — last Plus state the web app reported
///   idToken     — the user's Firebase ID token, when the web app
///                 has handed one to the shell (see the gap note)
///   nowPlayingTitle / nowPlayingIsPlaying — the phone session's
///                 current chapter, mirrored from AudioBridgeManager
///
/// Watch -> Phone (sendMessage, immediate):
///   { command: <faithmap-audio-command action> } — forwarded into
///   the web view through AudioBridgeManager's existing dispatch
///   path, so a watch tap goes through the exact same authorized
///   play/metering path as an in-app tap.
///   { requestContext: true } — asks for a fresh context push.
///
/// GAP (documented in STAGE-B.md): no web code posts the Firebase
/// token or Plus state to the shell yet. The 'watchBridge' script
/// message handler in WebViewController accepts
/// {action: 'session', idToken, plusActive, signedIn} and calls
/// updateWebSession(...) below; until the web side posts it, the
/// watch receives track + now-playing only, reports signedIn=false,
/// and its Listen screen stays in the "sign in on iPhone" state
/// (the /api/watch/today endpoint only returns audioUrl to
/// signed-in requests anyway, so nothing leaks).
class WatchSessionManager: NSObject {
    static let shared = WatchSessionManager()

    private var idToken: String?
    private var plusActive = false
    private var signedIn = false
    private var nowPlayingTitle = ""
    private var nowPlayingIsPlaying = false

    private override init() {
        super.init()
        // AudioBridgeManager announces Now Playing changes on this
        // notification (it has no watch dependency of its own).
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleNowPlayingChanged(_:)),
            name: Notification.Name("FaithMapNowPlayingDidChange"),
            object: nil
        )
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Called by the web 'watchBridge' handler when the web app
    /// reports its session. All fields optional; only present
    /// values are updated.
    func updateWebSession(idToken: String?, plusActive: Bool?, signedIn: Bool?) {
        if let idToken = idToken { self.idToken = idToken }
        if let plusActive = plusActive { self.plusActive = plusActive }
        if let signedIn = signedIn { self.signedIn = signedIn }
        syncContext()
    }

    @objc private func handleNowPlayingChanged(_ notification: Notification) {
        let title = (notification.userInfo?["title"] as? String) ?? ""
        let isPlaying = (notification.userInfo?["isPlaying"] as? Bool) ?? false
        // Build 23 belt-and-braces: AudioBridgeManager now announces
        // only real title/status changes, but never push identical
        // Now Playing state to the watch twice — each push is a
        // context update + live message, and per-second duplicates
        // were half of the Build 22 stopping defect.
        guard title != nowPlayingTitle || isPlaying != nowPlayingIsPlaying else { return }
        nowPlayingTitle = title
        nowPlayingIsPlaying = isPlaying
        syncContext()
        // Also try an immediate message so an open Remote screen on
        // the watch updates without waiting for a context delivery.
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState == .activated, session.isReachable {
            session.sendMessage(
                ["nowPlayingTitle": nowPlayingTitle, "nowPlayingIsPlaying": nowPlayingIsPlaying],
                replyHandler: nil,
                errorHandler: nil
            )
        }
    }

    /// Push the latest context to the watch. Safe to call any time;
    /// a no-op until the session is activated and paired.
    func syncContext() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        var context: [String: Any] = [
            "track": SharedVerseStore.currentTrack,
            "signedIn": signedIn,
            "plusActive": plusActive,
            "nowPlayingTitle": nowPlayingTitle,
            "nowPlayingIsPlaying": nowPlayingIsPlaying,
        ]
        if let idToken = idToken {
            context["idToken"] = idToken
        }
        do {
            try session.updateApplicationContext(context)
        } catch {
            print("[WatchSession] updateApplicationContext failed: \(error)")
        }
    }
}

extension WatchSessionManager: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated {
            syncContext()
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // Reactivate for a new pairing, per WatchConnectivity guidance.
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleWatchMessage(message)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        handleWatchMessage(message)
        replyHandler(["received": true])
    }

    private func handleWatchMessage(_ message: [String: Any]) {
        if let action = message["command"] as? String {
            if action == "startChapter" {
                // Watch Listen: start today's chapter on the PHONE.
                // This is a start, not transport, and it carries a
                // payload, so it takes the bridge's dedicated,
                // shape-validated entry point — never the plain
                // transport relay. Entitlement is enforced in the
                // web app at command time (fresh /api/plus-status
                // check; non-Plus is refused before anything plays
                // and the free daily taste is never touched).
                if let bookId = message["bookId"] as? String,
                   let chapter = message["chapter"] as? Int {
                    AudioBridgeManager.shared.sendStartChapterCommand(bookId: bookId, chapter: chapter)
                }
            } else if action == "startStory" {
                // Watch story picker (Build 27): start a story on
                // the PHONE. Same discipline as startChapter — a
                // start, not transport; it carries a payload (a
                // story id from the watch catalog), so it takes the
                // bridge's dedicated, shape-validated story entry
                // point. Entitlement is enforced in the web app at
                // command time (fresh /api/plus-status check;
                // non-Plus refused before anything plays, the free
                // daily taste never touched from the wrist).
                if let storyId = message["storyId"] as? String {
                    AudioBridgeManager.shared.sendStartStoryCommand(storyId: storyId)
                }
            } else {
                // Remote transport from the watch: forward through
                // the audio bridge's existing dispatch path (the
                // web player's single authorized play path meters
                // it).
                AudioBridgeManager.shared.sendAudioCommand(action)
            }
        }
        if (message["requestContext"] as? Bool) == true {
            syncContext()
        }
    }
}
