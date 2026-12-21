import SwiftUI

/// Listen: play the verse's CHAPTER audio on the watch.
///
/// Honest labeling: narration is chapter-granular, so the button
/// reads "Listen to <Book> <Chapter>" — never "play the verse".
///
/// Entitlement (see ChapterPlayer's header for the full note):
/// - Guest (no token from the phone): no playback. The endpoint
///   does not even return an audio URL to guests.
/// - Signed-in Plus (confirmed live against /api/plus-status):
///   unlimited on-watch streaming.
/// - Signed-in free: the shared 1/day listen is metered inside the
///   phone/web player's authorized play() path, which an on-watch
///   stream cannot debit — so this screen directs the user to the
///   Remote, whose commands go through that metered path.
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
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Listen")
        .task { await refreshPlus() }
    }

    @ViewBuilder
    private func content(for verse: WatchTodayPayload.Verse) -> some View {
        if !link.signedIn || link.idToken == nil {
            Text("Sign in on your iPhone to listen.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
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
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        } else {
            Text("Your daily listen is counted on your iPhone. Use the Remote screen to listen there.")
                .font(.caption2)
                .foregroundColor(.secondary)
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
