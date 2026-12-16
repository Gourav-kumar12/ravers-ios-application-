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
    /// The caller holds an unused party pass (202611260018): they may create one party.
    let hasPartyPass: Bool

    enum CodingKeys: String, CodingKey {
        case ok, role, parties, code
        case hasPartyPass = "has_party_pass"
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        role = try c.decodeIfPresent(String.self, forKey: .role)
        parties = try c.decodeIfPresent([PartyTotals].self, forKey: .parties)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        hasPartyPass = try c.decodeIfPresent(Bool.self, forKey: .hasPartyPass) ?? false
    }
}

/// One one-time party pass (`party_passes_list()`, super admins only).
struct PartyPassRow: Decodable, Identifiable, Hashable {
    enum State { case unused, used, revoked }
    let id: String
    let userId: String
    let email: String?
    let name: String?
    let revokedAt: String?
    let usedAt: String?
    let usedParty: String?
    let usedPartyName: String?

    var state: State { usedAt != nil ? .used : (revokedAt != nil ? .revoked : .unused) }
    var label: String {
        if let n = name?.trimmingCharacters(in: .whitespaces), !n.isEmpty { return n }
        if let e = email, !e.isEmpty { return e }
        return "Deleted account"
    }

    enum CodingKeys: String, CodingKey {
        case id, email, name
        case userId = "user_id", revokedAt = "revoked_at", usedAt = "used_at"
        case usedParty = "used_party", usedPartyName = "used_party_name"
    }
}

private struct PartyPassList: Decodable {
    let ok: Bool
    let passes: [PartyPassRow]?
    let code: String?
}

struct PartyTotals: Decodable, Identifiable, Hashable {
    let eid: Int
    let eventRef: String
    let name: String
    let startsAt: String?
    let status: String
    let total: Int
    /// People checked in at the door so far; people on paid passes (202611260022).
    let admitted: Int
    let expected: Int
    let admins: [AdminTotal]
    var id: Int { eid }

    enum CodingKeys: String, CodingKey {
        case eid, name, status, total, admins, admitted, expected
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
        admitted = try c.decodeIfPresent(Int.self, forKey: .admitted) ?? 0
        expected = try c.decodeIfPresent(Int.self, forKey: .expected) ?? 0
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
    /// People this admin let in at the door, and passes they scanned.
    let checkedIn: Int
    let checkIns: Int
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
        case checkedIn = "checked_in", checkIns = "check_ins"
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
        checkedIn = try c.decodeIfPresent(Int.self, forKey: .checkedIn) ?? 0
        checkIns = try c.decodeIfPresent(Int.self, forKey: .checkIns) ?? 0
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
    /// The server allows at most this many payment receivers (team admins) per party.
    static let maxReceivers = 4

    var parties: [PartyTotals] { overview?.parties ?? [] }
    /// Super admins, and party admins for their own party's team (the server checks the party).
    var canManageAdmins: Bool { role.isOrganizer }
    var hasPartyPass: Bool { overview?.hasPartyPass ?? false }
    /// "Create party": super admins always, organizers while they hold an unused pass.
    var canCreateParty: Bool { role == .superAdmin || hasPartyPass }
    private(set) var passes: [PartyPassRow] = []
    private(set) var passesError: String?

    /// The party pages the caller may edit: all of them for a super admin, else the parties they are admin of.
    func editablePages(_ pages: [PartyPage]) -> [PartyPage] {
        if role == .superAdmin { return pages }
        let mine = Set(parties.map(\.eventRef))
        return pages.filter { mine.contains($0.id) }
    }
    var userID: String?

    /// `wallet_role()`: decides whether Profile shows the Organizer row.
    /// The last role is saved per account (it rarely changes), so the Organizer row shows at once on launch.
    private static func roleKey(_ userID: String) -> String { "ravers.walletRole.\(userID)" }

    func refreshRole() async {
        do {
            let client = try SupabaseManager.shared.makeClient()
            let id = try await client.auth.session.user.id.uuidString.lowercased()
            if userID != id, let saved = UserDefaults.standard.string(forKey: Self.roleKey(id)) {
                role = WalletRole(rawValue: saved) ?? .user
            }
            userID = id
            let raw: String = try await client.rpc("wallet_role").execute().value
            role = WalletRole(rawValue: raw) ?? .user
            UserDefaults.standard.set(role.rawValue, forKey: Self.roleKey(id))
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
            case "NOT_ADMIN": return "Only this party's admins can change its payment receivers."
            case "BAD_REQUEST": return "Check the email and try again."
            case "TOO_MANY_RECEIVERS": return "A party can have up to \(Self.maxReceivers) payment receivers. Remove one before adding another."
            default: return OrganizerMessages.forCode(r.code)
            }
        } catch {
            return "Couldn't save. Check your connection and try again."
        }
    }

    /// `party_passes_list()` (super admins only).
    func refreshPasses() async {
        do {
            let r: PartyPassList = try await SupabaseManager.shared.makeClient().rpc("party_passes_list").execute().value
            if r.ok { passes = r.passes ?? []; passesError = nil } else { passesError = Self.passMessage(r.code) }
        } catch {
            passesError = "Couldn't load. Check your connection and try again."
        }
    }

    /// Gives (`enabled`) or takes back the one-time party pass of the account with `email`. Nil when done.
    func setPass(email: String, enabled: Bool) async -> String? {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return "Enter an email." }
        struct Params: Encodable { let p_email: String; let p_enabled: Bool }
        do {
            let r: RPCReply = try await SupabaseManager.shared.makeClient()
                .rpc("party_pass_set", params: Params(p_email: address, p_enabled: enabled)).execute().value
            if r.ok { await refreshPasses(); return nil }
            return Self.passMessage(r.code)
        } catch {
            return "Couldn't save. Check your connection and try again."
        }
    }

    private static func passMessage(_ code: String?) -> String {
        switch code {
        case "NOT_ADMIN": "Only RAVERS.IN super admins can give party passes."
        case "BAD_REQUEST": "Check the email. Super admins don't need a pass."
        default: OrganizerMessages.forCode(code)
        }
    }
}
