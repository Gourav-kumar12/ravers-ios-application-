//
//  HostPartyService.swift
//  Raverse-ios
//
//  "Host a Party" requests: an organizer sends their party's details, a super admin approves (which creates a
//  DRAFT party for the existing party editor) or rejects with a note. Publishing from the editor flips the request
//  to `published` and makes the organizer a team admin of the party. Server functions:
//  host_party_request_submit, host_party_requests_mine, host_party_requests_list, host_party_request_review,
//  host_party_organizer_totals. Photos go to the private `host-party-requests` bucket at `<uid>/<uuid>.jpg`.
//

import Foundation
import Supabase
import UIKit

// MARK: - Limits (mirror the server's checks)

enum HostPartyLimits {
    static let nameRange = 2...80
    static let descriptionMax = 2000
    /// The server takes 300 on submit, but a party address over 200 fails publish, so the form stops at 200.
    static let addressMax = 200
    static let reviewNoteMax = 1000
    static let venueMax = 120
    static let cityMax = 60
    static let hostNameMax = 80
    static let tierNameMax = 40
    static let extraInfoMax = 1000
    static let priceRange = 0...200_000
    static let quantityRange = 1...10_000
    static let phoneLength = 6...20
    static let maxImages = 6
    static let tierCount = 1...6
    static let categories = ["House", "Techno", "Bollywood", "Hip-Hop", "EDM", "Other"]
    static let bucket = "host-party-requests"
}

// MARK: - Models

/// Reads a JSON number that may arrive as an integer, a decimal (`numeric`) or a numeric string.
private func flexibleInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
    if let i = try? c.decode(Int.self, forKey: key) { return i }
    if let d = try? c.decode(Double.self, forKey: key) { return Int(d.rounded()) }
    if let s = try? c.decode(String.self, forKey: key), let d = Double(s) { return Int(d.rounded()) }
    return nil
}

/// Postgres timestamps, with or without (micro)seconds fractions.
private func flexibleDate<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Date? {
    (try? c.decodeIfPresent(String.self, forKey: key)).flatMap { $0 }.flatMap { CommunityService.parseDate($0) }
}

/// Decodes an array, skipping elements that don't decode so one bad row never blanks a list.
private struct Lossy<T: Decodable>: Decodable {
    let items: [T]
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            if let item = try? c.decode(T.self) { out.append(item) } else { _ = try? c.decode(AnyJSON.self) }
        }
        items = out
    }
}

struct HostPartyTier: Codable, Hashable {
    var name: String
    var price: Int
    var quantity: Int

    init(name: String, price: Int, quantity: Int) { self.name = name; self.price = price; self.quantity = quantity }

    enum CodingKeys: String, CodingKey { case name, price, quantity }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        price = flexibleInt(c, .price) ?? 0
        quantity = flexibleInt(c, .quantity) ?? 0
    }
}

enum HostPartyStatus: String, CaseIterable, Hashable {
    case pending, approved, rejected, published

    var label: String {
        switch self { case .pending: "Pending"; case .approved: "Approved"; case .rejected: "Rejected"; case .published: "Published" }
    }
}

struct HostPartyRequest: Decodable, Identifiable, Hashable {
    let id: String
    let userID: String
    let hostName: String
    let email: String
    let phone: String
    let partyName: String
    let description: String
    let category: String
    let city: String
    let venue: String
    let address: String
    let startsAt: Date?
    let endsAt: Date?
    let imagePaths: [String]
    let tiers: [HostPartyTier]
    let extraInfo: String
    /// The raw status; `status` maps it (unknown values read as pending).
    let statusRaw: String
    let reviewNote: String?
    let partyID: String?
    let createdAt: Date?
    /// List replies only (super admin): the organizer's profile name and the linked party's status.
    let organizerDisplayName: String?
    let partyStatus: String?

