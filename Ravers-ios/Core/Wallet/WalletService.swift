import Foundation
import Supabase

// The `wallet` Edge Function and wallet RPCs, the same calls Android makes (services/WalletService.kt).

struct WalletFlags: Decodable {
    var walletEnabled = false
    var isAdmin = false
    /// How many parties this user works at as bar staff (their till is under Profile).
    var staffCount = 0
    enum CodingKeys: String, CodingKey { case walletEnabled = "wallet_enabled", isAdmin = "is_admin", staff }
    private struct Staff: Decodable {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        walletEnabled = try c.decodeIfPresent(Bool.self, forKey: .walletEnabled) ?? false
        isAdmin = try c.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        staffCount = (try? c.decodeIfPresent([Staff].self, forKey: .staff))??.count ?? 0
    }
    init() {}
}

struct WalletSnapshot: Codable {
    struct Lot: Codable, Identifiable { let id: String; let amount: Int; let remaining: Int; let expires_at: String }
    struct Expiry: Codable { let amount: Int; let expires_at: String }
    struct HistoryItem: Codable, Identifiable, Hashable {
        let type: String
        let id: String
        let eid: Int?
        let amount: Int
        let at: String
        let vendor_name: String?
        let label: String?
        let kid: Int64?
        let ctr: Int64?
        var isQrCharge: Bool { type == "payment" || type == "admin_receipt" }
    }
    var wallet_id: String?
    var status: String?
    var balance: Int?
    var lots: [Lot]?
    var next_expiry: Expiry?
    var history: [HistoryItem]?
    var server_time_ms: Int64?
    var qr_max_age_s: Int?
    var isFrozen: Bool { status == "frozen" }
}

struct KeyRegistration: Decodable { let kid: Int64; let wallet_id: String; let server_time_ms: Int64? }

struct AdminReceiveResult: Decodable {
    let ok: Bool?
    let status: String?
    let receipt_id: String?
    let amount: Int?
    let replay: Bool?
    let code: String?
    let message: String?
}

/// Thrown for a `{ok:false, code, message}` reply or an HTTP error.
struct WalletAPIError: LocalizedError {
    let code: String?
    let message: String
    let status: Int
    var errorDescription: String? { message }
}

@MainActor
enum WalletAPI {
    private struct Envelope: Decodable { let code: String?; let message: String? }

    /// Calls `functions/v1/wallet<path>` as the signed-in user.
    static func call<T: Decodable>(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> T {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        guard AuthService.isVerifiedEmailUser(session.user),
              let root = URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? ""), root.scheme == "https",
              let url = URL(string: root.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/functions/v1/wallet" + path) else {
            throw WalletAPIError(code: "UNAUTHENTICATED", message: "Sign in again.", status: 401)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String ?? "", forHTTPHeaderField: "apikey")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? JSONDecoder().decode(Envelope.self, from: data)
            throw WalletAPIError(code: e?.code, message: WalletMessages.forCode(e?.code, e?.message), status: status)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func flags() async throws -> WalletFlags {
        try await SupabaseManager.shared.makeClient().rpc("get_wallet_flags").execute().value
    }

    /// `public.spend_tokens_for_order(p_order)` / `spend_tokens_for_ticket(p_ticket)`: pays a pending order or
    /// pass with tokens. Returns nil when paid, else the message.
    static func spendTokens(order: String? = nil, ticket: String? = nil) async -> String? {
        struct Reply: Decodable { let ok: Bool; let code: String? }
        do {
            let client = try SupabaseManager.shared.makeClient()
            let r: Reply = if let order {
                try await client.rpc("spend_tokens_for_order", params: ["p_order": order]).execute().value
            } else {
                try await client.rpc("spend_tokens_for_ticket", params: ["p_ticket": ticket ?? ""]).execute().value
            }
            return r.ok ? nil : WalletMessages.forCode(r.code, nil)
        } catch {
            return "Couldn't pay with tokens. Check your connection and try again."
        }
    }
}

enum WalletMessages {
    static func forCode(_ code: String?, _ message: String?) -> String {
        switch code {
        case "INSUFFICIENT_FUNDS", "INSUFFICIENT_BALANCE": "Not enough tokens. Load more and try again."
        case "WALLET_FROZEN": "This wallet is frozen. Contact support."
        case "WALLET_DISABLED": "Rave Tokens aren't available on your account yet."
        case "TOKEN_LOADS_OFF": "Loading tokens is paused right now."
        case "TOPUP_INVALID": "Load between ₹100 and ₹10,000."
        case "PHONE_REQUIRED": "Add your phone number to load tokens."
        case "EXPIRED": "That QR has expired. Ask them to make a new one."
        case "CODE_USED": "That QR was already used."
        case "BAD_SIGNATURE", "BAD_QR": "That isn't a valid RAVERS payment QR."
        case "AMOUNT_MISMATCH": "The amount doesn't match the payer's QR."
        case "WRONG_EVENT", "EVENT_CLOSED", "PARTY_CLOSED": "This party isn't taking payments."
        case "NOT_ADMIN", "FORBIDDEN": "Only party admins can take payments."
        case "RATE_LIMITED": "Too many tries. Wait a moment and try again."
        case "SOLD_OUT": "This pass is sold out."
        case "PRICE_MISMATCH": "The price changed. Go back and try again."
        case "ORDER_ALREADY_PAID": "This is already paid."
        case "UNAUTHENTICATED": "Sign in again."
        default: message ?? "Something went wrong. Please try again."
        }
    }
}
