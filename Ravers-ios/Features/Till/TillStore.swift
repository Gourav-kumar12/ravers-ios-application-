import CryptoKit
import Foundation
import Observation
import Security
import Supabase

// The staff till, matching Android (features/till, services/TillService.kt) and the `till` Edge Function:
//
//   POST /tills/register   {eid, vendor_id, device_id, public_key, ts, pop_sig}   pop = "RVRTILL1|user|device|ts"
//   GET  /tills/sync       -> till, event, menu, role
//   POST /payments/redeem  {qr, order_total, order_id}  -> 200 APPROVED / DECLINED
//   GET  /tills/payments?limit=20
//   POST /payments/{id}/refund {supervisor_pin, reason}
//
// Every call except register carries x-till-id / x-till-ts / x-till-sig, the till key's raw r||s signature over
// "METHOD\npath\nts\nhex(sha256(body))".

struct StaffAssignment: Decodable, Identifiable, Hashable {
    struct Vendor: Decodable, Hashable { let id: String; let name: String }
    let eid: Int
    let event_ref: String
    let role: String
    let vendor_id: String?
    let event_name: String?
    let event_status: String?
    let vendors: [Vendor]?
    var id: String { "\(eid)-\(vendor_id ?? "")" }
    var title: String { event_name ?? event_ref }
    var isOpen: Bool { (event_status ?? "open") == "open" }
}

struct TillSync: Decodable {
    struct Till: Decodable { let id: String; let eid: Int; let vendor_id: String; let vendor_name: String? }
    struct Event: Decodable { let eid: Int; let name: String; let ends_at: String; let status: String }
    struct Item: Decodable, Identifiable, Hashable { let id: String; let name: String; let price: Int }
    let till: Till
    let event: Event
    let menu: [Item]?
    let role: String
    let server_time_ms: Int64?
}

struct TillPayment: Decodable, Identifiable {
    let payment_id: String
    let order_id: String
    let amount: Int
    let accepted_at: String
    /// `posted` or `reversed`.
    let status: String
    /// Only for supervisor / organizer roles.
    let wallet_id: String?
    var id: String { payment_id }
}

/// `GET /events/{eid}/settlement`. fee = floor(net_collected * bps / 10000).
struct TillSettlement: Decodable {
    struct Totals: Decodable { let gross: Int; let reversed: Int; let net_collected: Int; let fee: Int; let payable: Int; let payments: Int }
    struct Organizer: Decodable, Identifiable {
        let organizer_id: String; let name: String; let gross: Int; let reversed: Int
        let net_collected: Int; let fee: Int; let payable: Int; let payments: Int
        var id: String { organizer_id }
    }
    let eid: Int
    let fee_bps: Int
    let organizers: [Organizer]?
    let totals: Totals
    let forfeited_total: Int
}

/// `POST /events/{eid}/close`.
struct TillCloseResult: Decodable { let purses_closed: Int; let forfeited_total: Int; let already_closed: Bool? }

/// The order whose payment outcome is unknown, kept on the phone (never the QR) until a definite answer,
/// so a lost-but-committed payment can never be charged twice (Android `UnresolvedOrder`).
struct UnresolvedOrder: Codable, Equatable {
    let tillID: String
    let orderID: String
    let total: Int
    let kid: UInt64
    let ctr: UInt64
}

/// Result of `TillStore.checkUnresolvedOrder` (Android `OrderCheck`).
enum OrderCheck {
    case nothingUnresolved
    case paid(TillPayment)
    case refunded(TillPayment)
    case notFound
    case failed(String)
}

/// A till call that didn't return 2xx, or never reached the server.
struct TillAPIError: Error {
    enum Kind { case network, auth, server, declined }
    let kind: Kind
    let code: String?
    /// The server's own message (for telling till 401s apart).
    let serverMessage: String?
    var status: Int = 0

    /// The till's line for this failure (Android `TillMessages.forOutcome(Failure)` / `forCode`).
    var message: String {
        switch kind {
        case .network: TillMessages.noConnection
        case .auth:
            switch serverMessage {
            case "Till clock out of sync": TillMessages.tillClock
            case "Bad till signature": TillMessages.tillSignature
            default: TillMessages.signIn
            }
        case .server: TillMessages.server
        case .declined: TillMessages.forCode(code ?? "INTERNAL")
        }
    }

