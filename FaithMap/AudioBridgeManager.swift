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
///     stop — plus, since the Moments build (2026-12-21), nextTrack /
///     previousTrack and skipForward / skipBackward (15s), dispatched
///     as nextChapter / previousChapter / seekForward / seekBackward —
///     (lock screen, headphone remotes, CarPlay, Apple Watch Now
///     Playing) are dispatched to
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
/// The session is promoted to .playback ON DEMAND only — when
/// the web player reports it is actually playing — and demoted
/// again on clear, or on a pause / stop that persists ~1.5s
/// (Build 23 debounce — a transient non-playing report must
/// never tear the session down under playing audio). The 1.0.1
/// shell activated a
/// .playback session at app launch, which seized audio focus on
/// open: opening Faith Map stopped other apps' audio (Spotify)
/// and cut in-call audio, and the app claimed Now Playing with
/// nothing playing (owner report, 2026-12-17). Background
/// playback while listening is unaffected: once promoted, the
/// .playback category plus UIBackgroundModes: audio (Info.plist)
/// keep narration playing with the screen locked, exactly as
/// Build 13 intended.
///
/// Build 20 first tried a preset resting category (.ambient,
/// never activated) against the companion defect — the web layer
/// plays the wooden-bead tap sound (app/sounds.ts — a global
/// click listener fires an HTMLAudioElement on every interactive
/// tap, tab bar included), and Spotify died on the first tab tap
/// even though it survived app open. The preset did not hold on
/// device; the ROUND 2 note below explains why and what
/// replaced it.
///
/// ROUND 2 (Build 21) — the resting-category half above was NOT
/// enough on device (owner re-test of Build 20, 2026-12-17: Spotify
/// still died on the first tab tap). The mechanism, confirmed
/// against WebKit's documented behavior (WebKit bug 167788 and the
/// long-standing silent-switch workaround literature): audio from
/// a WKWebView is produced by the separate WebContent process,
/// which manages the shared session for ITS media sessions — when
/// an HTMLAudioElement starts, WebContent re-categorizes the
/// session to .playback (non-mixable, no options) and activates
/// it, regardless of the category the host app preset. A host-side
/// preset therefore cannot protect other apps' audio from web
/// media playback; the category the host sets governs only the
/// host process's own audio. Two changes follow from that:
///
///   1. UI sounds no longer play through a web media element in
///      the shell at all. app/sounds.ts detects this bridge and
///      posts {action: 'uiSound', name}; the sounds play here via
///      AVAudioPlayer from bundled copies of the same WAVs, under
///      the host session the app actually controls. The bead (and
///      the select / quiz / achievement sounds) still play — they
///      just never start a WebContent media session. On plain web
///      nothing changes: no bridge, the element path runs, and a
///      browser tab has no shared session to protect.
///
///   2. The resting session is now ACTIVELY held: .ambient with
///      .mixWithOthers, setActive(true) at attach and after every
///      narration demotion. Activating .ambient never interrupts
///      anyone (it is the mixable category by design), and holding
///      it active means the native UI-sound player never crosses
///      an activation edge mid-tap. The launch fix is preserved in
///      substance: what seized Spotify at open in 1.0.1 was
///      activating .playback; an active .ambient session leaves
///      other apps' audio playing, which the Build 21 device
///      re-test must confirm alongside the tap path.
class AudioBridgeManager: NSObject {
    static let shared = AudioBridgeManager()

