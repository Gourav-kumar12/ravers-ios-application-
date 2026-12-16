//
//  CommunityService.swift
//  Raverse-ios
//
//  Community data: party interest, discussion / Buzz / Lost & Found posts, crews and group chats, carpools
//  and travel, extra tickets and the leaderboard. Every call is a server function from
//  supabase/migrations/202612130001_community.sql. The server checks who is calling, that they are 18+,
//  validates every field and hides blocked people; the app never writes these tables directly.
//

import Foundation
import Supabase

// MARK: - Models

nonisolated struct CommunityPerson: Decodable, Hashable {
    let id: String
    let name: String
    let avatarPath: String?

    /// Public URL of their profile photo in the profile-images bucket.
    var avatarURL: URL? {
        guard let avatarPath, !avatarPath.isEmpty else { return nil }
        if avatarPath.hasPrefix("https://") { return URL(string: avatarPath) }
        let base = (Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else { return nil }
        return URL(string: "\(base)/storage/v1/object/public/profile-images/\(avatarPath)")
    }
    var initial: String { String(name.prefix(1)).uppercased() }
}

nonisolated struct PartySocial: Decodable, Hashable {
    var interested: Int
    var going: Int
    var myStatus: String?
    var discussion: Int
    var crews: Int
    var rides: Int
    var listings: Int
    static let empty = PartySocial(interested: 0, going: 0, myStatus: nil, discussion: 0, crews: 0, rides: 0, listings: 0)
}

/// The counts a party card shows: going / interested and how many discussion posts.
nonisolated struct PartyCardSocial: Decodable, Hashable {
    var interested: Int
    var going: Int
    var discussion: Int
}

nonisolated enum PostKind: String, CaseIterable {
    case discussion, buzz, lost, found
}

/// Discussion categories (the chips under "Community discussion").
nonisolated enum PostCategory: String, CaseIterable, Identifiable {
    case all, general, tickets, venue, pricing, artist, travel
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "All"
        case .general: "General"
        case .tickets: "Tickets"
        case .venue: "Venue"
        case .pricing: "Pricing"
        case .artist: "Artist"
        case .travel: "Travel"
        }
    }
}

nonisolated struct CommunityPost: Decodable, Identifiable, Hashable {
    let id: String
    let kind: String
    let partyId: String?
    let partyName: String?
    let city: String
    let category: String
    let body: String
    let createdAt: Date
    let author: CommunityPerson
    let isMine: Bool
    var likes: Int
    var liked: Bool
}

nonisolated struct CrewSummary: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let partyId: String
    let partyName: String
    let partyStartsAt: Date
    let city: String
    let maxMembers: Int
    let members: Int
    let joined: Bool
    let owner: CommunityPerson
}

nonisolated struct MyGroup: Decodable, Identifiable, Hashable {
    let id: String
    let kind: String
    let name: String
    let partyId: String?
    let partyName: String?
    let inviteCode: String?
    let isOpen: Bool
    let isOwner: Bool
    let maxMembers: Int
    let members: Int
    let createdAt: Date
    let lastMessageAt: Date?
    let lastMessage: String?

    var symbol: String {
        switch kind { case "ride": "car.fill"; case "ticket": "ticket.fill"; default: "person.3.fill" }
    }
}

nonisolated struct GroupMember: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let avatarPath: String?
    let role: String
    var person: CommunityPerson { CommunityPerson(id: id, name: name, avatarPath: avatarPath) }
}

nonisolated struct GroupDetail: Decodable, Hashable {
    let id: String
    let kind: String
    let name: String
    let partyId: String?
    let partyName: String?
    let inviteCode: String?
    let isOpen: Bool
    let isOwner: Bool
    let maxMembers: Int
    let members: [GroupMember]
}

nonisolated struct GroupMessage: Decodable, Identifiable, Hashable {
    let id: String
    let body: String
    let createdAt: Date
    let isMine: Bool
    let sender: CommunityPerson
}

nonisolated enum RideMode: String, CaseIterable, Identifiable {
    case car, bike, cab, train, bus, flight
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .car: "car.fill"
        case .bike: "bicycle"
        case .cab: "car.side.fill"
        case .train: "tram.fill"
        case .bus: "bus.fill"
        case .flight: "airplane"
        }
    }
    static let carpool: [RideMode] = [.car, .bike, .cab]
    static let travel: [RideMode] = [.train, .bus, .flight]
}

