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
/// ROUND 3 (PREPARED, NOT APPLIED — playback round-3 candidate B).
/// Two theory-fixes (Build 23 demote debounce; the web per-second
/// churn cut) did not cure the in-shell playback deaths, and the
/// round-3 trace (PLAYBACK-DIAGNOSIS.md) shows that after the churn
/// cut NOTHING in either codebase is scheduled in the window where
/// the element pauses — the only session-touching acts left on the
/// play path are this manager's responses to the 'playing' report:
/// setCategory(.playback, .spokenAudio) + setActive(true) landing
/// after WebContent has already started (and, per the ROUND 2 note,
/// already re-categorized the shared session for its own media).
/// This candidate removes the host from the session entirely during
/// a session: the session is configured exactly once, at attach
/// (the current idle configuration), and handleJSMessage NEVER
/// calls setCategory/setActive in response to a bridge post again.
/// Now Playing mirroring and remote-command registration are
/// unchanged. WebContent manages the session for its own audio, as
/// WebKit 167788 says it does regardless of host presets.
class AudioBridgeManager: NSObject {
    static let shared = AudioBridgeManager()

    private weak var webView: WKWebView?
    private var commandTokens: [Any] = []
    private var commandsConfigured = false
    private var uiSoundPlayers: [String: AVAudioPlayer] = [:]
    /// Elapsed seconds from the most recent Now Playing mirror;
    /// used to translate changePlaybackPosition scrubs into seek
    /// steps (see configureRemoteCommands).
    private var lastKnownElapsed: TimeInterval = 0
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
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            print("[AudioBridge] idle AVAudioSession configure failed: \(error)")
        }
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

    /// Watch Listen (Build 25): start a specific chapter — today's
    /// verse's chapter — playing in the web app, on the phone.
    ///
    /// Deliberately NOT part of relayableActions: this command
    /// carries a payload (bookId + chapter from the watch's
    /// /api/watch/today response), so it gets its own entry point
    /// with shape validation, and the event detail is built with
    /// JSONSerialization rather than string interpolation.
    ///
    /// This bridge is transport only. The entitlement decision —
    /// watch-initiated narration is Plus-only (owner ruling,
    /// Dec 21, 2026) — is enforced in the web app when the command
    /// lands: it re-checks /api/plus-status server-side at command
    /// time and refuses non-Plus before navigating or arming
    /// autoplay, so the phone's free daily listen taste can never
    /// be spent from the wrist. A refused command is a silent
    /// no-op here and in the page.
    func sendStartChapterCommand(bookId: String, chapter: Int) {
        // bookIds are our own endpoint's id space: lowercase slugs
        // (letters, digits, hyphens), bounded length; chapters are
        // small positive integers. Anything else is not a command
        // this bridge will carry.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        guard !bookId.isEmpty, bookId.count <= 40,
              bookId.unicodeScalars.allSatisfy(allowed.contains),
              (1...200).contains(chapter) else { return }
        configureRemoteCommands()
        let detail: [String: Any] = ["action": "startChapter", "bookId": bookId, "chapter": chapter]
        guard let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.dispatchEvent(new CustomEvent('faithmap-audio-command', {detail: \(json)}))"
        DispatchQueue.main.async {
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    /// Watch story picker (Build 27): start a specific story
    /// playing in the web app, on the phone. The mirror of
    /// sendStartChapterCommand for the story surface: a dedicated
    /// entry point (NOT part of relayableActions), the story id
    /// shape-validated natively, the event detail built with
    /// JSONSerialization rather than string interpolation.
    ///
    /// Transport only, exactly like the chapter start: the web
    /// app's story path re-checks Plus server-side at command
    /// time and refuses non-Plus silently before anything plays,
    /// so a watch-initiated start can never spend the phone's
    /// free daily listen taste. The Build 24 configure-once
    /// audio-session behavior is untouched — this method makes
    /// no AVAudioSession call, like every other dispatch here.
    func sendStartStoryCommand(storyId: String) {
        // Story ids are our own catalog's id space: lowercase
        // slugs (letters, digits, hyphens), bounded length.
        // Anything else is not a command this bridge will carry.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        guard !storyId.isEmpty, storyId.count <= 64,
              storyId.unicodeScalars.allSatisfy(allowed.contains) else { return }
        configureRemoteCommands()
        let detail: [String: Any] = ["action": "startStory", "storyId": storyId]
        guard let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.dispatchEvent(new CustomEvent('faithmap-audio-command', {detail: \(json)}))"
        DispatchQueue.main.async {
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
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
                // ROUND 3 candidate B: registration only — NO
                // AVAudioSession call is made in response to a
                // bridge post. The session was configured once at
                // attach; WebContent manages it for its own audio
                // from here (see the ROUND 3 note at the top).
                configureRemoteCommands()
            }
            updateNowPlaying(body)
        case "clear":
            // Explicit player unmount: clear the Now Playing entry
            // and tell the watch (Build 22 left the watch Remote
            // showing a stale title after clear). No session call —
            // see the ROUND 3 note.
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
