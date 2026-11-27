import Foundation
import Supabase

/// A row of `public.parties` (supabase/migrations/202611210010_parties.sql, shared with Android).
struct PartyRow: Decodable {
    struct Lineup: Decodable {
        let time: String
        let artist: String
        let isHeadline: Bool?
        enum CodingKeys: String, CodingKey { case time, artist, isHeadline = "is_headline" }
    }
    struct PassRow: Decodable {
        let id: String
        let name: String
        let price: Double
        let capacity: Double?
        let perks: [String]?
    }

    let id: String
    let name: String
    let venue: String
    let city: String
    let startsAt: String
    let endsAt: String
    let genres: [String]?
    let about: String?
    let aboutTitle: String?
    /// `bundled:<imageName>` for the seeded parties, else a path in the `party-posters` bucket.
    let posterPath: String?
    let lineup: [Lineup]?
    let passes: [PassRow]?
    let status: String

    enum CodingKeys: String, CodingKey {
        case id, name, venue, city, genres, about, lineup, passes, status
        case startsAt = "starts_at", endsAt = "ends_at", aboutTitle = "about_title", posterPath = "poster_path"
    }

    /// Parses Postgres `timestamptz` text, with or without fractional seconds.
    static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    private static let istTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Kolkata")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// The feed's Event. [remaining] is `party_pass_remaining()` for this party (pass id → seats left).
    func toEvent(remaining: [String: Int], posterURL: (String) -> String?) -> Event? {
        guard let start = Self.date(startsAt) else { return nil }
        let end = Self.date(endsAt)
        let poster = posterPath ?? ""
        let image: String
        if poster.isEmpty { image = "" }
        else if poster.hasPrefix("bundled:") { image = String(poster.dropFirst("bundled:".count)) }
        else { image = posterURL(poster) ?? "" }
        let tiers = (passes ?? []).map {
            Pass(id: $0.id, name: $0.name,
                 detail: ($0.perks ?? []).isEmpty ? nil : ($0.perks ?? []).joined(separator: " · "),
                 price: Int($0.price), remaining: remaining[$0.id])
        }
        return Event(
            id: id, name: name, venue: venue, city: city, distanceKm: nil, date: start,
            genres: genres ?? [], fromPrice: tiers.map(\.price).min() ?? 0, imageName: image, passes: tiers,
            startTimeText: Self.istTime.string(from: start),
            endTimeText: end.map { Self.istTime.string(from: $0) },
            lineup: (lineup ?? []).map { LineupSlot(time: $0.time, artist: $0.artist, isHeadline: $0.isHeadline ?? false) },
            about: (about?.isEmpty == false) ? about : nil,
            aboutTitle: (aboutTitle?.isEmpty == false) ? aboutTitle! : "THE ROOM"
        )
    }
}

/// The party feed: published parties from `public.parties`, cached on disk for offline starts.
/// Cancelled parties are kept in `cancelledIDs` so pass holders can be told.
@MainActor
enum PartyRepository {
    struct Feed {
        var events: [Event]
        var cancelledIDs: Set<String>
    }

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("parties.v1.json")
    }

    /// Fetches from the server; on success saves the raw rows to disk. Throws when offline.
    static func fetch() async throws -> Feed {
        let client = try SupabaseManager.shared.makeClient()
        // Parties and seats left load at the same time.
        async let remainingFetch = try? client.rpc("party_pass_remaining").execute().data
        let data = try await client.from("parties").select().execute().data
        let remainingData = await remainingFetch
        let remaining = remainingData.flatMap { try? JSONDecoder().decode([String: [String: Int]].self, from: $0) } ?? [:]
        let feed = try decode(data, remaining: remaining)
        if let url = cacheURL { try? data.write(to: url, options: .atomic) }
        return feed
    }

    /// The last server answer from disk, or nil.
    static func cached() -> Feed? {
        guard let url = cacheURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? decode(data, remaining: [:])
    }

    /// Decodes row by row so one bad party never blanks the feed. A non-empty reply where no row
    /// decodes is treated as a bad reply (throws), not an empty feed.
    static func decode(_ data: Data, remaining: [String: [String: Int]]) throws -> Feed {
        let raw = try JSONSerialization.jsonObject(with: data) as? [Any] ?? []
        let rows: [PartyRow] = raw.compactMap { item in
            guard let d = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? JSONDecoder().decode(PartyRow.self, from: d)
        }
        if !raw.isEmpty && rows.isEmpty { throw URLError(.cannotParseResponse) }
        // An admin's RLS can also expose drafts; only published parties belong in the feed.
        let base = (Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let poster: (String) -> String? = { base.isEmpty ? nil : "\(base)/storage/v1/object/public/party-posters/\($0)" }
        let events = rows.filter { $0.status == "published" }
            .compactMap { $0.toEvent(remaining: remaining[$0.id] ?? [:], posterURL: poster) }
            .sorted { $0.date < $1.date }
        let cancelled = Set(rows.filter { $0.status == "cancelled" }.map(\.id))
        return Feed(events: events, cancelledIDs: cancelled)
    }
}
