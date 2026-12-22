import SwiftUI

/// Listen: play the verse's CHAPTER audio on the watch.
///
/// Honest labeling: narration is chapter-granular, so the button
/// reads "Listen to <Book> <Chapter>" — never "play the verse".
///
/// Entitlement (Michael's ruling, Dec 21, 2026 — the gate is
/// entitlement-based, not endpoint-based):
/// - The daily verse TEXT is free for everyone, everywhere:
///   the Today's Verse screen, the widgets, the complications.
/// - Narration STARTED from the watch is a Faith Map Plus
///   feature, full stop. Only a confirmed Plus user (live
///   /api/plus-status check below) streams on the watch.
///   Everyone else — free accounts and guests — gets the Plus
///   upgrade prompt on this screen.
/// - A free user is NEVER routed from here to the phone player:
///   the phone app's own 1/day listen taste cannot be triggered
///   from the watch. (The taste itself is unchanged inside the
///   phone app; it simply cannot be started from the wrist.)
/// - Remote-controlling a session the PHONE already started
///   (pause, skip, rewind — the Remote screen) is control, not
///   a new listen, and stays free for all tiers.
struct ListenView: View {
    @EnvironmentObject var store: WatchStore
    @EnvironmentObject var link: WatchLink
    @StateObject private var player = ChapterPlayer()
    @State private var plusConfirmed: Bool?
    @State private var checking = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let verse = store.payload?.verse, verse.hasAudio == true {
                    Text("Listen to \(verse.chapterLabel)")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    content(for: verse)
                } else {
                    Text("Faith Map")
                        .font(.headline)
                    Text("No narration is available for today's chapter.")
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .watchPalette()
        .navigationTitle("Listen")
        .task { await refreshPlus() }
    }

    @ViewBuilder
    private func content(for verse: WatchTodayPayload.Verse) -> some View {
        if !link.signedIn || link.idToken == nil {
            // Guest: no account, no token — and no playback. The
            // prompt points at Plus (which starts with signing in
            // on the iPhone); there is deliberately no route from
            // here into the phone player.
            plusPrompt("Listening on your watch is part of Faith Map Plus. Sign in on your iPhone to get Plus — the verse text is always free.")
        } else if checking || plusConfirmed == nil {
            ProgressView()
        } else if plusConfirmed == true {
            if let urlString = verse.audioUrl, let url = URL(string: urlString) {
                Button {
                    if player.currentTitle == verse.chapterLabel {
                        player.toggle()
                    } else {
                        player.play(url: url, title: verse.chapterLabel)
                    }
                } label: {
                    Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                }
                HStack(spacing: 12) {
                    Button { player.seek(by: -15) } label: {
                        Image(systemName: "gobackward.15")
                    }
                    Button { player.seek(by: 15) } label: {
                        Image(systemName: "goforward.15")
                    }
                }
                .font(.title3)
            } else {
                Text("Listening will be ready once your iPhone finishes syncing.")
                    .font(.caption2)
                    .foregroundColor(WatchPalette.secondary)
                    .multilineTextAlignment(.center)
            }
        } else {
            // Signed-in free: Plus upgrade prompt. NOT a route to
            // the phone — the free daily listen can only be spent
            // inside the phone app itself, never from the wrist.
            plusPrompt("Listening on your watch is part of Faith Map Plus. Upgrade on your iPhone or at havenmedia.app — reading is always free.")
        }
    }

    /// The Plus upgrade prompt shown to every non-Plus user who
    /// taps Listen. Informational only: no checkout on the watch.
    private func plusPrompt(_ detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "crown.fill")
                .font(.title3)
                .foregroundColor(WatchPalette.accent)
            Text("Faith Map Plus")
                .font(.caption)
                .fontWeight(.semibold)
            Text(detail)
                .font(.caption2)
                .foregroundColor(WatchPalette.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func refreshPlus() async {
        guard let token = link.idToken, link.signedIn else {
            plusConfirmed = false
            return
        }
        checking = true
        plusConfirmed = await WatchTodayClient.plusStatus(idToken: token)
        checking = false
    }
}