    private weak var webView: WKWebView?
    private var commandTokens: [Any] = []
    private var commandsConfigured = false
    /// True only while the session is in narration mode (.playback,
    /// promoted by a 'playing' report from the web player). The
    /// resting session is separately held active at .ambient — see
    /// configureIdleAudioSession — so this flag no longer tracks
    /// activation, only category ownership.
    private var narrationActive = false
    private var uiSoundPlayers: [String: AVAudioPlayer] = [:]
    /// Elapsed seconds from the most recent Now Playing mirror;
    /// used to translate changePlaybackPosition scrubs into seek
    /// steps (see configureRemoteCommands).
    private var lastKnownElapsed: TimeInterval = 0
    /// Pending debounced session demotion (Build 23). A non-playing
    /// 'state' report no longer demotes immediately — see
    /// scheduleDemotion. Cancelled by any 'playing' report, by the
    /// explicit 'clear', and by an interruption beginning.
    private var pendingDemotion: DispatchWorkItem?
    /// Last (title, status, isPlaying) triple announced to the watch
    /// via FaithMapNowPlayingDidChange (Build 23). Position-only
    /// reports (~1/sec during playback) update Now Playing silently
    /// and must not re-announce: each announcement drives a
    /// WatchConnectivity context push + live message, and that
    /// per-second churn is half of the Build 22 stopping defect.
    private var lastAnnouncedTitle: String?
    private var lastAnnouncedStatus: String?
    private var lastAnnouncedIsPlaying: Bool?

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
        guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            pendingDemotion?.cancel()
            pendingDemotion = nil
            // The system deactivated the session itself. Forget the
            // narration flag and leave the resting category mixable
            // behind it, so a later UI sound doesn't re-seize focus
            // under a stale .playback. No activation attempt here —
            // the session cannot be reactivated mid-interruption.
            narrationActive = false
            try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        case .ended:
            // Re-acquire the harmless resting session if the system
            // says resuming is appropriate; narration re-promotes
            // itself through the next 'playing' report if the user
            // resumes listening.
            let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume) {
                configureIdleAudioSession()
            }
        @unknown default:
            break
        }
    }

    // MARK: - Audio session

    /// Put the shared session in its resting state and HOLD it
    /// there: .ambient category with .mixWithOthers, actively set.
    /// Activating .ambient never interrupts other apps' audio —
    /// mixing is the category's defining behavior — so holding the
    /// session active from attach onward is safe for Spotify at
    /// launch (the 1.0.1 defect was activating .playback at launch,
    /// not activation itself) and means the native UI-sound player
    /// below never crosses an activation edge when a tap lands.
    func configureIdleAudioSession() {
        guard !narrationActive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            print("[AudioBridge] idle AVAudioSession configure failed: \(error)")
        }
    }

    /// Promote the shared session for spoken-word narration. Called
    /// ONLY when the web player reports actual playback (see
    /// handleJSMessage) — never at launch. Promoting to .playback
    /// interrupts whatever else is playing, which is correct the
    /// moment the user taps Listen and wrong at every other time.
    func activateAudioSession() {
        guard !narrationActive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            narrationActive = true
        } catch {
            print("[AudioBridge] AVAudioSession activation failed: \(error)")
        }
    }

    /// Demote the shared session when narration is no longer
    /// running (paused, stopped, finished, or the player
    /// unmounted). The deactivate half carries
    /// .notifyOthersOnDeactivation so an app narration interrupted
    /// (e.g. Spotify) gets its resume signal; the session then
    /// returns to the actively-held mixable resting state.
    func deactivateAudioSession() {
        pendingDemotion?.cancel()
        pendingDemotion = nil
        guard narrationActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            print("[AudioBridge] AVAudioSession deactivation failed: \(error)")
        }
        narrationActive = false
        configureIdleAudioSession()
    }

    /// Debounced demotion (Build 23 fix for the Build 22 stopping
    /// defect). Build 22 demoted on ANY non-playing 'state' report:
    /// one transient element pause during playback (seek/buffering
    /// reconciliation, system Now Playing bookkeeping) flipped the
    /// web status, posted isPlaying=false, and this manager tore
    /// down and re-categorized the shared session (.ambient +
    /// .mixWithOthers) underneath audio that was still supposed to
    /// be playing — host-process session manipulation pausing
    /// WKWebView audio, the WebKit-167788 failure class documented
    /// above. Narration stopped a few words in, every chapter.
    ///
    /// Now: a non-playing report only SCHEDULES demotion ~1.5s out.
    /// Any 'playing' report in that window cancels it, so a
    /// transient flap never touches the session. A genuine pause /
    /// stop / finish still demotes (1.5s later — Spotify's resume
    /// signal is delayed by that much, nothing more), and the
    /// explicit 'clear' (player unmount) still demotes immediately.
    private func scheduleDemotion() {
        guard narrationActive else { return }
        pendingDemotion?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingDemotion = nil
            self?.deactivateAudioSession()
        }
        pendingDemotion = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Announce a Now Playing change to WatchSessionManager ONLY
    /// when title/status/isPlaying actually changed (Build 23).
    /// The web player posts position ~1/sec during playback; those
    /// posts still refresh MPNowPlayingInfoCenter (lock-screen
    /// scrubber stays accurate) but no longer drive per-second
    /// WatchConnectivity traffic.
    private func announceNowPlayingIfChanged(title: String, status: String, isPlaying: Bool) {
        guard title != lastAnnouncedTitle
                || status != lastAnnouncedStatus
                || isPlaying != lastAnnouncedIsPlaying else { return }
        lastAnnouncedTitle = title
        lastAnnouncedStatus = status
        lastAnnouncedIsPlaying = isPlaying
        NotificationCenter.default.post(
            name: Notification.Name("FaithMapNowPlayingDidChange"),
            object: nil,
            userInfo: ["title": title, "isPlaying": isPlaying, "status": status]
        )
    }

    // MARK: - UI sounds (native playback)

    /// The UI sound names app/sounds.ts can request. Mirrors the
    /// web SoundName union exactly; anything else is ignored, so a
    /// web-side rename can never reach an arbitrary bundle path.
    private static let uiSoundNames: Set<String> = [
        "tap", "select", "correct", "wrong",
        "ach-chapter", "ach-quiz-perfect", "ach-streak",
        "ach-levelup", "ach-daily", "ach-first", "ach-book",
    ]

    /// Play a UI sound natively (Build 21). This is the round-2 fix
    /// for Spotify dying on the first in-app tap: the sound plays
    /// through AVAudioPlayer in THIS process, under the session
    /// this app controls — no HTMLAudioElement starts, so the
    /// WKWebView WebContent process never opens a media session and
    /// never re-categorizes the shared session to .playback. While
    /// narration owns the session the player simply plays over it
    /// in-process, matching the previous in-app behavior; otherwise
    /// the resting .ambient session is (re)asserted first.
    func playUISound(_ name: String) {
        guard Self.uiSoundNames.contains(name) else { return }
        if !narrationActive {
            configureIdleAudioSession()
        }
        do {
            let player: AVAudioPlayer
            if let cached = uiSoundPlayers[name] {
                player = cached
            } else {
                // The Sounds group flattens into the bundle root;
                // the subdirectory lookup covers a future folder-
                // reference regrouping without a code change.
                guard let url = Bundle.main.url(forResource: name, withExtension: "wav")
                        ?? Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "Sounds") else {
                    print("[AudioBridge] UI sound missing from bundle: \(name)")
                    return
                }
                player = try AVAudioPlayer(contentsOf: url)
                player.prepareToPlay()
                uiSoundPlayers[name] = player
            }
            // Mirror the web player's restart-from-zero semantics
            // for a sound retriggered while still playing.
            if player.isPlaying {
                player.stop()
                player.currentTime = 0
                player.prepareToPlay()
            }
            player.play()
        } catch {
            print("[AudioBridge] UI sound playback failed (\(name)): \(error)")
        }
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
        // Chapter skip (Moments, 2026-12-21): registering handlers
        // for next/previous track is also what makes the system show
        // skip controls (lock screen, CarPlay, headphone remotes and
        // the Apple Watch's built-in Now Playing app). The actions
        // are the web transport contract's nextChapter /
        // previousChapter, bound in the web player to the same
        // callbacks continuous-play auto-advance uses, so a remote
        // skip meters exactly like the equivalent in-app advance.
        center.nextTrackCommand.isEnabled = true
        commandTokens.append(center.nextTrackCommand.addTarget { [weak self] _ in
            self?.sendCommand("nextChapter")
            return .success
        })
        center.previousTrackCommand.isEnabled = true
        commandTokens.append(center.previousTrackCommand.addTarget { [weak self] _ in
            self?.sendCommand("previousChapter")
            return .success
        })
        // 15-second skip (the watch's "Listen Again" rewind and its
        // forward twin). The web contract's seek actions are fixed
        // ±15s steps, so the preferred interval is 15.
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]
        commandTokens.append(center.skipForwardCommand.addTarget { [weak self] _ in
            self?.sendCommand("seekForward")
            return .success
        })
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]
        commandTokens.append(center.skipBackwardCommand.addTarget { [weak self] _ in
            self?.sendCommand("seekBackward")
            return .success
        })
        // Scrubbing from a system surface: the web contract has no
        // absolute-seek action, so a position change is translated
        // into one ±15s seek step in the scrub's direction, using
        // the elapsed time this bridge last mirrored into Now
        // Playing. Documented approximation — repeated scrubs step
        // repeatedly, which matches the seek actions' granularity.
        center.changePlaybackPositionCommand.isEnabled = true
        commandTokens.append(center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self = self,
                  let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let delta = positionEvent.positionTime - self.lastKnownElapsed
            if delta >= 1 {
                self.sendCommand("seekForward")
                return .success
            }
            if delta <= -1 {
                self.sendCommand("seekBackward")
                return .success
            }
            return .success
        })
    }

    /// The remote-command actions this bridge will dispatch into
    /// the web view. WatchConnectivity relay (WatchSessionManager)
    /// arrives with arbitrary strings, so relayed actions are
    /// checked against this fixed list before interpolation into
    /// the event dispatch — the same fixed-literal safety the
    /// private sendCommand below relies on.
    private static let relayableActions: Set<String> = [
        "play", "pause", "stop", "togglePlayPause",
        "nextChapter", "previousChapter", "seekBackward", "seekForward",
    ]

    /// Entry point for commands that originate outside
    /// MPRemoteCommandCenter (the watch app's Remote screen, via
    /// WatchSessionManager). Routes through the identical dispatch
    /// path as a lock-screen command.
    func sendAudioCommand(_ action: String) {
        guard Self.relayableActions.contains(action) else { return }
        // A watch-initiated play is still a first playback report
        // for command-registration purposes: make sure the remote
        // commands and Now Playing claim exist before dispatching.
        configureRemoteCommands()
        sendCommand(action)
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
                // Playing again (or still): any pending demotion
                // from a transient non-playing flap is void.
                pendingDemotion?.cancel()
                pendingDemotion = nil
                configureRemoteCommands()
                activateAudioSession()
            } else {
                // Paused or idle: demote only if the non-playing
                // state PERSISTS (~1.5s debounce — Build 23; see
                // scheduleDemotion). The idle report at player mount
                // is a no-op there because narration is not active.
                scheduleDemotion()
            }
            updateNowPlaying(body)
        case "clear":
            // Explicit player unmount: demote immediately, no
            // debounce, and tell the watch (Build 22 left the watch
            // Remote showing a stale title after clear).
            deactivateAudioSession()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            lastKnownElapsed = 0
            announceNowPlayingIfChanged(title: "", status: "idle", isPlaying: false)
        case "uiSound":
            // UI sounds (tap bead, select, quiz and achievement
            // sounds) play natively — see playUISound. sounds.ts
            // posts here INSTEAD of starting an HTMLAudioElement
            // whenever this bridge exists.
            if let name = body["name"] as? String {
                playUISound(name)
            }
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
            lastKnownElapsed = 0
            announceNowPlayingIfChanged(title: "", status: "idle", isPlaying: false)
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
        lastKnownElapsed = currentTime
        // Let the watch's Remote screen mirror the phone session
        // (WatchSessionManager observes this; the bridge itself has
        // no WatchConnectivity dependency) — but only on an actual
        // title/status/isPlaying change, never on the ~1/sec
        // position posts (Build 23).
        announceNowPlayingIfChanged(title: title, status: status, isPlaying: isPlaying)
    }
}
