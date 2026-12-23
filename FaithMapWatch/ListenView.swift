import SwiftUI

/// Listen: start the verse's CHAPTER playing on the iPhone.
///
/// Honest labeling: narration is chapter-granular, so the screen
/// reads "Listen to <Book> <Chapter>" — never "play the verse" —
/// and the button says where the sound comes out: the phone.
///
/// How a start travels (Build 25): WatchLink.sendStartChapter ->
/// phone WatchSessionManager -> AudioBridgeManager's dedicated
/// start entry point -> a 'faithmap-audio-command' event in the
/// web app, which navigates to the chapter and starts it through
/// the player's normal authorized path. On success this screen
/// switches to the Remote page, which mirrors the phone session.
///
/// Entitlement (Michael's ruling, Dec 21, 2026 — enforced in
/// depth, never by hiding UI alone):
/// - The daily verse TEXT is free for everyone, everywhere:
///   the Today's Verse screen, the widgets, the complications.
/// - Narration STARTED from the watch is a Faith Map Plus
///   feature, full stop. This screen shows its start button only
///   after a live /api/plus-status check confirms Plus (below);
///   everyone else — free accounts and guests — gets the Plus
///   upgrade prompt here.
/// - The phone enforces it again, independently: the web app
///   re-checks Plus server-side when the start command arrives
///   and refuses non-Plus before anything plays. A free user is
///   NEVER routed from here into the phone player's free daily
///   taste — the taste can only be spent inside the phone app
///   itself, never from the wrist.
/// - Remote-controlling a session the PHONE already started
///   (pause, skip, rewind — the Remote screen) is control, not
///   a new listen, and stays free for all tiers.
///
/// Build 25 also closed the hand-off this screen always depended
/// on: the web app now posts its session (sign-in state, Plus
/// state, Firebase token) to the shell's watchBridge handler, so
/// the token and entitlement this gate reads actually arrive.
/// (In Builds 22–24 nothing posted it, the watch always read
/// signed-out, and this screen could only ever show the guest
/// prompt — the "no button" state Michael reported.)
struct ListenView: View {
    @EnvironmentObject var store: WatchStore
    @EnvironmentObject var link: WatchLink
    /// The watch app's page selection (Verse 0 · Listen 1 ·
    /// Remote 2): a successful start hands over to the Remote.
    @Binding var tabSelection: Int
    @State private var plusConfirmed: Bool?
    @State private var checking = false
    @State private var startFailed = false