    var status: HostPartyStatus { HostPartyStatus(rawValue: statusRaw) ?? .pending }
    /// The organizer as a super admin should read it.
    var organizerLabel: String {
        for n in [organizerDisplayName, hostName] {
            if let t = n?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return email.isEmpty ? "Organizer" : email
    }
    var ticketCount: Int { tiers.reduce(0) { $0 + $1.quantity } }

    enum CodingKeys: String, CodingKey {
        case id, email, phone, description, category, city, venue, address, tiers, status
        case userID = "user_id", hostName = "host_name", partyName = "party_name"
        case startsAt = "starts_at", endsAt = "ends_at", imagePaths = "image_paths", extraInfo = "extra_info"
        case reviewNote = "review_note", partyID = "party_id", createdAt = "created_at"
        case organizerDisplayName = "organizer_display_name", partyStatus = "party_status"
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func s(_ k: CodingKeys) -> String { ((try? c.decodeIfPresent(String.self, forKey: k)) ?? nil) ?? "" }
        func o(_ k: CodingKeys) -> String? {
            guard let v = (try? c.decodeIfPresent(String.self, forKey: k)) ?? nil, !v.isEmpty else { return nil }
            return v
        }
        id = try c.decode(String.self, forKey: .id).lowercased()
        userID = s(.userID).lowercased()
        hostName = s(.hostName)
        email = s(.email)
        phone = s(.phone)
        partyName = s(.partyName)
        description = s(.description)
        category = s(.category)
        city = s(.city)
        venue = s(.venue)
        address = s(.address)
        startsAt = flexibleDate(c, .startsAt)
        endsAt = flexibleDate(c, .endsAt)
        imagePaths = ((try? c.decodeIfPresent([String].self, forKey: .imagePaths)) ?? nil) ?? []
        tiers = ((try? c.decodeIfPresent(Lossy<HostPartyTier>.self, forKey: .tiers)) ?? nil)?.items ?? []
        extraInfo = s(.extraInfo)
        statusRaw = s(.status).lowercased()
        reviewNote = o(.reviewNote)
        // party_id may be text or a number depending on the server; keep it as text.
        if let text = o(.partyID) { partyID = text }
        else if let n = flexibleInt(c, .partyID) { partyID = String(n) }
        else { partyID = nil }
        createdAt = flexibleDate(c, .createdAt)
        organizerDisplayName = o(.organizerDisplayName)
        partyStatus = o(.partyStatus)
    }
}

/// `host_party_organizer_totals()`: per organizer, their parties' sales and who received the money.
struct HostOrganizerTotals: Decodable, Identifiable, Hashable {
    struct Receiver: Decodable, Identifiable, Hashable {
        let userID: String?
        let email: String
        let name: String
        let total: Int
        let receipts: Int
        /// The organizer who hosted the party (doesn't count toward the 4 receivers).
        let isOrganizer: Bool
        var id: String { userID ?? (email.isEmpty ? name : email) }
        var label: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? (email.isEmpty ? "Deleted account" : email) : name }

