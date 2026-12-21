import SwiftUI

/// Faith Map for Apple Watch (Moments build, 2026-12-21).
///
/// Three screens: Today's Verse (read), Listen (the verse's chapter,
/// Plus-gated on-watch), Remote (drive the phone session).
/// No sign-in UI, no purchases — identity and entitlement arrive
/// from the phone over WatchConnectivity (WatchLink).
@main
struct FaithMapWatchApp: App {
    @StateObject private var link = WatchLink()
    @StateObject private var store = WatchStore()

    var body: some Scene {
        WindowGroup {
            TabView {
                TodayVerseView()
                ListenView()
                RemoteView()
            }
            .tabViewStyle(.verticalPage)
            .environmentObject(link)
            .environmentObject(store)
            .task {
                await store.load(link: link)
            }
            .onChange(of: link.track) { _ in
                Task { await store.load(link: link) }
            }
        }
    }
}

/// Loads today's payload for the current track and keeps the
/// last-good payload cached for the complications.
final class WatchStore: ObservableObject {
    @Published var payload: WatchTodayPayload?
    @Published var isLoading = false

    func load(link: WatchLink) async {
        let track = link.track
        await MainActor.run {
            self.isLoading = true
            // Show the cached verse for this track immediately; a
            // refresh replaces it. A different track's cache is
            // never shown (WatchVerseCache checks the track).
            if self.payload?.track != track {
                self.payload = WatchVerseCache.load(forTrack: track)
            }
        }
        let fresh = await WatchTodayClient.fetch(
            track: track,
            date: SharedVerseStore.localDateString(),
            idToken: link.idToken
        )
        await MainActor.run {
            self.isLoading = false
            if let fresh = fresh {
                self.payload = fresh
                WatchVerseCache.save(fresh)
            }
        }
    }
}
