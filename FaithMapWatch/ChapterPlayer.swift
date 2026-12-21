import AVFoundation
import Foundation

/// On-watch chapter playback (Listen screen).
///
/// Streams the verse's CHAPTER MP3 — narration is chapter-granular,
/// and the UI labels it as the chapter, never as the verse.
///
/// Entitlement gate (Michael's ruling, Dec 21, 2026): direct
/// on-watch streaming is offered ONLY when /api/plus-status
/// confirms Plus for the signed-in user. Watch-initiated
/// narration is Plus-only, full stop: free signed-in users get
/// the Plus upgrade prompt on the Listen screen — never a route
/// to the phone player, since the phone's 1/day taste cannot be
/// triggered from the wrist — and guests never play.
final class ChapterPlayer: ObservableObject {
    @Published var isPlaying = false
    @Published var currentTitle = ""

    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    func play(url: URL, title: String) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("[WatchPlayer] AVAudioSession failed: \(error)")
        }
        if player == nil {
            player = AVPlayer()
            statusObservation = player?.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                DispatchQueue.main.async {
                    self?.isPlaying = player.timeControlStatus == .playing
                }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
            ) { [weak self] _ in
                self?.isPlaying = false
            }
        }
        player?.replaceCurrentItem(with: AVPlayerItem(url: url))
        currentTitle = title
        player?.play()
    }

    func toggle() {
        guard let player = player else { return }
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            player.play()
        }
    }

    func pause() {
        player?.pause()
    }

    func seek(by seconds: TimeInterval) {
        guard let player = player, let item = player.currentItem else { return }
        let target = CMTimeGetSeconds(player.currentTime()) + seconds
        let clamped = max(0, min(target, CMTimeGetSeconds(item.duration)))
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600))
    }
}