        enum CodingKeys: String, CodingKey { case email, name, total, receipts; case userID = "user_id", isOrganizer = "is_organizer" }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            userID = ((try? c.decodeIfPresent(String.self, forKey: .userID)) ?? nil)?.lowercased()
            email = ((try? c.decodeIfPresent(String.self, forKey: .email)) ?? nil) ?? ""
            name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? ""
            total = flexibleInt(c, .total) ?? 0
            receipts = flexibleInt(c, .receipts) ?? 0
            isOrganizer = ((try? c.decodeIfPresent(Bool.self, forKey: .isOrganizer)) ?? nil) ?? false
        }
    }

    struct Party: Decodable, Identifiable, Hashable {
        let partyID: String
        let name: String
        /// The party's status (draft / published / cancelled), when sent.
        let status: String?
        let startsAt: Date?
        let ticketsSold: Int
        let bookings: Int
        let ticketRevenue: Int
        let tokenCollected: Int
        let receivers: [Receiver]
        var id: String { partyID }

        enum CodingKeys: String, CodingKey {
            case name, bookings, receivers, status
            case partyID = "party_id", startsAt = "starts_at", ticketsSold = "tickets_sold"
            case ticketRevenue = "ticket_revenue", tokenCollected = "token_collected"
        }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            if let text = try? c.decode(String.self, forKey: .partyID) { partyID = text }
            else { partyID = flexibleInt(c, .partyID).map(String.init) ?? UUID().uuidString }
            name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? partyID
            status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? nil
            startsAt = flexibleDate(c, .startsAt)
            ticketsSold = flexibleInt(c, .ticketsSold) ?? 0
            bookings = flexibleInt(c, .bookings) ?? 0
            ticketRevenue = flexibleInt(c, .ticketRevenue) ?? 0
            tokenCollected = flexibleInt(c, .tokenCollected) ?? 0
            receivers = ((try? c.decodeIfPresent(Lossy<Receiver>.self, forKey: .receivers)) ?? nil)?.items ?? []
        }
    }

    let userID: String
    let name: String
    let email: String
    let parties: [Party]
    var id: String { userID }
    var label: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? (email.isEmpty ? "Organizer" : email) : name }
    var ticketRevenue: Int { parties.reduce(0) { $0 + $1.ticketRevenue } }
    var tokenCollected: Int { parties.reduce(0) { $0 + $1.tokenCollected } }
    var ticketsSold: Int { parties.reduce(0) { $0 + $1.ticketsSold } }

    enum CodingKeys: String, CodingKey { case name, email, parties; case userID = "user_id" }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        userID = ((try? c.decodeIfPresent(String.self, forKey: .userID)) ?? nil) ?? UUID().uuidString
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? ""
        email = ((try? c.decodeIfPresent(String.self, forKey: .email)) ?? nil) ?? ""
        parties = ((try? c.decodeIfPresent(Lossy<Party>.self, forKey: .parties)) ?? nil)?.items ?? []
    }
}

/// Every `{ok, code?, ...}` reply of these functions.
struct HostPartyReply: Decodable {
    let ok: Bool
    let code: String?
    let field: String?
    let id: String?
    let partyID: String?
    let requests: [HostPartyRequest]
    let organizers: [HostOrganizerTotals]

    enum CodingKeys: String, CodingKey { case ok, code, field, id, requests, organizers; case partyID = "party_id" }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        code = (try? c.decodeIfPresent(String.self, forKey: .code)) ?? nil
        field = (try? c.decodeIfPresent(String.self, forKey: .field)) ?? nil
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? nil
        if let text = (try? c.decodeIfPresent(String.self, forKey: .partyID)) ?? nil { partyID = text }
        else { partyID = flexibleInt(c, .partyID).map(String.init) }
        requests = ((try? c.decodeIfPresent(Lossy<HostPartyRequest>.self, forKey: .requests)) ?? nil)?.items ?? []
        organizers = ((try? c.decodeIfPresent(Lossy<HostOrganizerTotals>.self, forKey: .organizers)) ?? nil)?.items ?? []
    }

    static func decode(_ data: Data) throws -> HostPartyReply { try JSONDecoder().decode(HostPartyReply.self, from: data) }
}

// MARK: - Draft (the form)

/// What the Host a Party form sends. `problems` mirrors the server's limits so most mistakes show before sending.
struct HostPartyDraft: Equatable {
    struct Tier: Equatable, Identifiable {
        var id = UUID()
        var name = ""
        var price = ""
        var quantity = ""
    }