nonisolated struct Ride: Decodable, Identifiable, Hashable {
    let id: String
    let partyId: String
    let partyName: String
    let venue: String
    let city: String
    let mode: String
    let fromArea: String
    let departAt: Date
    let seats: Int
    let costShare: Int
    let note: String
    let status: String
    let createdAt: Date
    let groupId: String?
    let isMine: Bool
    let driver: CommunityPerson
    let taken: Int
    let pending: Int
    let myRequest: String?

    var rideMode: RideMode { RideMode(rawValue: mode) ?? .car }
    var seatsLeft: Int { max(0, seats - taken) }
}

nonisolated struct SeatRequest: Decodable, Identifiable, Hashable {
    var id: String { riderId }
    let riderId: String
    let status: String
    let note: String
    let createdAt: Date
    let rider: CommunityPerson
}

nonisolated struct TicketListing: Decodable, Identifiable, Hashable {
    let id: String
    let partyId: String
    let partyName: String
    let venue: String
    let city: String
    let partyStartsAt: Date
    let tierName: String
    let quantity: Int
    let priceEach: Int
    let note: String
    let status: String
    let createdAt: Date
    let isMine: Bool
    let seller: CommunityPerson
}

nonisolated struct LeaderRow: Decodable, Identifiable, Hashable {
    var id: String { userId }
    let userId: String
    let points: Int
    let person: CommunityPerson
    let isMe: Bool
}

/// The `{ok, code, field, ...}` answer every write returns.
nonisolated struct CommunityResult: Decodable {
    let ok: Bool
    let code: String?
    let field: String?
    let id: String?
    let inviteCode: String?
    let groupId: String?
    let liked: Bool?
}

nonisolated enum CommunityError: LocalizedError {
    case server(String)
    var errorDescription: String? { if case .server(let m) = self { m } else { nil } }

    /// Plain words for a server code.
    static func message(_ result: CommunityResult) -> String {
        switch result.code {
        case "PARTY_CLOSED": "This party has ended or isn't open yet."
        case "NOT_FOUND": "That's no longer available."
        case "FULL": "That's full now."
        case "NOT_MEMBER": "Join this group to see it."
        case "OWN_RIDE": "This is your own ride."
        case "OWN_LISTING": "This is your own listing."
        case "CLOSED": "This ride isn't taking requests any more."
        case "BAD_REQUEST":
            switch result.field {
            case "name": "Give it a name."
            case "from": "Add where you're leaving from."
            case "seats": "Pick 1 to 8 seats."
            case "depart_at": "Pick a time before the party ends."
            case "tier": "Add the ticket type."
            case "quantity": "Pick 1 to 10 tickets."
            case "price": "Enter a price up to ₹2,00,000."
            default: "Check what you entered and try again."
            }
        default: "Something went wrong. Try again."
        }
    }

    /// Plain words for a thrown error (the server's message for rate limits and the age check).
    static func describe(_ error: Error) -> String {
        if let e = error as? CommunityError, let m = e.errorDescription { return m }
        let text = String(describing: error)
        if text.contains("RATE_LIMITED") || text.contains("Too many requests") { return "You're going fast. Wait a moment and try again." }
        if text.contains("NOT_ADULT") || text.contains("18 or older") { return "Confirm you're 18 or older to use Community." }
        if (error as? URLError) != nil { return "You're offline. Check your connection and try again." }
        if text.contains("PGRST202") || text.contains("Could not find the function") || text.contains("schema cache") {
            return "Community isn't switched on for this server yet. Update the app or try again later."
        }
        if text.contains("Sign in again") || text.contains("JWT") || text.contains("401") { return "Your session ended. Sign in again." }
        if text.contains("Join this group") || text.contains("NOT_MEMBER") { return "You're not in this group any more." }
        if error is DecodingError { return "Got an unexpected reply. Update the app and try again." }
        return "Couldn't reach Community. Try again."
    }
}

// MARK: - Service

