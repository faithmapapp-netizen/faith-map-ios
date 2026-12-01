import AVFoundation
import MediaPlayer
import WebKit

/// Faith Map native audio bridge — system transport for chapter narration.
///
/// The narration itself lives in the web player (app/chapter-audio.tsx):
/// it owns the one audio element and the only authorized play path
/// (Plus gating + listen-credit metering run inside its play()). This
/// bridge never plays audio itself — it connects that player to the
/// system surfaces a WKWebView cannot reach on its own:
///
///   Native -> web: MPRemoteCommandCenter play / pause / togglePlayPause /
///     stop (lock screen, headphone remotes, CarPlay) are dispatched to
///     the page as CustomEvent('faithmap-audio-command', {detail:
///     {action}}), mirroring the StoreKit bridge's 'faithmap-storekit'
///     events. The web player binds those actions to the SAME
///     play()/pause()/stop() functions its on-screen buttons and Media
///     Session handlers use, so a car-screen tap goes through the exact
///     same authorization/metering path as an in-app tap.
///
///   Web -> native: the player reports playback state through
///     window.webkit.messageHandlers.audioBridge.postMessage({action:
///     'state', isPlaying, status, title, subtitle, duration,
///     currentTime, playbackRate}) and {action: 'clear'} when it
///     unmounts. Native mirrors that into MPNowPlayingInfoCenter so the
///     lock screen / CarPlay show the chapter with an accurate elapsed
///     time and rate.
///
/// The AVAudioSession is configured for spoken-word playback at app
/// launch (AppDelegate), which is also what lets narration keep playing
/// with the screen locked (UIBackgroundModes: audio in Info.plist).
class AudioBridgeManager: NSObject {
    static let shared = AudioBridgeManager()

    private weak var webView: WKWebView?
    private var commandTokens: [Any] = []
    private var commandsConfigured = false

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    // MARK: - Audio session

    /// Configure the shared audio session for spoken-word narration and
    /// activate it. Called once at app launch so the category is in
    /// place before the web view loads; the web player owns the audio
    /// element — this only prepares the system side (background
    /// playback, lock-screen / CarPlay routing).
    func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        } catch {
            print("[AudioBridge] AVAudioSession setup failed: \(error)")
        }
    }

    // MARK: - Remote commands (native -> web)

    /// Register lock-screen / headphone / CarPlay transport commands.
    /// Each command is forwarded into the web view; nothing here touches
    /// playback directly, so the web player's play() stays the single
    /// authorized route.
    func configureRemoteCommands() {
        guard !commandsConfigured else { return }
        commandsConfigured = true
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        commandTokens.append(center.playCommand.addTarget { [weak self] _ in
            self?.sendCommand("play")
            return .success
        })
        center.pauseCommand.isEnabled = true
        commandTokens.append(center.pauseCommand.addTarget { [weak self] _ in
            self?.sendCommand("pause")
            return .success
        })
        center.togglePlayPauseCommand.isEnabled = true
        commandTokens.append(center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.sendCommand("togglePlayPause")
            return .success
        })
        center.stopCommand.isEnabled = true
        commandTokens.append(center.stopCommand.addTarget { [weak self] _ in
            self?.sendCommand("stop")
            return .success
        })
    }

    private func sendCommand(_ action: String) {
        // Action strings are fixed literals from configureRemoteCommands,
        // so interpolating one into the event detail is safe.
        let js = "window.dispatchEvent(new CustomEvent('faithmap-audio-command', {detail: {action: '\(action)'}}))"
        DispatchQueue.main.async {
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - JS message handling (web -> native)

    func handleJSMessage(_ body: [String: Any]) {
        guard let action = body["action"] as? String else { return }
        switch action {
        case "state":
            updateNowPlaying(body)
        case "clear":
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        default:
            break
        }
    }

    // MARK: - Now Playing

    private func updateNowPlaying(_ body: [String: Any]) {
        let title = body["title"] as? String ?? ""
        let status = body["status"] as? String ?? "idle"
        // An idle player with nothing loaded has nothing to show; an
        // idle player WITH a title is a finished chapter — the web side
        // sends 'clear' on unmount, so an idle state here just drops
        // any stale entry.
        if status == "idle" {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let isPlaying = (body["isPlaying"] as? Bool) ?? false
        let duration = (body["duration"] as? NSNumber)?.doubleValue ?? 0
        let currentTime = (body["currentTime"] as? NSNumber)?.doubleValue ?? 0
        let rate = (body["playbackRate"] as? NSNumber)?.doubleValue ?? 1

        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = title
        if let subtitle = body["subtitle"] as? String, !subtitle.isEmpty {
            info[MPMediaItemPropertyArtist] = subtitle
        }
        info[MPMediaItemPropertyMediaType] = NSNumber(value: MPMediaType.anyAudio.rawValue)
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        // Rate 0 while paused: the system derives the scrubber position
        // from elapsed + rate, so a paused entry must not keep advancing.
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        info[MPNowPlayingInfoPropertyIsLiveStream] = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
