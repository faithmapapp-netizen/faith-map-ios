import WidgetKit
import SwiftUI
import AppIntents

/// Faith Map Home / Lock Screen widget — "Today's Verse".
///
/// Data source (Moments build, 2026-12-21): GET /api/watch/today for
/// the USER'S OWN faith track, handed from the app through the App
/// Group (SharedVerseStore) and fetched with the device's LOCAL
/// date. This replaces the original Bible-only /api/push/verse feed,
/// which showed a Bible verse — headed "Daily Prayer" — to users on
/// every track.
///
/// Track isolation (FINAL-SPEC §2.1): if the fetch for the stored
/// track fails or returns no verse, the widget shows a neutral
/// Faith Map placeholder. It NEVER falls back to another
/// tradition's verse.
///
/// Header copy mirrors the web app's daily-verse card label,
/// "Today's Verse" (app/locales/en.json: learn.todaysVerse and
/// today.verse in faith-map-web).
///
/// Privacy (FINAL-SPEC §1 F1): the widget is user-configurable —
/// "Show Verse Text" off renders reference-only on every family,
/// for people who keep their practice private on a lock screen.

// MARK: - Configuration

struct VerseWidgetConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Today's Verse"
    static var description = IntentDescription(
        "Choose whether the full verse text appears on your Home and Lock Screen, or only its reference."
    )

    @Parameter(title: "Show Verse Text", default: true)
    var showVerseText: Bool
}

// MARK: - Entry

struct VerseEntry: TimelineEntry {
    let date: Date
    let text: String
    let reference: String
    let translationLabel: String
    let showText: Bool
    /// True when no verse could be loaded for the user's track: the
    /// view renders the neutral Faith Map state instead of scripture.
    let isNeutral: Bool
    let deepLinkURL: URL?

    static func neutral(showText: Bool) -> VerseEntry {
        VerseEntry(
            date: Date(),
            text: "",
            reference: "Faith Map",
            translationLabel: "",
            showText: showText,
            isNeutral: true,
            deepLinkURL: URL(string: "app.havenmedia.faithmap://today")
        )
    }
}

// MARK: - Provider

struct VerseProvider: AppIntentTimelineProvider {
    typealias Entry = VerseEntry
    typealias Intent = VerseWidgetConfiguration

    func placeholder(in context: Context) -> VerseEntry {
        // Neutral on purpose: the gallery placeholder must not put
        // one tradition's scripture in front of every user.
        VerseEntry.neutral(showText: true)
    }

    func snapshot(for configuration: VerseWidgetConfiguration, in context: Context) async -> VerseEntry {
        await fetchEntry(showText: configuration.showVerseText)
    }

    func timeline(for configuration: VerseWidgetConfiguration, in context: Context) async -> Timeline<VerseEntry> {
        let entry = await fetchEntry(showText: configuration.showVerseText)
        // Refresh at the next LOCAL midnight for the next day's verse.
        return Timeline(entries: [entry], policy: .after(SharedVerseStore.nextLocalMidnight()))
    }

    private func fetchEntry(showText: Bool) async -> VerseEntry {
        let track = SharedVerseStore.currentTrack
        var components = URLComponents(string: "https://havenmedia.app/api/watch/today")
        components?.queryItems = [
            URLQueryItem(name: "track", value: track),
            URLQueryItem(name: "date", value: SharedVerseStore.localDateString()),
        ]
        guard let url = components?.url else {
            return VerseEntry.neutral(showText: showText)
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  // The payload must be for the track we asked for;
                  // anything else is treated as no verse at all.
                  (json["track"] as? String) == track,
                  let verse = json["verse"] as? [String: Any],
                  let text = verse["text"] as? String, !text.isEmpty,
                  let book = verse["book"] as? String,
                  let chapter = verse["chapter"] as? Int,
                  let verseNumber = verse["verse"] as? Int
            else {
                return VerseEntry.neutral(showText: showText)
            }
            let reference = "\(book) \(chapter):\(verseNumber)"
            let translation = (verse["translationLabel"] as? String) ?? ""
            let source = (verse["sourceLabel"] as? String) ?? ""
            let label = source.isEmpty ? translation : "\(translation) · from \(source)"
            var link = URLComponents()
            link.scheme = "app.havenmedia.faithmap"
            link.host = "today"
            link.queryItems = [
                URLQueryItem(name: "track", value: track),
                URLQueryItem(name: "bookId", value: (verse["bookId"] as? String) ?? ""),
                URLQueryItem(name: "chapter", value: "\(chapter)"),
                URLQueryItem(name: "verse", value: "\(verseNumber)"),
            ]
            return VerseEntry(
                date: Date(),
                text: text,
                reference: reference,
                translationLabel: label,
                showText: showText,
                isNeutral: false,
                deepLinkURL: link.url
            )
        } catch {
            return VerseEntry.neutral(showText: showText)
        }
    }
}