@MainActor
enum CommunityService {
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return d
    }()

    /// Postgres timestamps ("2026-12-13T10:20:30.123456+00:00"), with or without fractions.
    nonisolated static func parseDate(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        // Trim microseconds to milliseconds for older parsers.
        if let dot = text.firstIndex(of: "."), let end = text[dot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
            let fraction = text[text.index(after: dot)..<end].prefix(3)
            if let d = f.date(from: String(text[..<dot]) + "." + fraction + String(text[end...])) { return d }
        }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    private static func client() throws -> SupabaseClient { try SupabaseManager.shared.makeClient() }

    private static func call<T: Decodable>(_ fn: String, _ params: [String: AnyJSON] = [:]) async throws -> T {
        let data = try await client().rpc(fn, params: params).execute().data
        return try decoder.decode(T.self, from: data)
    }

    /// A write: throws a readable error when the server says no.
    @discardableResult
    private static func write(_ fn: String, _ params: [String: AnyJSON]) async throws -> CommunityResult {
        let result: CommunityResult = try await call(fn, params)
        guard result.ok else { throw CommunityError.server(CommunityError.message(result)) }
        return result
    }

    private static func s(_ v: String?) -> AnyJSON { v.map { .string($0) } ?? .null }

    // Interest
    static func social(_ party: String) async throws -> PartySocial { try await call("party_social", ["p_party": .string(party)]) }
    /// Counts for a page of party cards, keyed by party id. Parties hosted from a profile have no server row.
    static func socialList(_ parties: [String]) async throws -> [String: PartyCardSocial] {
        let ids = Array(parties.filter { !$0.hasPrefix("hosted-rave-") }.prefix(100))
        guard !ids.isEmpty else { return [:] }
        let data = try await client().rpc("party_social_list", params: ["p_parties": AnyJSON.array(ids.map { .string($0) })]).execute().data
        // A plain decoder: the keys are party ids, which a snake-case strategy would rewrite.
        return try JSONDecoder().decode([String: PartyCardSocial].self, from: data)
    }
    static func setInterest(_ party: String, _ status: String?) async throws {
        try await write("party_set_interest", ["p_party": .string(party), "p_status": s(status)])
    }

    // Posts
    static func feed(kind: String, party: String? = nil, city: String? = nil, category: PostCategory = .all) async throws -> [CommunityPost] {
        try await call("community_feed", ["p_kind": .string(kind), "p_party": s(party), "p_city": s(city),
                                          "p_category": .string(category.rawValue), "p_before": .null, "p_limit": .integer(40)])
    }
    static func post(id: UUID, kind: PostKind, party: String?, city: String?, category: PostCategory, body: String) async throws {
        try await write("community_post", ["p_id": .string(id.uuidString.lowercased()), "p_kind": .string(kind.rawValue),
                                           "p_party": s(party), "p_city": s(city),
                                           "p_category": .string(category == .all ? "general" : category.rawValue),
                                           "p_body": .string(body)])
    }
    static func deletePost(_ id: String) async throws { try await write("community_delete_post", ["p_id": .string(id)]) }
    static func toggleLike(_ id: String) async throws -> Bool {
        try await write("community_toggle_like", ["p_post": .string(id)]).liked ?? false
    }

    // Groups
    static func createCrew(party: String, name: String, open: Bool) async throws -> CommunityResult {
        try await write("community_create_crew", ["p_party": .string(party), "p_name": .string(name), "p_open": .bool(open)])
    }
    static func join(code: String? = nil, group: String? = nil) async throws -> String {
        try await write("community_join_group", ["p_code": s(code), "p_group": s(group)]).id ?? ""
    }
    static func leave(_ group: String) async throws { try await write("community_leave_group", ["p_group": .string(group)]) }
    static func crews(party: String? = nil, city: String? = nil) async throws -> [CrewSummary] {
        try await call("community_crews", ["p_party": s(party), "p_city": s(city)])
    }
    static func myGroups() async throws -> [MyGroup] { try await call("community_my_groups") }
    static func group(_ id: String) async throws -> GroupDetail {
        struct Answer: Decodable { let ok: Bool; let code: String?; let group: GroupDetail? }
        let answer: Answer = try await call("community_group", ["p_group": .string(id)])
        guard answer.ok, let group = answer.group else {
            throw CommunityError.server(CommunityError.message(CommunityResult(ok: false, code: answer.code, field: nil, id: nil,
                                                                               inviteCode: nil, groupId: nil, liked: nil)))
        }
        return group
    }
    static func messages(_ group: String) async throws -> [GroupMessage] {
        try await call("community_group_messages", ["p_group": .string(group), "p_before": .null])
    }
    static func send(_ group: String, id: UUID, body: String) async throws {
        try await write("community_send", ["p_group": .string(group), "p_id": .string(id.uuidString.lowercased()), "p_body": .string(body)])
    }

    // Rides
    static func rides(party: String? = nil, city: String? = nil, modes: [RideMode]) async throws -> [Ride] {
        try await call("community_rides", ["p_party": s(party), "p_city": s(city),
                                           "p_modes": .array(modes.map { .string($0.rawValue) })])
    }
    static func offerRide(party: String, mode: RideMode, from: String, departAt: Date, seats: Int, costShare: Int, note: String) async throws {
        let iso = ISO8601DateFormatter().string(from: departAt)
        try await write("community_offer_ride", ["p_party": .string(party), "p_mode": .string(mode.rawValue), "p_from": .string(from),
                                                 "p_depart_at": .string(iso), "p_seats": .integer(seats),
                                                 "p_cost_share": .integer(costShare), "p_note": .string(note)])
    }
    static func requestSeat(_ ride: String, note: String? = nil, cancel: Bool = false) async throws {
        try await write("community_request_seat", ["p_ride": .string(ride), "p_note": s(note), "p_cancel": .bool(cancel)])
    }
    static func seatRequests(_ ride: String) async throws -> [SeatRequest] {
        try await call("community_ride_requests", ["p_ride": .string(ride)])
    }
    static func answerSeat(_ ride: String, rider: String, accept: Bool) async throws {
        try await write("community_answer_seat", ["p_ride": .string(ride), "p_rider": .string(rider), "p_accept": .bool(accept)])
    }
    static func setRideOpen(_ ride: String, open: Bool) async throws {
        try await write("community_close_ride", ["p_ride": .string(ride), "p_open": .bool(open)])
    }

    // Tickets
    static func listings(party: String? = nil, city: String? = nil, sort: String) async throws -> [TicketListing] {
        try await call("community_listings", ["p_party": s(party), "p_city": s(city), "p_sort": .string(sort)])
    }
    static func listTicket(party: String, tier: String, quantity: Int, priceEach: Int, note: String) async throws {
        try await write("community_list_ticket", ["p_party": .string(party), "p_tier": .string(tier), "p_quantity": .integer(quantity),
                                                  "p_price_each": .integer(priceEach), "p_note": .string(note)])
    }
    static func setListing(_ id: String, status: String) async throws {
        try await write("community_set_listing", ["p_id": .string(id), "p_status": .string(status)])
    }
    static func contactSeller(_ listing: String) async throws -> String {
        try await write("community_contact_seller", ["p_listing": .string(listing)]).id ?? ""
    }

    // Leaderboard
    static func leaderboard(city: String?) async throws -> [LeaderRow] { try await call("community_leaderboard", ["p_city": s(city)]) }

    // Safety (reuses Partner's report: reports and blocks them everywhere)
    static func report(_ person: String, reason: String) async throws {
        struct Answer: Decodable { let ok: Bool }
        let answer: Answer = try await call("report_partner", ["p_target": .string(person), "p_reason": .string(reason), "p_details": .null])
        guard answer.ok else { throw CommunityError.server("Couldn't send the report. Try again.") }
    }
}