    static func from(_ error: Error) -> TillAPIError {
        if let e = error as? TillAPIError { return e }
        if error is URLError { return TillAPIError(kind: .network, code: nil, serverMessage: nil) }
        return TillAPIError(kind: .server, code: nil, serverMessage: nil)
    }
}

/// The till's own key: P-256, no user prompt (staff use it all night), kept on this device only.
@MainActor
enum TillKey {
    private static let account = "ravers_till_v1"
    private static let service = "in.ravers.till"

    static func publicKeyRaw() throws -> Data { try load().publicKey.x963Representation }

    static func sign(_ bytes: Data) throws -> Data {
        EcdsaLowS.normalize(try load().signature(for: bytes).rawRepresentation)
    }

    static func reset() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                       kSecAttrService as String: service] as CFDictionary)
    }

    private static func load() throws -> P256.Signing.PrivateKey {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                    kSecAttrService as String: service, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let raw = out as? Data {
            return try P256.Signing.PrivateKey(rawRepresentation: raw)
        }
        let key = P256.Signing.PrivateKey()
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                  kSecAttrService as String: service, kSecValueData as String: key.rawRepresentation,
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return key
    }
}

@MainActor
@Observable
final class TillStore {
    /// Where the charge screen is (Android `RedeemState`). `canRetry` re-sends the same QR and order id.
    enum SaleState: Equatable {
        case idle, processing
        case approved(amount: Int, balance: Int?, replay: Bool)
        case declined(String)
        case failed(String)

        var canRetry: Bool { if case .failed = self { return true }; return false }
        var message: String {
            switch self {
            case .approved(_, _, let replay): replay ? TillMessages.replay : TillMessages.paid
            case .declined(let m), .failed(let m): m
            default: ""
            }
        }
    }

    /// Declines that settle the order: paid, paid and refunded, or the balance step after the order check.
    private static let resolvingDeclines: Set<String> = ["ORDER_ALREADY_PAID", "ALREADY_REVERSED", "INSUFFICIENT_BALANCE"]
    static let unresolvedCheckLimit = 100

    private(set) var assignments: [StaffAssignment] = []
    private(set) var sync: TillSync?
    private(set) var payments: [TillPayment] = []
    private(set) var settlement: TillSettlement?
    private(set) var error: String?
    private(set) var busy = false
    var state: SaleState = .idle
    /// The current order's id: kept until the order is paid (or a new one starts), so a retry can't charge twice.
    private(set) var orderID = TillStore.newOrderID()
    /// The order whose outcome is unknown (also restored after a restart), or nil.
    private(set) var unresolvedOrder: UnresolvedOrder?
    var hasUnresolvedOrder: Bool { unresolvedOrder != nil }
    /// The last QR sent, for RETRY (memory only).
    private var lastQR: String?
    private var lastTotal = 0

    private let defaults = UserDefaults.standard
    private var tillID: String? {
        get { defaults.string(forKey: "raverse.till.id") }
        set { defaults.set(newValue, forKey: "raverse.till.id") }
    }
    private var deviceID: String {
        if let d = defaults.string(forKey: "raverse.till.device_id") { return d }
        let d = UUID().uuidString.lowercased()
        defaults.set(d, forKey: "raverse.till.device_id")
        return d
    }
    private static let unresolvedKey = "raverse.till.unresolved_order"

    var isRegistered: Bool { tillID != nil }
    var role: String? { sync?.role }
    var isSupervisor: Bool { role == "supervisor" || role == "organizer" }
    var isOrganizer: Bool { role == "organizer" }
    var hasStaffRole: Bool { !assignments.isEmpty }

    init() { restoreUnresolvedOrder() }

