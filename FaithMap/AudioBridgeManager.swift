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
/// The AVAudioSession is activated ON DEMAND only — when the web
/// player reports it is actually playing — and released again on
/// pause / stop / clear. The 1.0.1 shell activated a .playback
/// session at app launch, which seized audio focus on open: opening
/// Faith Map stopped other apps' audio (Spotify) and cut in-call
/// audio, and the app claimed Now Playing with nothing playing
/// (owner report, 2026-12-17). Background playback while listening
/// is unaffected: once activated, the .playback category plus
/// UIBackgroundModes: audio (Info.plist) keep narration playing
/// with the screen locked, exactly as Build 13 intended.
///
/// The session's RESTING category is .ambient, configured at
/// attach time WITHOUT activating the session. That half matters
/// as much as the on-demand activation: the web layer plays the
/// wooden-bead tap sound (app/sounds.ts — a global click listener
/// fires an HTMLAudioElement on every interactive tap, tab bar
/// included), and WKWebView activates the shared session whenever
/// web audio starts. Left at its default .soloAmbient category,
/// the first tap after launch activated a NON-mixable session and
/// iOS stopped other apps' audio (owner report, 2026-12-17:
/// Spotify survived app open on the Build 17 fix but died on the
/// first tab tap). .ambient mixes with other apps' audio, so UI
/// sounds coexist with Spotify; only a 'playing' report from the
/// narration player promotes the session to .playback, and
/// pause / stop / clear / interruption demote it back to .ambient.
class AudioBridgeManager: NSObject {
    static let shared = AudioBridgeManager()

    private weak var webView: WKWebView?
    private var commandTokens: [Any] = []
    private var commandsConfigured = false
    private var sessionActive = false

    func attach(webView: WKWebView) {
        self.webView = webView
        configureIdleAudioSession()
    }

    override init() {
        super.init()
        // The system deactivates the session itself when an
        // interruption (e.g. a phone call) begins. Forget our active
        // flag then, so the next 'playing' report from the web player
        // re-activates cleanly instead of being skipped as redundant.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    @objc private func handleInterruption(_ notification: Notification) {
        sessionActive = false
        // The system deactivated the session when the interruption
        // began; leave the resting category mixable behind it so a
        // later UI sound doesn't re-seize focus under .playback.
        configureIdleAudioSession()
    }

    // MARK: - Audio session (on-demand only)

    /// Put the shared session in its resting state: .ambient
    /// category, NOT activated. Setting a category alone never
    /// interrupts anyone — activation is what seizes focus, and
    /// activation stays reserved for narration playback. .ambient
    /// is mixable, so when WKWebView activates the session for a
    /// UI sound (the wooden-bead tap), other apps' audio keeps
    /// playing underneath it.
    func configureIdleAudioSession() {
        guard !sessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient)
        } catch {
            print("[AudioBridge] idle AVAudioSession category failed: \(error)")
        }
    }

    /// Activate the shared session for spoken-word narration. Called
    /// ONLY when the web player reports actual playback (see
    /// handleJSMessage) — never at launch. Activating a .playback
    /// session interrupts whatever else is playing, which is correct
    /// the moment the user taps Listen and wrong at every other time.
    func activateAudioSession() {
        guard !sessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            sessionActive = true
        } catch {
            print("[AudioBridge] AVAudioSession activation failed: \(error)")
        }
    }

    /// Release the shared session when playback is no longer running
    /// (paused, stopped, finished, or the player unmounted).
    /// .notifyOthersOnDeactivation lets an interrupted app (e.g.
    /// Spotify) resume, and the app stops claiming the system player.
    func deactivateAudioSession() {
        guard sessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            print("[AudioBridge] AVAudioSession deactivation failed: \(error)")
        }
        sessionActive = false
        // Demote back to the mixable resting category, so the next
        // UI sound (or any later web audio) activates a session
        // that coexists with other apps instead of stopping them.
        configureIdleAudioSession()
    }

    // MARK: - Remote commands (native -> web)

    /// Register lock-screen / headphone / CarPlay transport commands.
    /// Called lazily on the first actual playback report, NOT at
    /// launch: an app with enabled remote commands is a Now Playing
    /// claimant, and nothing should claim the system player before
    /// the user has listened to anything. Each command is forwarded
    /// into the web view; nothing here touches playback directly, so
    /// the web player's play() stays the single authorized route.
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
            // The web player's status is the session's source of
            // truth ('idle' | 'playing' | 'paused'; it posts on every
            // status and entry change, including the idle report at
            // mount — which must leave the session untouched).
            let isPlaying = (body["isPlaying"] as? Bool) ?? false
            if isPlaying {
                configureRemoteCommands()
                activateAudioSession()
            } else {
                // Paused or idle = not listening: release the session
                // so other audio is free again. Resuming re-enters
                // through the 'playing' report above.
                deactivateAudioSession()
            }
            updateNowPlaying(body)
        case "clear":
            deactivateAudioSession()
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