// MARK: - View

private extension Color {
    static let fmCream = Color(red: 254.0 / 255.0, green: 246.0 / 255.0, blue: 232.0 / 255.0)
    static let fmNavy = Color(red: 23.0 / 255.0, green: 45.0 / 255.0, blue: 67.0 / 255.0)
    static let fmGold = Color(red: 185.0 / 255.0, green: 155.0 / 255.0, blue: 86.0 / 255.0)
}

struct VerseWidgetEntryView: View {
    var entry: VerseEntry
    @Environment(\.widgetFamily) var family

    private var isSystemFamily: Bool {
        family == .systemSmall || family == .systemMedium
    }

    var body: some View {
        content
            .widgetURL(entry.deepLinkURL)
            .modifier(SystemBackgroundModifier(enabled: isSystemFamily))
    }

    @ViewBuilder
    private var content: some View {
        if entry.isNeutral {
            neutralView
        } else {
            switch family {
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    header
                    if entry.showText {
                        Text(entry.text)
                            .font(.caption)
                            .lineLimit(2)
                    }
                    referenceLine
                }
            case .accessoryInline:
                if entry.showText {
                    Text("\(entry.reference): \(entry.text)")
                        .lineLimit(1)
                } else {
                    Text(entry.reference)
                        .lineLimit(1)
                }
            case .systemSmall:
                VStack(alignment: .leading, spacing: 6) {
                    header
                    if entry.showText {
                        Text(entry.text)
                            .font(.footnote)
                            .foregroundColor(.fmNavy)
                            .lineLimit(4)
                    }
                    Spacer()
                    referenceLine
                }
                .padding()
            case .systemMedium:
                VStack(alignment: .leading, spacing: 6) {
                    header
                    if entry.showText {
                        Text(entry.text)
                            .font(.body)
                            .foregroundColor(.fmNavy)
                            .lineLimit(3)
                    }
                    referenceLine
                }
                .padding()
            default:
                Text(entry.isNeutral ? "Faith Map" : entry.reference)
                    .padding()
            }
        }
    }

    private var header: some View {
        Text("Today's Verse")
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundColor(.fmGold)
            .widgetAccentable()
    }

    private var referenceLine: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.reference)
                .font(.caption2)
                .fontWeight(.semibold)
                .foregroundColor(family == .accessoryRectangular || family == .accessoryInline ? .primary : .fmNavy)
                .widgetAccentable()
            if !entry.translationLabel.isEmpty, family == .systemSmall || family == .systemMedium {
                Text(entry.translationLabel)
                    .font(.caption2)
                    .foregroundColor(.fmNavy.opacity(0.7))
            }
        }
    }

    private var neutralView: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            Text("Faith Map")
                .font(.headline)
                .foregroundColor(isSystemFamily ? .fmNavy : .primary)
            Text("Open Faith Map for today's verse.")
                .font(.caption2)
                .foregroundColor(isSystemFamily ? .fmNavy.opacity(0.7) : .secondary)
                .lineLimit(2)
        }
        .padding(isSystemFamily ? 12 : 4)
    }
}

/// Cream container background for the Home Screen families only;
/// accessory (lock screen) families render on the system material.
private struct SystemBackgroundModifier: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.containerBackground(Color.fmCream, for: .widget)
        } else {
            content
        }
    }
}

// MARK: - Widget

@main
struct FaithMapWidget: Widget {
    let kind: String = "FaithMapWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: VerseWidgetConfiguration.self, provider: VerseProvider()) { entry in
            VerseWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Today's Verse")
        .description("See today's verse for your faith track on your Home or Lock Screen.")
        .supportedFamilies([.accessoryRectangular, .accessoryInline, .systemSmall, .systemMedium])
    }
}