    var body: some View {
        NavigationStack {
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
        }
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
            if link.phoneReachable {
                Button {
                    startOnPhone(verse: verse)
                } label: {
                    Label("Play on iPhone", systemImage: "play.fill")
                }
                Text("Starts the chapter on your iPhone. Control it from the Remote screen.")
                    .font(.caption2)
                    .foregroundColor(WatchPalette.secondary)
                    .multilineTextAlignment(.center)
                // Build 27 picker: any chapter or story from the
                // user's own track, not just today's verse chapter.
                // The catalog rides the /api/watch/today payload
                // (signed-in only, metadata only — no audio
                // locators). Starting from a picker goes through
                // the same phone-side Plus enforcement as the
                // button above; this UI is shown only in the Plus
                // branch, and the web app re-checks at command
                // time regardless.
                if let catalog = store.payload?.catalog {
                    NavigationLink {
                        ChapterPickerView(tabSelection: $tabSelection)
                    } label: {
                        Label("Choose a chapter", systemImage: "list.bullet")
                    }
                    if !catalog.stories.isEmpty {
                        NavigationLink {
                            StoryPickerView(tabSelection: $tabSelection)
                        } label: {
                            Label("Choose a story", systemImage: "book.pages")
                        }
                    }
                }
                if startFailed {
                    Text("Your iPhone did not respond. Keep it nearby and try again.")
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                        .multilineTextAlignment(.center)
                }
            } else {
                disconnected
            }
        } else {
            // Signed-in free: Plus upgrade prompt. NOT a route to
            // the phone — the free daily listen can only be spent
            // inside the phone app itself, never from the wrist.
            plusPrompt("Listening on your watch is part of Faith Map Plus. Upgrade on your iPhone or at havenmedia.app — reading is always free.")
        }
    }

    private var disconnected: some View {
        VStack(spacing: 6) {
            Image(systemName: "iphone.slash")
                .font(.title2)
                .foregroundColor(WatchPalette.secondary)
            Text("iPhone not reachable")
                .font(.caption)
                .fontWeight(.semibold)
            Text("Listening starts on your iPhone. Bring it nearby and open Faith Map, then try again.")
                .font(.caption2)
                .foregroundColor(WatchPalette.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// Send the start request to the phone. On success, hand
    /// over to the Remote page: the chapter is starting on the
    /// phone, and the Remote mirrors and controls that session.
    private func startOnPhone(verse: WatchTodayPayload.Verse) {
        if link.sendStartChapter(bookId: verse.bookId, chapter: verse.chapter) {
            startFailed = false
            tabSelection = 2
        } else {
            startFailed = true
        }
    }

    /// The Plus upgrade prompt shown to every non-Plus user who
    /// opens Listen. Informational only: no checkout on the watch.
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

/// Chapter picker (Build 27): the user's track's books, from the
/// payload catalog, then that book's chapters. A chapter tap sends
/// the SAME startChapter command the Listen button uses — the
/// phone starts it through the player's authorized path after its
/// fresh Plus re-check — and on success this hands over to the
/// Remote page, exactly like a Listen-button start.
struct ChapterPickerView: View {
    @EnvironmentObject var store: WatchStore
    @Binding var tabSelection: Int

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if let books = store.payload?.catalog?.books, !books.isEmpty {
                    ForEach(books, id: \.id) { book in
                        NavigationLink {
                            ChapterListView(book: book, tabSelection: $tabSelection)
                        } label: {
                            Text(book.name)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    Text("Open Faith Map on your iPhone to load your library.")
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .watchPalette()
        .navigationTitle("Chapters")
    }
}

/// One book's chapter list (Build 27). Chapter counts come from
/// the catalog; a tap starts that chapter on the phone.
struct ChapterListView: View {
    @EnvironmentObject var link: WatchLink
    let book: WatchTodayPayload.Catalog.Book
    @Binding var tabSelection: Int
    @State private var startFailed = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if startFailed {
                    Text("Your iPhone did not respond. Keep it nearby and try again.")
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                        .multilineTextAlignment(.center)
                }
                if book.chapters >= 1 {
                    ForEach(1...book.chapters, id: \.self) { chapter in
                        Button("Chapter \(chapter)") {
                            if link.sendStartChapter(bookId: book.id, chapter: chapter) {
                                startFailed = false
                                tabSelection = 2
                            } else {
                                startFailed = true
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .watchPalette()
        .navigationTitle(book.name)
    }
}

/// Story picker (Build 27): the user's track's stories, from the
/// payload catalog. A story tap sends the startStory command; the
/// phone starts the story through StoryReader's authorized path
/// after its fresh Plus re-check, and on success this hands over
/// to the Remote page.
struct StoryPickerView: View {
    @EnvironmentObject var store: WatchStore
    @EnvironmentObject var link: WatchLink
    @Binding var tabSelection: Int
    @State private var startFailed = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if startFailed {
                    Text("Your iPhone did not respond. Keep it nearby and try again.")
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                        .multilineTextAlignment(.center)
                }
                if let stories = store.payload?.catalog?.stories, !stories.isEmpty {
                    ForEach(stories, id: \.id) { story in
                        Button(story.title) {
                            if link.sendStartStory(storyId: story.id) {
                                startFailed = false
                                tabSelection = 2
                            } else {
                                startFailed = true
                            }
                        }
                    }
                } else {
                    Text("Open Faith Map on your iPhone to load stories.")
                        .font(.caption2)
                        .foregroundColor(WatchPalette.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .watchPalette()
        .navigationTitle("Stories")
    }
}
