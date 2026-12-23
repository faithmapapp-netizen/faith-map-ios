import Foundation
import WatchConnectivity

/// Watch side of WatchConnectivity.
///
/// Receives from the phone (applicationContext): track, signedIn,
/// plusActive, idToken, nowPlayingTitle, nowPlayingIsPlaying.
/// Sends to the phone (sendMessage): { command: <action> } for the
/// Remote screen and { requestContext: true } on activation.
///
/// There is deliberately NO sign-in UI on the watch: identity only
/// ever arrives from the phone, per the October watch spec §5.
final class WatchLink: NSObject, ObservableObject {
    @Published var track: String = SharedVerseStore.currentTrack
    @Published var signedIn = false
    @Published var plusActive = false
    @Published var nowPlayingTitle = ""
    @Published var nowPlayingIsPlaying = false
    @Published var phoneReachable = false

    /// The Firebase ID token handed off from the phone. Kept in
    /// memory and the watch app's own defaults only — it is a
    /// short-lived token, refreshed by the phone on each sync.
    private(set) var idToken: String?

    override init() {
        super.init()
        idToken = UserDefaults.standard.string(forKey: "fm-watch-id-token")
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    /// Send a transport command to the PHONE session. Actions are
    /// the frozen web transport contract; the phone forwards them
    /// into its web view through the audio bridge. Returns false
    /// when the phone is unreachable — the Remote screen shows its
    /// disconnected state in that case.
    @discardableResult
    func sendCommand(_ action: String) -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            phoneReachable = false
            return false
        }
        session.sendMessage(["command": action], replyHandler: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.phoneReachable = false }
        }
        return true
    }

    /// Listen screen: ask the PHONE to start today's chapter
    /// (the chapter today's verse comes from) playing in the app.
    /// The payload is the verse's bookId + chapter from
    /// /api/watch/today. The phone relays it through the audio
    /// bridge's dedicated start entry point, and the web app
    /// enforces the Plus-only rule for watch-initiated narration
    /// at command time — this send is a request, never a bypass.
    /// Returns false when the phone is unreachable.
    @discardableResult
    func sendStartChapter(bookId: String, chapter: Int) -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            phoneReachable = false
            return false
        }
        session.sendMessage(
            ["command": "startChapter", "bookId": bookId, "chapter": chapter],
            replyHandler: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.phoneReachable = false }
        }
        return true
    }

    /// Story picker (Build 27): ask the PHONE to start a story
    /// playing in the app. Mirrors sendStartChapter exactly — the
    /// payload is a story id from the /api/watch/today catalog;
    /// the phone relays it through the audio bridge's dedicated
    /// story entry point, and the web app enforces the Plus-only
    /// rule for watch-initiated narration at command time (fresh
    /// /api/plus-status re-check; non-Plus refused silently, the
    /// free daily taste never touched from the wrist). Returns
    /// false when the phone is unreachable.
    @discardableResult
    func sendStartStory(storyId: String) -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            phoneReachable = false
            return false
        }
        session.sendMessage(
            ["command": "startStory", "storyId": storyId],
            replyHandler: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.phoneReachable = false }
        }
        return true
    }

    private func apply(context: [String: Any]) {
        DispatchQueue.main.async {
            if let track = context["track"] as? String,
               SharedVerseStore.validTrackIDs.contains(track) {
                self.track = track
                SharedVerseStore.setTrack(track)
            }
            if let signedIn = context["signedIn"] as? Bool { self.signedIn = signedIn }
            if let plusActive = context["plusActive"] as? Bool { self.plusActive = plusActive }
            if let title = context["nowPlayingTitle"] as? String { self.nowPlayingTitle = title }
            if let playing = context["nowPlayingIsPlaying"] as? Bool { self.nowPlayingIsPlaying = playing }
            if let token = context["idToken"] as? String {
                self.idToken = token
                UserDefaults.standard.set(token, forKey: "fm-watch-id-token")
            }
        }
    }
}

extension WatchLink: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated {
            apply(context: session.receivedApplicationContext)
            if session.isReachable {
                session.sendMessage(["requestContext": true], replyHandler: nil, errorHandler: nil)
            }
        }
        DispatchQueue.main.async { self.phoneReachable = session.isReachable }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.phoneReachable = session.isReachable }
        if session.isReachable {
            session.sendMessage(["requestContext": true], replyHandler: nil, errorHandler: nil)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(context: applicationContext)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        DispatchQueue.main.async {
            if let title = message["nowPlayingTitle"] as? String { self.nowPlayingTitle = title }
            if let playing = message["nowPlayingIsPlaying"] as? Bool { self.nowPlayingIsPlaying = playing }
        }
    }
}
