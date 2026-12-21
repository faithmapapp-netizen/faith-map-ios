import Foundation

/// Shared state between the Faith Map app, its Home / Lock Screen
/// widget, the watch app and the watch complications.
///
/// Everything lives in the App Group suite
/// `group.app.havenmedia.faithmap` so every target reads the SAME
/// values. This file is compiled into all four targets (see
/// project.yml) — it must stay Foundation-only and free of any
/// target-specific framework so it builds identically on iOS and
/// watchOS.
///
/// Track isolation rule (FINAL-SPEC §2.1): the stored track is the
/// ONLY track any glance surface may fetch. If a fetch for that
/// track fails, surfaces show a neutral Faith Map placeholder —
/// never another tradition's verse.
enum SharedVerseStore {
    static let appGroupID = "group.app.havenmedia.faithmap"

    private static let trackKey = "fm-track"
    private static let pendingVerseLinkKey = "fm-pending-verse-link"

    /// The 11 faith-track ids, mirrored from lib/watch-today.ts
    /// (WATCH_TRACK_IDS) in faith-map-web.
    static let validTrackIDs: Set<String> = [
        "christianity", "catholicism", "orthodoxy", "judaism", "islam",
        "buddhism", "hinduism", "mormon", "sikhism", "jehovah-witness",
        "exploring",
    ]

    /// Mirrors DEFAULT_TRACK_ID in app/faith-tracks.ts (faith-map-web):
    /// the track a user who has never picked one is on.
    static let defaultTrackID = "christianity"

    static var suite: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    /// The user's current faith track. Falls back to the app's
    /// default track when nothing valid is stored — never to a
    /// different tradition's content.
    static var currentTrack: String {
        guard let stored = suite.string(forKey: trackKey),
              validTrackIDs.contains(stored) else {
            return defaultTrackID
        }
        return stored
    }

    /// Store a new track. Returns true when the value actually
    /// changed, so callers can invalidate widget timelines and push
    /// the new track to the watch only when needed.
    @discardableResult
    static func setTrack(_ track: String) -> Bool {
        guard validTrackIDs.contains(track) else { return false }
        guard track != currentTrack else { return false }
        suite.set(track, forKey: trackKey)
        return true
    }

    /// The device's LOCAL calendar date as YYYY-MM-DD — the `date`
    /// parameter of GET /api/watch/today (frozen contract in the
    /// Moments BUILD-LOG). Sending the local date is what keeps the
    /// widget, the watch and the phone on the same "today".
    static func localDateString(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.timeZone = TimeZone.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Next local midnight — the WidgetKit timeline refresh point.
    static func nextLocalMidnight(after date: Date = Date()) -> Date {
        let calendar = Calendar.current
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: date) ?? date)
    }

    // MARK: - Widget deep link hand-off

    /// A verse deep link that arrived while the web view was not
    /// ready yet (cold launch from a widget tap). Stored as a small
    /// string dictionary: track, bookId, chapter, verse.
    static func savePendingVerseLink(_ values: [String: String]) {
        suite.set(values, forKey: pendingVerseLinkKey)
    }

    static func consumePendingVerseLink() -> [String: String]? {
        guard let values = suite.dictionary(forKey: pendingVerseLinkKey) as? [String: String] else {
            return nil
        }
        suite.removeObject(forKey: pendingVerseLinkKey)
        return values
    }
}
