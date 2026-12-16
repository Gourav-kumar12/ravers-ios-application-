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

/// One row of `GET /wallet/admin/receipts` (this admin's recent receipts, newest first).
struct AdminReceipt: Decodable, Identifiable, Hashable {
    let id: String
    let amount: Int
    let order_id: String?
    let accepted_at: String
}

/// One wallet event open right now (`GET /wallet/events`). `event_ref` equals the app event's id.
struct OpenWalletEvent: Codable, Hashable, Identifiable {
    let eid: Int
    let event_ref: String
    let name: String
    let starts_at: String
    let ends_at: String
    var id: Int { eid }
    var startsAt: Date? { PartyRow.date(starts_at) }
    var endsAt: Date? { PartyRow.date(ends_at) }
}

/// `GET /wallet/config`: which gateway the server pays through.
struct GatewayConfigReply: Decodable {
    let gateway_mode: String?
    let token_loads_enabled: Bool?
}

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
        let (data, response) = try await PinnedSession.shared.data(for: request)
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

/// User-facing wallet messages, word for word with Android `features/wallet/WalletStore.kt` WalletMessages.
enum WalletMessages {
    static let network = "No connection. Check your internet and try again."
    static let sessionExpired = "Your session expired. Sign in again."
    static let server = "Something went wrong on our side. Try again in a moment."
    static let receiveCheckReceived = "Not confirmed. Check Received for this payment before asking for a new code."
    static let receiveUnconfirmed =
        "Not confirmed. It may have gone through: retry with the same code, or check Received before asking for a new one."
    /// A receive with no party chosen (never sent).
    static let receiveNoParty = "Choose a party first."

    static func forCode(_ code: String?, _ message: String?) -> String {
        guard let code else { return message ?? server }
        switch code {
        case "WALLET_DISABLED": return "The wallet isn't available yet."
        case "WALLET_FROZEN", "FROZEN": return "Your wallet is blocked. Contact support."
        case "EVENT_CLOSED": return "This event is closed."
        case "TOPUP_INVALID": return "That load couldn't be completed."
        case "RATE_LIMITED": return "Too many attempts, wait a moment."
        case "NOT_FOUND": return "Not found."
        case "PRICE_MISMATCH": return "Prices changed. Refresh and try again."
        case "TOKEN_LOADS_OFF": return "Loading Rave Tokens isn't available right now."
        case "PHONE_REQUIRED": return "Add your mobile number to pay."
        case "INSUFFICIENT_FUNDS", "INSUFFICIENT_BALANCE": return "Not enough Rave Tokens."
        case "NOT_ADMIN", "FORBIDDEN": return "Only RAVERS.IN admins can receive tokens."
        case "NOT_ELIGIBLE": return "That account can't be made an admin."
        case "PARTY_CLOSED": return "This party isn't taking payments."
        case "SOLD_OUT": return "This pass just sold out."
        case "PARTY_UNAVAILABLE": return "This party isn't taking bookings right now."
        case "UNAUTHENTICATED": return sessionExpired
        // Pay QR declines (admin Receive Tokens): the till's wording.
        case "CODE_USED", "EXPIRED", "AMOUNT_MISMATCH", "BAD_QR", "BAD_SIGNATURE", "WRONG_EVENT", "ORDER_ALREADY_PAID":
            return TillMessages.forCode(code)
        case "BAD_REQUEST": return message ?? "Check the details and try again."
        default: return message ?? "Something went wrong (\(code))."
        }
    }

    /// Admin Receive Tokens declines: as `forCode`, but a blocked wallet is the payer's, not the admin's.
    static func forReceiveCode(_ code: String?, _ message: String?) -> String {
        code == "WALLET_FROZEN" ? "This wallet is blocked." : forCode(code, message)
    }
}

/// The till's lines (Android `features/till/TillStore.kt` TillMessages, CONTRACT section 4).
enum TillMessages {
    static let noConnection = "No connection — payment not taken"
    static let replay = "Already paid ✓"
    static let paid = "Paid ✓"
    static let tillClock = "Till clock is out of sync — check the phone's date and time, then retry"
    static let tillSignature = "This till needs to be registered again"
    static let signIn = "Sign in again to use the till"
    static let server = "Server error — payment not confirmed. Retry"
    static let orderUnresolved = "ORDER_UNRESOLVED"
    static let storageError = "STORAGE_ERROR"

    static func forCode(_ code: String) -> String {
        switch code {
        case "INSUFFICIENT_BALANCE": "Not enough tokens for this event"
        case "CODE_USED": "This code was already used"
        case "EXPIRED": "Code expired — ask for a new one"
        case "AMOUNT_MISMATCH": "Amount doesn't match the order"
        case "WALLET_FROZEN": "Wallet blocked"
        case "BAD_SIGNATURE", "BAD_QR": "Not a valid RAVERS code"
        case "EVENT_CLOSED": "Event closed"
        case "WRONG_EVENT": "Code is for another event"
        case "ORDER_ALREADY_PAID": "Order already paid"
        case "RATE_LIMITED": "Too many scans, wait a moment"
        case "ALREADY_REVERSED": "This payment was refunded"
        case "TILL_NOT_AUTHORISED": "This till isn't authorised for the event"
        case "WALLET_DISABLED": "The wallet isn't enabled for you"
        case "PIN_INVALID": "Wrong supervisor PIN"
        case "PIN_LOCKED": "Too many wrong PINs. Try again in 15 minutes"
        case "REVERSAL_NOT_ALLOWED": "This payment can't be refunded"
        case "EMPTY_ORDER": "Add items to the order first"
        case orderUnresolved: "The last payment isn't confirmed yet. Check recent payments first"
        case storageError: "Couldn't save on this phone — payment not taken"
        default: "Payment not taken (\(code))"
        }
    }
}
