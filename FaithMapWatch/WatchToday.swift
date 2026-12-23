import Foundation

/// Client + models for GET /api/watch/today — the frozen Moments
/// contract (see the build log in faith-map-web / the Moments
/// BUILD-LOG). Compiled into both the watch app and the watch
/// complication extension (see project.yml); Foundation-only.
///
/// Contract notes that matter on the wrist:
/// - `verse.text` is public reading — no auth needed.
/// - `verse.audioUrl` / `verse.audioKey` are present ONLY when the
///   request carried a signed-in user's Firebase token. Guests
///   never receive a chapter audio URL from this endpoint.
/// - The URL is a locator, not an entitlement: callers must check
///   listening rules (WatchEntitlement) before playing anything.
struct WatchTodayPayload: Codable {
    struct Verse: Codable {
        let bookId: String
        let book: String
        let chapter: Int
        let verse: Int
        let text: String
        let thought: String?
        let translationLabel: String
        let sourceLabel: String?
        let hasAudio: Bool?
        let audioKey: String?
        let audioUrl: String?

        var reference: String { "\(book) \(chapter):\(verse)" }
        /// Honest chapter label for the Listen screen: playback is
        /// chapter-granular, never verse-only.
        var chapterLabel: String { "\(book) \(chapter)" }
    }

    struct Resume: Codable {
        let bookId: String
        let chapter: Int
        let title: String
        let audioKey: String?
        let audioUrl: String?
        let hasAudio: Bool?
    }

    struct Progress: Codable {
        let chaptersRead: Int
        let booksFinished: Int
        let badges: Int
        let badgeIds: [String]?
    }

    struct Prayer: Codable {
        let title: String?
        let text: String?
    }

    /// Picker catalog (Build 27): the track's book list with
    /// chapter counts, plus the track's story list. Metadata only
    /// — ids, display names, counts. It NEVER carries audio
    /// locators; starting anything from the wrist still goes
    /// through the phone's authorized path with its fresh
    /// server-side Plus re-check. Present only on signed-in
    /// responses (same gate as resume/progress); older payloads
    /// and guest responses simply have no catalog.
    struct Catalog: Codable {
        struct Book: Codable {
            let id: String
            let name: String
            let chapters: Int
        }
        struct Story: Codable {
            let id: String
            let title: String
        }
        let books: [Book]
        let stories: [Story]
    }

    let date: String
    let track: String
    let signedIn: Bool
    let verse: Verse?
    let resume: Resume?
    let progress: Progress?
    let prayer: Prayer?
    let catalog: Catalog?
}

enum WatchTodayClient {
    static func fetch(track: String, date: String, idToken: String?) async -> WatchTodayPayload? {
        var components = URLComponents(string: "https://havenmedia.app/api/watch/today")
        components?.queryItems = [
            URLQueryItem(name: "track", value: track),
            URLQueryItem(name: "date", value: date),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        if let idToken = idToken, !idToken.isEmpty {
            request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let payload = try JSONDecoder().decode(WatchTodayPayload.self, from: data)
            // Track isolation: never accept a payload for a track
            // other than the one requested.
            guard payload.track == track else { return nil }
            return payload
        } catch {
            return nil
        }
    }

    /// GET /api/plus-status with the user's Firebase token.
    /// Returns true only on an explicit active=true response.
    static func plusStatus(idToken: String) async -> Bool {
        guard let url = URL(string: "https://havenmedia.app/api/plus-status") else { return false }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return false }
            return (json["active"] as? Bool) ?? false
        } catch {
            return false
        }
    }
}

/// Last-good payload cache, shared between the watch app and its
/// complication extension through the App Group, so the watch face
/// never goes blank: a missed refresh degrades to the cached verse
/// for the SAME track, never to another tradition's content.
enum WatchVerseCache {
    private static let payloadKey = "fm-watch-today-payload"
    private static let trackKey = "fm-watch-today-track"

    static func save(_ payload: WatchTodayPayload) {
        guard let data = try? JSONEncoder().encode(payload) else { return }
        SharedVerseStore.suite.set(data, forKey: payloadKey)
        SharedVerseStore.suite.set(payload.track, forKey: trackKey)
    }

    static func load(forTrack track: String) -> WatchTodayPayload? {
        guard SharedVerseStore.suite.string(forKey: trackKey) == track,
              let data = SharedVerseStore.suite.data(forKey: payloadKey),
              let payload = try? JSONDecoder().decode(WatchTodayPayload.self, from: data),
              payload.track == track
        else { return nil }
        return payload
    }
}