    var hostName = ""
    var email = ""
    var phone = ""
    var partyName = ""
    var description = ""
    var category = ""
    var city = ""
    var venue = ""
    var address = ""
    var day = Calendar.current.startOfDay(for: .now.addingTimeInterval(7 * 86_400))
    var startTime = Calendar.current.date(bySettingHour: 21, minute: 0, second: 0, of: .now) ?? .now
    var endTime = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: .now) ?? .now
    var tiers: [Tier] = [Tier(name: "General Admission")]
    var extraInfo = ""

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `day` at the clock time of `time`.
    private static func combine(_ day: Date, _ time: Date, calendar: Calendar) -> Date {
        let t = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: day) ?? day
    }

    func startsAt(calendar: Calendar = .current) -> Date { Self.combine(day, startTime, calendar: calendar) }

    /// The end on the party's day; an end at or before the start runs past midnight into the next day.
    func endsAt(calendar: Calendar = .current) -> Date {
        let start = startsAt(calendar: calendar)
        var end = Self.combine(day, endTime, calendar: calendar)
        if end <= start { end = calendar.date(byAdding: .day, value: 1, to: end) ?? end.addingTimeInterval(86_400) }
        return end
    }

    var endsNextDay: Bool { !Calendar.current.isDate(endsAt(), inSameDayAs: startsAt()) }

    static func validEmail(_ s: String) -> Bool {
        // The server's own check.
        s.range(of: #"^[^@\s]+@[^@\s]+$"#, options: .regularExpression) != nil
    }

    func problems(imageCount: Int, now: Date = .now) -> [String] {
        var out: [String] = []
        let name = Self.trim(partyName).count
        if !HostPartyLimits.nameRange.contains(name) { out.append("Party name: 2–80 characters.") }
        if description.count > HostPartyLimits.descriptionMax { out.append("Description: 2,000 characters or fewer.") }
        if !HostPartyLimits.categories.contains(category) { out.append("Pick a category.") }
        let city = Self.trim(city).count
        if city < 2 || city > HostPartyLimits.cityMax { out.append("City: 2–60 characters.") }
        let venue = Self.trim(venue).count
        if venue < 2 || venue > HostPartyLimits.venueMax { out.append("Venue name: 2–120 characters.") }
        let address = Self.trim(address).count
        if address < 5 { out.append("Add the full venue address.") }
        if address > HostPartyLimits.addressMax { out.append("Address: 200 characters or fewer.") }
        if startsAt() <= now { out.append("Pick a date and start time in the future.") }
        if imageCount > HostPartyLimits.maxImages { out.append("Up to 6 photos.") }
        if !HostPartyLimits.tierCount.contains(tiers.count) { out.append("Add 1–6 ticket categories.") }
        for (i, t) in tiers.enumerated() {
            let n = Self.trim(t.name).count
            if n < 1 || n > HostPartyLimits.tierNameMax { out.append("Ticket \(i + 1): add a name (up to 40 characters).") }
            if let p = Int(t.price), HostPartyLimits.priceRange.contains(p) {} else { out.append("Ticket \(i + 1): price ₹0–₹2,00,000.") }
            if let q = Int(t.quantity), HostPartyLimits.quantityRange.contains(q) {} else { out.append("Ticket \(i + 1): quantity 1–10,000.") }
        }
        if Self.trim(hostName).count > HostPartyLimits.hostNameMax { out.append("Your name: 80 characters or fewer.") }
        if !Self.validEmail(Self.trim(email)) { out.append("Enter a valid contact email.") }
        if !HostPartyLimits.phoneLength.contains(Self.trim(phone).count) || Self.trim(phone).filter(\.isNumber).count < 6 {
            out.append("Contact number: 6–20 characters.")
        }
        if extraInfo.count > HostPartyLimits.extraInfoMax { out.append("Additional info: 1,000 characters or fewer.") }
        return out
    }

    /// The `p_request` object.
    func payload(imagePaths: [String]) -> [String: AnyJSON] {
        let iso = ISO8601DateFormatter()
        return [
            "host_name": .string(Self.trim(hostName)),
            "email": .string(Self.trim(email)),
            "phone": .string(Self.trim(phone)),
            "party_name": .string(Self.trim(partyName)),
            "description": .string(Self.trim(description)),
            "category": .string(category),
            "city": .string(Self.trim(city)),
            "venue": .string(Self.trim(venue)),
            "address": .string(Self.trim(address)),
            "starts_at": .string(iso.string(from: startsAt())),
            "ends_at": .string(iso.string(from: endsAt())),
            "image_paths": .array(imagePaths.map { .string($0) }),
            "tiers": .array(tiers.map {
                .object(["name": .string(Self.trim($0.name)), "price": .integer(Int($0.price) ?? 0),
                         "quantity": .integer(Int($0.quantity) ?? 0)])
            }),
            "extra_info": .string(Self.trim(extraInfo)),
        ]
    }
}

