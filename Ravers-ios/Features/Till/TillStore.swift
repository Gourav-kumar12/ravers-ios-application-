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
    let status: String
    var id: String { payment_id }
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
    enum SaleState: Equatable { case idle, processing, approved(String), declined(String), unknown(String) }

    private(set) var assignments: [StaffAssignment] = []
    private(set) var sync: TillSync?
    private(set) var payments: [TillPayment] = []
    private(set) var error: String?
    private(set) var busy = false
    var state: SaleState = .idle
    /// The order being taken; kept until the server answers, so a retry can't charge twice.
    private(set) var orderID = TillStore.newOrderID()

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

    var isRegistered: Bool { tillID != nil }
    var isSupervisor: Bool { sync?.role == "supervisor" || sync?.role == "organizer" }
    var hasStaffRole: Bool { !assignments.isEmpty }

    private static func newOrderID() -> String { "ord-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(24) }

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

    func register(eid: Int, vendorID: String) async {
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
            error = nil
            await refresh()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't set up this till."
        }
    }

    func refresh() async {
        guard isRegistered else { return }
        do {
            let s: TillSync = try await send("GET", "/tills/sync")
            ServerClock.sync(serverTimeMs: s.server_time_ms)
            sync = s
            struct P: Decodable { let payments: [TillPayment]? }
            let p: P = try await send("GET", "/tills/payments", query: "limit=20")
            payments = p.payments ?? []
            error = nil
        } catch let e as WalletAPIError where e.code == "TILL_NOT_AUTHORISED" {
            tillID = nil
            sync = nil
            error = e.message
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't sync the till."
        }
    }

    /// Forgets this till (e.g. moving to another bar). A new key is made on the next register.
    func reset() {
        tillID = nil
        sync = nil
        payments = []
        TillKey.reset()
    }

    // MARK: - Taking a payment

    /// Charges `total` tokens from a payer QR. Checks the QR's amount locally first, like Android.
    func redeem(qr: String, total: Int) async {
        guard state != .processing else { return }
        state = .processing
        struct Reply: Decodable { let status: String; let amount: Int?; let replay: Bool?; let code: String?; let message: String? }
        do {
            let r: Reply = try await send("POST", "/payments/redeem", body: ["qr": qr.trimmingCharacters(in: .whitespacesAndNewlines),
                                                                             "order_total": total, "order_id": orderID])
            if r.status == "APPROVED" {
                state = .approved(r.replay == true ? "Already paid: \(r.amount ?? total) tokens" : "Paid \(r.amount ?? total) tokens")
                orderID = Self.newOrderID()
                await refresh()
            } else {
                state = .declined(WalletMessages.forCode(r.code, r.message) + " Nothing was taken.")
                if r.code != "AMOUNT_MISMATCH" { orderID = Self.newOrderID() }
            }
        } catch let e as WalletAPIError where (400..<500).contains(e.status) {
            state = .declined(e.message + " Nothing was taken.")
        } catch {
            // Unknown outcome: keep the same order id so retrying can never charge twice.
            state = .unknown("No connection. Retry: the same order can't be charged twice.")
        }
    }

    func newSale() {
        state = .idle
    }

    /// Supervisor refund of a payment back to the payer's tokens. Nil when done.
    func refund(paymentID: String, pin: String, reason: String) async -> String? {
        struct Reply: Decodable { let status: String }
        do {
            let _: Reply = try await send("POST", "/payments/\(paymentID)/refund", body: ["supervisor_pin": pin, "reason": reason])
            await refresh()
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "Couldn't refund."
        }
    }

    // MARK: - Transport

    private func send<T: Decodable>(_ method: String, _ path: String, query: String? = nil, body: [String: Any]? = nil,
                                    signed: Bool = true) async throws -> T {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        guard let root = URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? ""), root.scheme == "https",
              let url = URL(string: root.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + "/functions/v1/till" + path + (query.map { "?\($0)" } ?? "")) else {
            throw WalletAPIError(code: "UNAUTHENTICATED", message: "Sign in again.", status: 401)
        }
        let bodyData = try body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String ?? "", forHTTPHeaderField: "apikey")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }
        if signed {
            guard let till = tillID else { throw WalletAPIError(code: "TILL_NOT_AUTHORISED", message: "Set up this till first.", status: 403) }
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
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let e = try? JSONDecoder().decode(TillErrorBody.self, from: data)
            throw WalletAPIError(code: e?.code, message: WalletMessages.forCode(e?.code, e?.message), status: status)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

private struct TillErrorBody: Decodable { let code: String?; let message: String? }
