import WidgetKit
import SwiftUI

/// Faith Map watch complications (WidgetKit, watchOS 10).
///
/// accessoryRectangular (Smart Stack): today's verse reference +
/// opening words. accessoryCircular / accessoryInline: the
/// reference only. Data comes from /api/watch/today for the user's
/// own track (handed from the phone over WatchConnectivity into
/// SharedVerseStore by the watch app), with the last-good payload
/// cached in the App Group so the face never goes blank — and a
/// failed refresh degrades to that same-track cache or a neutral
/// Faith Map state, never to another tradition's verse.
struct WatchVerseEntry: TimelineEntry {
    let date: Date
    let reference: String
    let text: String
    let isNeutral: Bool

    static var neutral: WatchVerseEntry {
        WatchVerseEntry(date: Date(), reference: "Faith Map", text: "", isNeutral: true)
    }

    static func from(_ payload: WatchTodayPayload) -> WatchVerseEntry {
        guard let verse = payload.verse else { return .neutral }
        return WatchVerseEntry(date: Date(), reference: verse.reference, text: verse.text, isNeutral: false)
    }
}

struct WatchVerseProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchVerseEntry {
        .neutral
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchVerseEntry) -> Void) {
        let track = SharedVerseStore.currentTrack
        if let cached = WatchVerseCache.load(forTrack: track) {
            completion(WatchVerseEntry.from(cached))
        } else {
            completion(.neutral)
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchVerseEntry>) -> Void) {
        let track = SharedVerseStore.currentTrack
        Task {
            let fresh = await WatchTodayClient.fetch(
                track: track,
                date: SharedVerseStore.localDateString(),
                idToken: nil
            )
            let entry: WatchVerseEntry
            if let fresh = fresh {
                WatchVerseCache.save(fresh)
                entry = WatchVerseEntry.from(fresh)
            } else if let cached = WatchVerseCache.load(forTrack: track) {
                entry = WatchVerseEntry.from(cached)
            } else {
                entry = .neutral
            }
            completion(Timeline(entries: [entry], policy: .after(SharedVerseStore.nextLocalMidnight())))
        }
    }
}

struct WatchVerseEntryView: View {
    var entry: WatchVerseEntry
    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.reference)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(Color(red: 185.0 / 255.0, green: 155.0 / 255.0, blue: 86.0 / 255.0))
                    .widgetAccentable()
                if !entry.isNeutral {
                    Text(entry.text)
                        .font(.caption)
                        .lineLimit(2)
                } else {
                    Text("Open Faith Map for today's verse.")
                        .font(.caption)
                        .lineLimit(2)
                }
            }
        case .accessoryCircular:
            // Reference only, stacked so it fits the circle:
            // chapter:verse large, book name small.
            VStack(spacing: 0) {
                Text(entry.isNeutral ? "FM" : chapterVerse)
                    .font(.system(.caption, design: .rounded))
                    .fontWeight(.bold)
                    .minimumScaleFactor(0.6)
                if !entry.isNeutral {
                    Text(bookName)
                        .font(.system(size: 8))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .widgetAccentable()
        case .accessoryInline:
            Text(entry.isNeutral ? "Faith Map" : entry.reference)
                .lineLimit(1)
        default:
            Text(entry.reference)
        }
    }

    /// "John 3:16" -> "3:16"
    private var chapterVerse: String {
        guard let space = entry.reference.lastIndex(of: " ") else { return entry.reference }
        return String(entry.reference[entry.reference.index(after: space)...])
    }

    /// "John 3:16" -> "John" (multi-word books keep all but the last token)
    private var bookName: String {
        guard let space = entry.reference.lastIndex(of: " ") else { return "" }
        return String(entry.reference[..<space])
    }
}

@main
struct FaithMapWatchWidget: Widget {
    let kind: String = "FaithMapWatchWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WatchVerseProvider()) { entry in
            WatchVerseEntryView(entry: entry)
        }
        .configurationDisplayName("Today's Verse")
        .description("Today's verse for your faith track, at a glance.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}
