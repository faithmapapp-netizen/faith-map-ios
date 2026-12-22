import SwiftUI

/// Remote: control the PHONE's listening session from the wrist.
///
/// Commands travel WatchConnectivity -> phone WatchSessionManager ->
/// AudioBridgeManager -> the web view as faithmap-audio-command
/// events, i.e. through the web player's single authorized play
/// path (metering identical to an in-app tap). Pause/resume of an
/// already-metered session debits nothing; a chapter skip meters
/// exactly like the equivalent in-app advance (Stage A parity).
///
/// Entitlement (Michael's ruling, Dec 21, 2026): the transport
/// buttons below — pause, skip, rewind on a session the PHONE
/// already started — are control, not a new listen, and stay
/// free for all tiers. The "Continue" resume button is the one
/// exception on this screen: it STARTS playback from the watch,
/// and watch-initiated narration is Plus-only, so non-Plus users
/// see the upgrade prompt in its place.
///
/// Requirements carried from FINAL-SPEC §1 F4: Remember My Place
/// (the resume entry below) and a clear disconnected state when
/// the phone cannot be reached.
struct RemoteView: View {
    @EnvironmentObject var store: WatchStore
    @EnvironmentObject var link: WatchLink
    @State private var lastCommandFailed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("iPhone Remote")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(WatchPalette.accent)

                if !link.phoneReachable {
                    disconnected
                } else {
                    if link.nowPlayingTitle.isEmpty {
                        Text("Nothing is playing on your iPhone.")
                            .font(.caption2)
                            .foregroundColor(WatchPalette.secondary)
                            .multilineTextAlignment(.center)
                    } else {
                        Text(link.nowPlayingTitle)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .multilineTextAlignment(.center)
                        Text(link.nowPlayingIsPlaying ? "Playing" : "Paused")
                            .font(.caption2)
                            .foregroundColor(WatchPalette.secondary)
                    }

                    HStack(spacing: 10) {
                        remoteButton("backward.end.fill", action: "previousChapter")
                        remoteButton(link.nowPlayingIsPlaying ? "pause.fill" : "play.fill", action: "togglePlayPause")
                        remoteButton("forward.end.fill", action: "nextChapter")
                    }
                    .font(.title3)

                    HStack(spacing: 12) {
                        remoteButton("gobackward.15", action: "seekBackward")
                        remoteButton("goforward.15", action: "seekForward")
                    }
                    .font(.body)

                    if let resume = store.payload?.resume {
                        Divider()
                        // Remember My Place: the user's saved
                        // reading/listening position, from the
                        // endpoint's resume entry. Unlike the
                        // transport buttons above, tapping
                        // Continue STARTS playback from the
                        // watch, so under the Dec 21, 2026 ruling
                        // it is Plus-only: Plus users get the
                        // button; everyone else gets the upgrade
                        // prompt. (Plus state here is the phone's
                        // synced entitlement via WatchLink —
                        // fail-closed: until the phone reports
                        // Plus, the prompt shows.)
                        if link.plusActive {
                            Button {
                                send("play")
                            } label: {
                                VStack(spacing: 2) {
                                    Text("Continue")
                                        .font(.caption2)
                                        .foregroundColor(WatchPalette.secondary)
                                    Text(resume.title)
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                }
                            }
                        } else {
                            Text("Continue listening from your watch is part of Faith Map Plus.")
                                .font(.caption2)
                                .foregroundColor(WatchPalette.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }

                    if lastCommandFailed {
                        Text("Your iPhone did not respond. Keep it nearby and try again.")
                            .font(.caption2)
                            .foregroundColor(WatchPalette.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .watchPalette()
        .navigationTitle("Remote")
    }

    private var disconnected: some View {
        VStack(spacing: 6) {
            Image(systemName: "iphone.slash")
                .font(.title2)
                .foregroundColor(WatchPalette.secondary)
            Text("iPhone not reachable")
                .font(.caption)
                .fontWeight(.semibold)
            Text("The remote controls listening on your iPhone. Bring it nearby and open Faith Map, then try again.")
                .font(.caption2)
                .foregroundColor(WatchPalette.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func remoteButton(_ systemImage: String, action: String) -> some View {
        Button { send(action) } label: {
            Image(systemName: systemImage)
        }
    }

    private func send(_ action: String) {
        lastCommandFailed = !link.sendCommand(action)
    }
}