// MARK: - Live updates

/// Listens to Supabase Realtime for changes to some tables and calls `onChange` (coalesced), with a slow
/// poll as a fallback when the socket is down. Row-level security decides which changes reach this person;
/// the screen re-reads through the server functions, so names and blocks are always applied.
@MainActor
final class CommunityLive {
    struct Table {
        let name: String
        var filter: RealtimePostgresFilter? = nil
    }

    private var channel: RealtimeChannelV2?
    private var tasks: [Task<Void, Never>] = []
    private var pending: Task<Void, Never>?

    func start(_ topic: String, tables: [Table], poll: Duration = .seconds(30), onChange: @escaping @MainActor () async -> Void) {
        stop()
        guard let client = try? SupabaseManager.shared.makeClient() else { return }
        let channel = client.channel("community-\(topic)-\(UUID().uuidString.prefix(8))")
        self.channel = channel
        for table in tables {
            let stream: AsyncStream<AnyAction> = if let filter = table.filter {
                channel.postgresChange(AnyAction.self, schema: "public", table: table.name, filter: filter)
            } else {
                channel.postgresChange(AnyAction.self, schema: "public", table: table.name)
            }
            tasks.append(Task { [weak self] in
                for await _ in stream { self?.schedule(onChange) }
            })
        }
        tasks.append(Task { try? await channel.subscribeWithError() })
        tasks.append(Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: poll) } catch { return }
                await onChange()
            }
        })
    }

    private func schedule(_ onChange: @escaping @MainActor () async -> Void) {
        pending?.cancel()
        pending = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            await onChange()
        }
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        pending?.cancel()
        if let channel, let client = try? SupabaseManager.shared.makeClient() {
            Task { await client.removeChannel(channel) }
        }
        channel = nil
    }
}
