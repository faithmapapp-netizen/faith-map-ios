import SwiftUI

/// Watch palette (Build 23 — Michael's "colors very dark" report,
/// Dec 21, 2026). Build 22's three watch screens set no background,
/// so watchOS rendered default black with .secondary gray text,
/// while the phone widget and the approved store visuals are
/// cream/navy/gold. This is the ONE place to switch schemes:
///
///   .cream    — cream #FEF6E8 surface, navy #172D43 text, gold
///               #B99B56 accents. Matches the phone widget
///               (FaithMapWidget fmCream/fmNavy/fmGold) and the
///               store visuals Michael approved. DEFAULT.
///   .deepNavy — navy #172D43 surface, cream text, gold accents.
///               The deliberate-dark alternative if cream proves
///               harsh on watch OLED. Still branded, never the
///               system black/gray of Build 22.
///
/// Flip `style` below and rebuild; every watch screen reads only
/// these four colors.
enum WatchPalette {
    enum Style { case cream, deepNavy }

    // <<<< ONE-PLACE SWITCH: .cream (default) or .deepNavy >>>>
    static let style: Style = .cream

    static let fmCream = Color(red: 254.0 / 255.0, green: 246.0 / 255.0, blue: 232.0 / 255.0) // #FEF6E8
    static let fmNavy = Color(red: 23.0 / 255.0, green: 45.0 / 255.0, blue: 67.0 / 255.0)     // #172D43
    static let fmGold = Color(red: 185.0 / 255.0, green: 155.0 / 255.0, blue: 86.0 / 255.0)   // #B99B56

    static var background: Color { style == .cream ? fmCream : fmNavy }
    static var foreground: Color { style == .cream ? fmNavy : fmCream }
    static var secondary: Color { foreground.opacity(0.7) }
    static var accent: Color { fmGold }
}

extension View {
    /// Apply the watch palette to a screen: branded background
    /// edge-to-edge, branded primary text, and button tint in the
    /// foreground color (gold is reserved for eyebrows/accents —
    /// gold transport icons on cream would be low-contrast).
    func watchPalette() -> some View {
        self
            .foregroundColor(WatchPalette.foreground)
            .tint(WatchPalette.foreground)
            .background { WatchPalette.background.ignoresSafeArea() }
    }
}

/// Faith Map for Apple Watch (Moments build, 2026-12-21).
///
/// Three screens: Today's Verse (read), Listen (start the verse's
/// chapter on the phone, Plus-only), Remote (drive the phone
/// session).
/// No sign-in UI, no purchases — identity and entitlement arrive
/// from the phone over WatchConnectivity (WatchLink).
@main
struct FaithMapWatchApp: App {
    @StateObject private var link = WatchLink()
    @StateObject private var store = WatchStore()
    /// Page selection (Verse 0 · Listen 1 · Remote 2) — Listen
    /// moves the user to the Remote after a successful start.
    @State private var tabSelection = 0

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tabSelection) {
                TodayVerseView()
                    .tag(0)
                ListenView(tabSelection: $tabSelection)
                    .tag(1)
                RemoteView()
                    .tag(2)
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