// MARK: - Errors

enum HostPartyError: LocalizedError, Equatable {
    case server(code: String?, field: String?)
    case rateLimited
    case network
    case upload

    var errorDescription: String? {
        switch self {
        case .rateLimited: "You've sent 5 requests today. Try again tomorrow."
        case .network: "Couldn't reach RAVERS.IN. Check your connection and try again."
        case .upload: "Couldn't upload your photos. Check your connection and try again."
        case let .server(code, field): Self.message(code: code, field: field)
        }
    }

    static func message(code: String?, field: String?) -> String {
        switch code {
        case "NOT_ADMIN": return "Only RAVERS.IN super admins can do this."
        case "NOT_FOUND": return "This request no longer exists. Refresh the list."
        case "ALREADY_REVIEWED": return "Someone already reviewed this request. Refresh the list."
        case "NOT_AUTHENTICATED": return "Sign in again to continue."
        case "RATE_LIMITED", "TOO_MANY_REQUESTS": return HostPartyError.rateLimited.errorDescription ?? ""
        case "TOO_MANY_RECEIVERS": return "A party can have up to 4 payment receivers. Remove one first."
        case "BAD_REQUEST":
            guard let field else { return "Check the party details and try again." }
            return "Check \(fieldLabel(field))."
        default: return "Something went wrong. Please try again."
        }
    }

