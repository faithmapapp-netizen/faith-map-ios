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
///
/// Layout (widget redesign, 2026-12-22 — Build 26): each family has
/// its own layout instead of one scaled template. The previous build
/// hard-capped the verse (medium lineLimit 3 with the translation on
/// its own line; small lineLimit 4 under a header and a two-line
/// reference block), which clipped verses mid-word — Matthew 11:28
/// stopped at "lab…". Now: the reference and translation share ONE
/// footer line ("Matthew 11:28 · King James Version"), headers are
/// shrunk or dropped where space is tight, padding is compact, and
/// the verse takes the lines it needs at a readable minimum scale.
/// Scripture is verbatim — never edited to fit; a clean ellipsis is
/// the last resort only when a verse cannot fit at readable size.
/// systemLarge is new: the full verse in serif, with the day's
/// reflection line in a lower section that disappears for long
/// verses so scripture stays the hero. (No artwork is bundled in
/// this extension — the illustrated band is a later phase.)
///
/// Listen (medium/large, when the chapter has narration): a Link
/// tap zone deep-links into the app with action=listen. Widgets
/// cannot play audio; the app lands on the exact passage and starts
/// the chapter through the existing startChapter path, which
/// re-checks Plus server-side at command time — widget-started
/// narration is Plus-only (owner ruling, 2026-12-21), and a non-Plus
/// tap simply lands on the verse in the reader. No in-widget
/// playback, no entitlement logic here.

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
    /// The endpoint's one-line reflection for the day; shown only in
    /// the systemLarge lower section, and only for shorter verses.
    let thought: String
    let showText: Bool
    /// True when no verse could be loaded for the user's track: the
    /// view renders the neutral Faith Map state instead of scripture.
    let isNeutral: Bool
    let deepLinkURL: URL?
    /// Same deep link plus action=listen, present only when the
    /// verse's chapter has narration. Drives the Listen tap zone.
    let listenURL: URL?

    static func neutral(showText: Bool) -> VerseEntry {
        VerseEntry(
            date: Date(),
            text: "",
            reference: "Faith Map",
            translationLabel: "",
            thought: "",
            showText: showText,
            isNeutral: true,
            deepLinkURL: URL(string: "app.havenmedia.faithmap://today"),
            listenURL: nil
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
            let thought = (verse["thought"] as? String) ?? ""
            var link = URLComponents()
            link.scheme = "app.havenmedia.faithmap"
            link.host = "today"
            link.queryItems = [
                URLQueryItem(name: "track", value: track),
                URLQueryItem(name: "bookId", value: (verse["bookId"] as? String) ?? ""),
                URLQueryItem(name: "chapter", value: "\(chapter)"),
                URLQueryItem(name: "verse", value: "\(verseNumber)"),
            ]
            // The Listen tap zone reuses the same link with
            // action=listen; the shell's deep-link handler forwards
            // every query item into the web app's open-verse event,
            // whose consumer starts the chapter through the
            // Plus-re-checked startChapter path.
            var listenLink = link
            if (verse["hasAudio"] as? Bool) == true {
                listenLink.queryItems = (link.queryItems ?? []) + [
                    URLQueryItem(name: "action", value: "listen")
                ]
            }
            return VerseEntry(
                date: Date(),
                text: text,
                reference: reference,
                translationLabel: label,
                thought: thought,
                showText: showText,
                isNeutral: false,
                deepLinkURL: link.url,
                listenURL: (verse["hasAudio"] as? Bool) == true ? listenLink.url : nil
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
        family == .systemSmall || family == .systemMedium || family == .systemLarge
    }

    private var isAccessory: Bool {
        family == .accessoryRectangular || family == .accessoryInline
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
                rectangularView
            case .accessoryInline:
                if entry.showText {
                    Text("\(entry.reference): \(entry.text)")
                        .lineLimit(1)
                } else {
                    Text(entry.reference)
                        .lineLimit(1)
                }
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            case .systemLarge:
                largeView
            default:
                Text(entry.reference)
                    .padding()
            }
        }
    }

    // Lock Screen rectangular: the "Today's Verse" header line is
    // gone — the verse gets up to 3 lines and the reference keeps a
    // complete line of its own (layout priority + shrink floor, so
    // it is the verse, never the reference, that ellipsizes).
    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 1) {
            if entry.showText {
                Text(entry.text)
                    .font(.caption)
                    .lineLimit(3)
                Text(entry.reference)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(1)
                    .widgetAccentable()
            } else {
                Text(entry.reference)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .widgetAccentable()
            }
        }
    }

    // Home Screen small: no header (the reference identifies the
    // verse), compact padding, verse up to 6 lines, and the merged
    // reference · translation footer. The reference leads the footer
    // string, so any truncation lands on the translation's tail.
    private var smallView: some View {
        VStack(alignment: .leading, spacing: 5) {
            if entry.showText {
                Text(entry.text)
                    .font(.footnote)
                    .foregroundColor(.fmNavy)
                    .lineLimit(6)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                mergedReferenceLine
            } else {
                header
                Text(entry.reference)
                    .font(.system(.title3, design: .serif))
                    .fontWeight(.semibold)
                    .foregroundColor(.fmNavy)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if !entry.translationLabel.isEmpty {
                    Text(entry.translationLabel)
                        .font(.caption2)
                        .foregroundColor(.fmNavy.opacity(0.7))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 2)
            }
        }
        .padding(12)
    }

    // Home Screen medium: shrunk header, verse at body size with
    // room to wrap, merged footer line, Listen tap zone at the
    // footer's right when the chapter has narration.
    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            if entry.showText {
                Text(entry.text)
                    .font(.body)
                    .foregroundColor(.fmNavy)
                    .lineLimit(6)
                    .minimumScaleFactor(0.8)
            } else {
                Text(entry.reference)
                    .font(.system(.title2, design: .serif))
                    .fontWeight(.semibold)
                    .foregroundColor(.fmNavy)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 2)
            HStack(alignment: .bottom, spacing: 8) {
                mergedReferenceLine
                Spacer(minLength: 4)
                listenLink
            }
        }
        .padding(14)
    }

    // Home Screen large (NEW): the full verse in serif, merged
    // reference line, a Listen row when narration exists, and —
    // only for shorter verses — the day's reflection in a lower
    // section. Long verses take the whole card; the reflection
    // section shrinks away rather than crowding scripture.
    private var largeView: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if entry.showText {
                Text(entry.text)
                    .font(.system(.title3, design: .serif))
                    .foregroundColor(.fmNavy)
                    .lineLimit(12)
                    .minimumScaleFactor(0.7)
            } else {
                Text(entry.reference)
                    .font(.system(.largeTitle, design: .serif))
                    .fontWeight(.semibold)
                    .foregroundColor(.fmNavy)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
            }
            mergedReferenceLine
            listenRow
            if entry.showText, !entry.thought.isEmpty, entry.text.count < 170 {
                Spacer(minLength: 4)
                Rectangle()
                    .fill(Color.fmGold.opacity(0.55))
                    .frame(height: 1)
                Text(entry.thought)
                    .font(.system(.subheadline, design: .serif))
                    .italic()
                    .foregroundColor(.fmNavy.opacity(0.75))
                    .lineLimit(3)
            } else {
                Spacer(minLength: 2)
            }
        }
        .padding(16)
    }

    private var header: some View {
        Text("Today's Verse")
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundColor(.fmGold)
            .widgetAccentable()
    }

    /// Reference and translation on ONE line — the medium/small fix:
    /// the translation no longer spends a line of its own. The
    /// reference leads, so if anything ever ellipsizes it is the
    /// translation's tail, never the reference.
    private var mergedReferenceLine: some View {
        Text(entry.translationLabel.isEmpty ? entry.reference : "\(entry.reference) · \(entry.translationLabel)")
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundColor(isAccessory ? .primary : .fmNavy)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .widgetAccentable()
    }

    /// Compact Listen tap zone for the medium footer.
    @ViewBuilder
    private var listenLink: some View {
        if let url = entry.listenURL {
            Link(destination: url) {
                HStack(spacing: 3) {
                    Image(systemName: "play.circle.fill")
                    Text("Listen")
                }
                .font(.caption2)
                .fontWeight(.semibold)
                .foregroundColor(.fmGold)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
        }
    }

    /// Full-width Listen row for the large layout.
    @ViewBuilder
    private var listenRow: some View {
        if let url = entry.listenURL {
            Link(destination: url) {
                HStack(spacing: 5) {
                    Image(systemName: "play.circle.fill")
                    Text("Listen to this chapter")
                    Spacer()
                }
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(.fmGold)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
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
        .supportedFamilies([.accessoryRectangular, .accessoryInline, .systemSmall, .systemMedium, .systemLarge])
    }
}
