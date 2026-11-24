import Foundation
import Observation
import Supabase

// Organizer data for admins and super admins (shared with Android): `wallet_role()`, `organizer_overview()`,
// `party_admin_set()`, and the party editor RPCs `party_save()` / `party_set_status()`. The server decides who
// sees and changes what; the app only shows or hides screens.

enum WalletRole: String {
    case user, admin, superAdmin = "super_admin"
    var isOrganizer: Bool { self != .user }
}

struct OrganizerOverview: Decodable {
    let ok: Bool
    let role: String?
    let parties: [PartyTotals]?
    let code: String?
}

struct PartyTotals: Decodable, Identifiable, Hashable {
    let eid: Int
    let eventRef: String
    let name: String
    let startsAt: String?
    let status: String
    let total: Int
    let admins: [AdminTotal]
    var id: Int { eid }

    enum CodingKeys: String, CodingKey {
        case eid, name, status, total, admins
        case eventRef = "event_ref", startsAt = "starts_at"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        eid = try c.decode(Int.self, forKey: .eid)
        eventRef = try c.decode(String.self, forKey: .eventRef)
        name = try c.decode(String.self, forKey: .name)
        startsAt = try c.decodeIfPresent(String.self, forKey: .startsAt)
        status = try c.decode(String.self, forKey: .status)
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        admins = try c.decodeIfPresent([AdminTotal].self, forKey: .admins) ?? []
    }
}

struct AdminTotal: Decodable, Identifiable, Hashable {
    let userId: String
    let email: String?
    let name: String?
    let total: Int
    let receipts: Int
    let lastAt: String?
    let isPartyAdmin: Bool
    var id: String { userId }

    /// The admin's name, else their email, else "Deleted account".
    var label: String {
        if let n = name?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
        if let e = email, !e.isEmpty { return e }
        return "Deleted account"
    }

    enum CodingKeys: String, CodingKey {
        case email, name, total, receipts
        case userId = "user_id", lastAt = "last_at", isPartyAdmin = "is_party_admin"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        userId = try c.decode(String.self, forKey: .userId)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        receipts = try c.decodeIfPresent(Int.self, forKey: .receipts) ?? 0
        lastAt = try c.decodeIfPresent(String.self, forKey: .lastAt)
        isPartyAdmin = try c.decodeIfPresent(Bool.self, forKey: .isPartyAdmin) ?? false
    }
}

/// A `{ok, code?, ...}` reply.
struct RPCReply: Decodable {
    let ok: Bool
    let code: String?
    let field: String?
    let index: Int?
    let id: String?
    let status: String?
}

enum OrganizerMessages {
    static func forCode(_ code: String?) -> String {
        switch code {
        case "NO_SUCH_USER": "No RAVERS account uses that email yet. Ask them to sign up first."
        case "NOT_ADMIN": "Only RAVERS.IN organizers can see this."
        case "NOT_FOUND": "That party wasn't found."
        case "BAD_REQUEST": "Check the details and try again."
        default: "Something went wrong. Please try again."
        }
    }
}

@MainActor
@Observable
final class OrganizerStore {
    private(set) var role: WalletRole = .user
    private(set) var overview: OrganizerOverview?
    private(set) var error: String?
    private(set) var isLoading = false

    var parties: [PartyTotals] { overview?.parties ?? [] }
    var canManageAdmins: Bool { role == .superAdmin }
    var userID: String?

    /// `wallet_role()`: decides whether Profile shows the Organizer row.
    func refreshRole() async {
        do {
            let client = try SupabaseManager.shared.makeClient()
            userID = try await client.auth.session.user.id.uuidString.lowercased()
            let raw: String = try await client.rpc("wallet_role").execute().value
            role = WalletRole(rawValue: raw) ?? .user
        } catch {
            // Keep the last known role; organizer RPCs re-check on the server anyway.
        }
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let r: OrganizerOverview = try await SupabaseManager.shared.makeClient().rpc("organizer_overview").execute().value
            if r.ok {
                overview = r
                if let raw = r.role, let parsed = WalletRole(rawValue: raw) { role = parsed }
                error = nil
            } else {
                overview = nil
                error = OrganizerMessages.forCode(r.code)
            }
        } catch {
            self.error = "Couldn't load. Check your connection and try again."
        }
    }

    /// Adds or removes the account with `email` as an admin of party `eid`. Nil when done, else a message.
    func setAdmin(eid: Int, email: String, add: Bool) async -> String? {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return "Enter an email." }
        struct Params: Encodable { let p_eid: Int; let p_email: String; let p_add: Bool }
        do {
            let r: RPCReply = try await SupabaseManager.shared.makeClient()
                .rpc("party_admin_set", params: Params(p_eid: eid, p_email: address, p_add: add)).execute().value
            if r.ok { await refresh(); return nil }
            switch r.code {
            case "NOT_ADMIN": return "Only RAVERS.IN super admins can change a party's admins."
            case "BAD_REQUEST": return "Check the email and try again."
            default: return OrganizerMessages.forCode(r.code)
            }
        } catch {
            return "Couldn't save. Check your connection and try again."
        }
    }
}