    static func fieldLabel(_ field: String) -> String {
        let base = field.split(separator: ".").first.map(String.init) ?? field
        switch base {
        case "party_name": return "the party name (2–80 characters)"
        case "description": return "the description (up to 2,000 characters)"
        case "category": return "the category"
        case "city": return "the city"
        case "venue": return "the venue name"
        case "address": return "the venue address (up to 200 characters)"
        case "starts_at": return "the date and start time (it must be in the future)"
        case "ends_at": return "the end time"
        case "image_paths", "images": return "the photos (up to 6)"
        case "tiers": return "the ticket categories (1–6, price ₹0–₹2,00,000, quantity 1–10,000)"
        case "email": return "the contact email"
        case "phone": return "the contact number (6–20 characters)"
        case "host_name": return "your name"
        case "extra_info": return "the additional info"
        case "p_note", "note": return "the reason (up to 1,000 characters)"
        case "request": return "the party details"
        case "status": return "the status filter"
        default: return field.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// Thrown errors from the SDK: a Postgres rate-limit exception reads as rate limited, everything else as network.
    static func from(_ error: Error) -> HostPartyError {
        if let e = error as? HostPartyError { return e }
        // The 6th request in 24 hours raises SQLSTATE 54000 with hint RATE_LIMITED.
        let text = String(describing: error).lowercased()
        if text.contains("rate_limited") || text.contains("54000") || (text.contains("rate") && text.contains("limit")) {
            return .rateLimited
        }
        return .network
    }
}

// MARK: - Service

@MainActor
enum HostPartyService {
    private static func client() throws -> SupabaseClient { try SupabaseManager.shared.makeClient() }

    private static func call(_ fn: String, _ params: [String: AnyJSON] = [:]) async throws -> HostPartyReply {
        do {
            let data = try await client().rpc(fn, params: params).execute().data
            return try HostPartyReply.decode(data)
        } catch {
            throw HostPartyError.from(error)
        }
    }

    private static func checked(_ reply: HostPartyReply) throws -> HostPartyReply {
        guard reply.ok else { throw HostPartyError.server(code: reply.code, field: reply.field) }
        return reply
    }

    /// The signed-in user's id, lowercased (the storage folder and the Realtime filter).
    static func currentUserID() async -> String? {
        try? await client().auth.session.user.id.uuidString.lowercased()
    }

    static func currentEmail() async -> String? {
        try? await client().auth.session.user.email
    }

    static func mine() async throws -> [HostPartyRequest] {
        try checked(await call("host_party_requests_mine")).requests
    }

    /// Super admins. `status` nil = every request.
    static func list(status: HostPartyStatus?) async throws -> [HostPartyRequest] {
        try checked(await call("host_party_requests_list", ["p_status": status.map { .string($0.rawValue) } ?? .null])).requests
    }

    /// Returns the new request's id.
    @discardableResult
    static func submit(_ draft: HostPartyDraft, imagePaths: [String]) async throws -> String {
        let reply = try checked(await call("host_party_request_submit", ["p_request": .object(draft.payload(imagePaths: imagePaths))]))
        return reply.id ?? ""
    }

    /// Approve returns the new draft party's id; reject returns nil.
    static func review(id: String, approve: Bool, note: String?) async throws -> String? {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply = try checked(await call("host_party_request_review", [
            "p_id": .string(id), "p_approve": .bool(approve),
            "p_note": trimmed.map { $0.isEmpty ? .null : .string($0) } ?? .null,
        ]))
        return reply.partyID
    }

    static func organizerTotals() async throws -> [HostOrganizerTotals] {
        try checked(await call("host_party_organizer_totals")).organizers
    }

    /// The organizer who hosted party `partyID` (lowercased user id), when it came from a Host a Party request.
    /// They don't count toward a party's 4 payment receivers. Super admins read it from the totals; anyone else
    /// is the organizer when one of their own published requests links to this party.
    static func organizerID(forParty partyID: String, me: String?, superAdmin: Bool) async -> String? {
        if superAdmin {
            guard let all = try? await organizerTotals(),
                  let owner = all.first(where: { $0.parties.contains { $0.partyID == partyID } }) else { return nil }
            let flagged = owner.parties.first { $0.partyID == partyID }?.receivers.first { $0.isOrganizer }?.userID
            return flagged ?? owner.userID.lowercased()
        }
        guard let me, let mine = try? await mine(), mine.contains(where: { $0.partyID == partyID }) else { return nil }
        return me.lowercased()
    }

    // MARK: Photos

    /// Uploads one JPEG to `<uid>/<uuid>.jpg` and returns the path.
    static func uploadImage(_ jpeg: Data, userID: String) async throws -> String {
        let path = "\(userID.lowercased())/\(UUID().uuidString.lowercased()).jpg"
        do {
            try await client().storage.from(HostPartyLimits.bucket)
                .upload(path, data: jpeg, options: FileOptions(contentType: "image/jpeg", upsert: false))
        } catch {
            throw HostPartyError.upload
        }
        return path
    }

    /// Best effort: removes photos that were uploaded but never sent.
    static func removeImages(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        _ = try? await client().storage.from(HostPartyLimits.bucket).remove(paths: paths)
    }

    private static var signed: [String: (url: URL, at: Date)] = [:]

    /// A signed URL (1 hour) for a photo in the private bucket, reused for 50 minutes.
    static func signedURL(_ path: String) async -> URL? {
        if let hit = signed[path], Date().timeIntervalSince(hit.at) < 3000 { return hit.url }
        guard let url = try? await client().storage.from(HostPartyLimits.bucket).createSignedURL(path: path, expiresIn: 3600) else {
            return nil
        }
        signed[path] = (url, Date())
        return url
    }

    /// JPEG at quality 0.8 with the long side at most 2000 px. Runs off the main thread.
    nonisolated static func compress(_ data: Data, maxSide: CGFloat = 2000, quality: CGFloat = 0.8) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let ratio = min(1, maxSide / max(pixels.width, pixels.height))
        let size = CGSize(width: (pixels.width * ratio).rounded(), height: (pixels.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}