    private static func newOrderID() -> String { "o_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }

    /// Re-adopts this phone's unresolved order when it belongs to the till registered here.
    private func restoreUnresolvedOrder() {
        guard let till = tillID, let data = defaults.data(forKey: Self.unresolvedKey),
              let order = try? JSONDecoder().decode(UnresolvedOrder.self, from: data), order.tillID == till else { return }
        orderID = order.orderID
        unresolvedOrder = order
    }

    private func saveUnresolved(_ order: UnresolvedOrder?) -> Bool {
        guard let order else { defaults.removeObject(forKey: Self.unresolvedKey); unresolvedOrder = nil; return true }
        guard let data = try? JSONEncoder().encode(order) else { return false }
        defaults.set(data, forKey: Self.unresolvedKey)
        unresolvedOrder = order
        return true
    }

    /// Staff assignments from `get_wallet_flags()`.
    func loadAssignments() async {
        struct Flags: Decodable { let staff: [StaffAssignment]? }
        do {
            let f: Flags = try await SupabaseManager.shared.makeClient().rpc("get_wallet_flags").execute().value
            assignments = f.staff ?? []
        } catch {
            // Keep what we had.
        }
    }

    // MARK: - Register and sync

    /// POST /tills/register, then sync. Refused while this till has an unresolved order. Nil when done.
    func register(eid: Int, vendorID: String) async -> String? {
        if unresolvedOrder != nil { return TillMessages.forCode(TillMessages.orderUnresolved) }
        busy = true
        defer { busy = false }
        do {
            let client = try SupabaseManager.shared.makeClient()
            let user = try await client.auth.session.user.id.uuidString.lowercased()
            let ts = ServerClock.nowSeconds ?? UInt64(Date().timeIntervalSince1970)
            let pub = try TillKey.publicKeyRaw()
            let pop = try TillKey.sign(Data("RVRTILL1|\(user)|\(deviceID)|\(ts)".utf8))
            struct Reply: Decodable { let till_id: String; let server_time_ms: Int64? }
            let r: Reply = try await send("POST", "/tills/register", body: [
                "eid": eid, "vendor_id": vendorID, "device_id": deviceID,
                "public_key": pub.base64EncodedString(), "ts": ts, "pop_sig": pop.base64EncodedString(),
            ], signed: false)
            ServerClock.sync(serverTimeMs: r.server_time_ms)
            tillID = r.till_id
            sync = nil
            resetOrder()
            // Another staff user's unresolved order on this phone (same till) carries on.
            restoreUnresolvedOrder()
            error = nil
            await refresh()
            return nil
        } catch {
            return TillAPIError.from(error).message
        }
    }

    /// GET /tills/sync (till, event, menu, role, clock), then recent payments.
    func refresh() async {
        guard isRegistered else { return }
        do {
            let s: TillSync = try await send("GET", "/tills/sync")
            ServerClock.sync(serverTimeMs: s.server_time_ms)
            sync = s
            error = nil
            _ = await loadPayments()
        } catch {
            let e = TillAPIError.from(error)
            if e.code == "TILL_NOT_AUTHORISED", unresolvedOrder == nil { tillID = nil; sync = nil }
            self.error = e.message
        }
    }

    /// Forgets this till (e.g. moving to another bar). False (and nothing changes) while an order is unresolved.
    func unregister() -> Bool {
        guard unresolvedOrder == nil else { return false }
        tillID = nil
        sync = nil
        payments = []
        settlement = nil
        resetOrder()
        TillKey.reset()
        return true
    }

    // MARK: - Order

    private func resetOrder() {
        orderID = Self.newOrderID()
        lastQR = nil
        state = .idle
    }

    /// A new order (new id). False while a charge is in flight or the order is unresolved.
    func newOrder() -> Bool {
        guard state != .processing, unresolvedOrder == nil else { return false }
        resetOrder()
        return true
    }

    /// Drops the unresolved order, only when the cashier confirms the customer wasn't charged.
    func abandonUnresolvedOrder() {
        guard state != .processing, unresolvedOrder != nil else { return }
        _ = saveUnresolved(nil)
        resetOrder()
    }

    /// Looks the unresolved order up in recent payments. Paid or refunded settles it; not found leaves it.
    func checkUnresolvedOrder() async -> OrderCheck {
        guard let order = unresolvedOrder else { return .nothingUnresolved }
        do {
            let list = try await fetchPayments(limit: Self.unresolvedCheckLimit)
            payments = Array(list.prefix(20))
            guard let p = list.first(where: { $0.order_id == order.orderID }) else { return .notFound }
            guard unresolvedOrder?.orderID == order.orderID else { return .nothingUnresolved }
            _ = saveUnresolved(nil)
            resetOrder()
            return p.status == "reversed" ? .refunded(p) : .paid(p)
        } catch {
            return .failed(TillAPIError.from(error).message)
        }
    }

    func dismissResult() {
        switch state { case .idle, .processing: break; default: state = .idle }
    }

    // MARK: - Taking a payment

    /// Charges `total` tokens from a payer QR. Format and amount are checked here first; the server repeats every check.
    func redeem(qr: String, total: Int) async {
        guard state != .processing else { return }
        let code = qr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard total > 0 else { state = .declined(TillMessages.forCode("EMPTY_ORDER")); return }
        guard let p = QrPayload.parse(code) else { state = .declined(TillMessages.forCode("BAD_QR")); return }
        guard p.amt == UInt64(total) else { state = .declined(TillMessages.forCode("AMOUNT_MISMATCH")); return }
        lastQR = code
        lastTotal = total
        await perform(qr: code, total: total, kid: p.kid, ctr: p.ctr)
    }

    /// RETRY: re-sends the last attempt unchanged (same QR, same order id, same total).
    func retry() async {
        guard state != .processing, let qr = lastQR, let p = QrPayload.parse(qr) else { return }
        await perform(qr: qr, total: lastTotal, kid: p.kid, ctr: p.ctr)
    }

    private func perform(qr: String, total: Int, kid: UInt64, ctr: UInt64) async {
        guard let till = tillID else { state = .failed(TillMessages.signIn); return }
        state = .processing
        let prior = unresolvedOrder.flatMap { $0.tillID == till && $0.orderID == orderID ? $0 : nil }
        guard saveUnresolved(UnresolvedOrder(tillID: till, orderID: orderID, total: total, kid: kid, ctr: ctr)) else {
            state = .declined(TillMessages.forCode(TillMessages.storageError))
            return
        }
        struct Reply: Decodable {
            let status: String; let payment_id: String?; let amount: Int?; let balance: Int?
            let replay: Bool?; let code: String?; let message: String?
        }
        do {
            let r: Reply = try await send("POST", "/payments/redeem", body: ["qr": qr, "order_total": total, "order_id": orderID],
                                          timeout: 20)
            switch r.status {
            case "APPROVED":
                _ = saveUnresolved(nil)
                state = .approved(amount: r.amount ?? total, balance: r.balance, replay: r.replay == true)
                orderID = Self.newOrderID()
                lastQR = nil
                _ = await loadPayments()
            case "DECLINED":
                settle(declined: r.code ?? "INTERNAL", prior: prior)
                state = .declined(TillMessages.forCode(r.code ?? "INTERNAL"))
            default:
                state = .failed(TillMessages.server)
            }
        } catch {
            let e = TillAPIError.from(error)
            switch e.kind {
            case .declined:
                settle(declined: e.code ?? "INTERNAL", prior: prior)
                state = .declined(e.message)
            case .auth:
                // 401s never reach the ledger.
                settle(declined: "", prior: prior)
                state = .failed(e.message)
            case .network, .server:
                // Outcome unknown: the order stays unresolved and keeps its id.
                state = .failed(e.message)
            }
        }
    }

    /// After a definite non-approval: clears the marker, or restores an earlier attempt still in doubt.
    private func settle(declined code: String, prior: UnresolvedOrder?) {
        if Self.resolvingDeclines.contains(code) || prior == nil { _ = saveUnresolved(nil) } else { _ = saveUnresolved(prior) }
    }

    // MARK: - Payments, refunds, organizer tools

    private func fetchPayments(limit: Int) async throws -> [TillPayment] {
        struct P: Decodable { let payments: [TillPayment]? }
        let p: P = try await send("GET", "/tills/payments", query: "limit=\(min(max(limit, 1), 100))")
        return p.payments ?? []
    }

    /// GET /tills/payments into `payments`. Nil when loaded, else the message.
    @discardableResult
    func loadPayments() async -> String? {
        do {
            payments = try await fetchPayments(limit: 20)
            return nil
        } catch {
            return TillAPIError.from(error).message
        }
    }

    /// Supervisor refund of a payment back to the payer's tokens. Nil when done.
    func refund(paymentID: String, pin: String, reason: String) async -> String? {
        guard !pin.trimmingCharacters(in: .whitespaces).isEmpty else { return TillMessages.forCode("PIN_INVALID") }
        busy = true
        defer { busy = false }
        struct Reply: Decodable { let status: String }
        do {
            let _: Reply = try await send("POST", "/payments/\(paymentID.lowercased())/refund",
                                          body: ["supervisor_pin": pin.trimmingCharacters(in: .whitespaces),
                                                 "reason": reason.isEmpty ? "refund" : reason])
            _ = await loadPayments()
            return nil
        } catch {
            return TillAPIError.from(error).message
        }
    }

    /// POST /wallets/{id}/freeze (organizer): every till declines the wallet. Nil when done.
    func freeze(walletID: String, reason: String) async -> String? {
        guard let id = UUID(uuidString: walletID)?.uuidString.lowercased() else { return TillMessages.forCode("BAD_QR") }
        struct Reply: Decodable { let status: String }
        do {
            let _: Reply = try await send("POST", "/wallets/\(id)/freeze", body: ["reason": reason])
            return nil
        } catch {
            return TillAPIError.from(error).message
        }
    }

    /// GET /events/{eid}/settlement into `settlement`. Nil when loaded, else the message.
    func loadSettlement(eid: Int) async -> String? {
        do {
            settlement = try await send("GET", "/events/\(eid)/settlement")
            return nil
        } catch {
            return TillAPIError.from(error).message
        }
    }

    /// POST /events/{eid}/close: stops payments and expires unspent tokens. Returns the line to show.
    func closeEvent(eid: Int, force: Bool = false) async -> String {
        do {
            let r: TillCloseResult = try await send("POST", "/events/\(eid)/close", body: force ? ["force": true] : [:])
            return "Event closed. \(Fmt.rupees(r.forfeited_total)) in unspent tokens expired across \(r.purses_closed) wallets."
        } catch {
            let e = TillAPIError.from(error)
            return e.kind == .declined && e.code == "BAD_REQUEST" ? "You can close the event after it has ended." : e.message
        }
    }

    /// The payer's wallet id from a scanned QR (organizer block), or nil for a malformed code.
    static func walletID(fromQR qr: String) -> String? { QrPayload.parse(qr)?.wid.uuidString.lowercased() }

    // MARK: - Transport

    private func send<T: Decodable>(_ method: String, _ path: String, query: String? = nil, body: [String: Any]? = nil,
                                    signed: Bool = true, timeout: TimeInterval = 15) async throws -> T {
        let client = try SupabaseManager.shared.makeClient()
        guard let session = try? await client.auth.session else {
            throw TillAPIError(kind: .auth, code: "UNAUTHENTICATED", serverMessage: nil, status: 401)
        }
        guard let root = URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? ""), root.scheme == "https",
              let url = URL(string: root.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + "/functions/v1/till" + path + (query.map { "?\($0)" } ?? "")) else {
            throw TillAPIError(kind: .auth, code: "UNAUTHENTICATED", serverMessage: nil, status: 401)
        }
        let bodyData = try body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String ?? "", forHTTPHeaderField: "apikey")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }
        if signed {
            guard let till = tillID else { throw TillAPIError(kind: .auth, code: nil, serverMessage: nil, status: 401) }
            if ServerClock.nowSeconds == nil {
                let w: WalletSnapshot? = try? await WalletAPI.call("GET", "/wallet")
                ServerClock.sync(serverTimeMs: w?.server_time_ms)
            }
            let ts = ServerClock.nowSeconds ?? UInt64(Date().timeIntervalSince1970)
            let digest = SHA256.hash(data: bodyData).map { String(format: "%02x", $0) }.joined()
            let canonical = "\(method.uppercased())\n\(path)\n\(ts)\n\(digest)"
            let sig = try TillKey.sign(Data(canonical.utf8))
            request.setValue(till, forHTTPHeaderField: "x-till-id")
            request.setValue("\(ts)", forHTTPHeaderField: "x-till-ts")
            request.setValue(sig.base64EncodedString(), forHTTPHeaderField: "x-till-sig")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await PinnedSession.shared.data(for: request)
        } catch {
            throw TillAPIError(kind: .network, code: nil, serverMessage: nil)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? JSONDecoder().decode(TillErrorBody.self, from: data)
            let kind: TillAPIError.Kind = status == 401 ? .auth : (status >= 500 || e?.code == nil ? .server : .declined)
            throw TillAPIError(kind: kind, code: e?.code, serverMessage: e?.message, status: status)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TillAPIError(kind: .server, code: nil, serverMessage: nil, status: status)
        }
    }
}

private struct TillErrorBody: Decodable { let code: String?; let message: String? }
