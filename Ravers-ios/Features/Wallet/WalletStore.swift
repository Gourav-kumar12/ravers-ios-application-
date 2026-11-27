import CryptoKit
import Foundation
import Observation
import Supabase

/// A signed payment QR the payer shows at the bar or to a party admin.
struct PaymentQR: Identifiable, Equatable {
    let qr: String
    let amount: Int
    let kid: Int64
    let ctr: Int64
    let signedAt: Date
    var id: String { "\(kid)-\(ctr)" }
}

/// The Rave Tokens wallet, matching Android (features/wallet/WalletStore.kt): balance and history from
/// `GET /wallet`, a device key registered with `POST /wallet/keys`, payer QRs signed on the phone, loads
/// through Cashfree, and admin "take payment" through `POST /wallet/admin/receive`.
@MainActor
@Observable
final class WalletStore {
    private(set) var flags = WalletFlags()
    private(set) var snapshot: WalletSnapshot?
    private(set) var isLoading = false
    private(set) var error: String?
    /// Wallet events open right now (`GET /wallet/events`); an app event's id is its `event_ref`.
    private(set) var openEvents: [OpenWalletEvent] = []

    private let userID: String
    private let defaults: UserDefaults

    init(userID: UUID, defaults: UserDefaults = .standard) {
        self.userID = userID.uuidString.lowercased()
        self.defaults = defaults
        if let data = defaults.data(forKey: key("snapshot")),
           let cached = try? JSONDecoder().decode(WalletSnapshot.self, from: data) {
            snapshot = cached
        }
        flags.walletEnabled = defaults.bool(forKey: key("enabled"))
        if let data = defaults.data(forKey: key("events")),
           let cached = try? JSONDecoder().decode([OpenWalletEvent].self, from: data) {
            openEvents = cached
        }
    }

    /// The wallet side of app event `eventRef`, or nil when the wallet is hidden or it isn't an open wallet event.
    func kicks(for eventRef: String) -> EventKicks? {
        guard isEnabled else { return nil }
        return EventKicks.find(eventRef, balance: balance, openEvents: openEvents)
    }

    /// Shown only when the server's flag says so (it can be switched off for everyone in `wallet.app_config`).
    var isEnabled: Bool { flags.walletEnabled }
    var balance: Int { snapshot?.balance ?? 0 }
    var history: [WalletSnapshot.HistoryItem] { snapshot?.history ?? [] }
    var isFrozen: Bool { snapshot?.isFrozen ?? false }
    /// This phone's payer key exists and is registered (Android `WalletKeyState.Registered`).
    var isKeyRegistered: Bool { kid != nil && walletID != nil && PayerKey.publicKeyRaw() != nil }

    private func key(_ name: String) -> String { "raverse.wallet.\(userID).\(name)" }
    private var kid: Int64? { defaults.object(forKey: key("kid")) as? Int64 }
    private var walletID: UUID? { defaults.string(forKey: key("wid")).flatMap(UUID.init(uuidString:)) }

    // MARK: - Loading

    func refresh() async {
        do {
            flags = try await WalletAPI.flags()
            defaults.set(flags.walletEnabled, forKey: key("enabled"))
        } catch {
            // Keep the cached flag; the wallet call below re-checks on the server.
        }
        guard flags.walletEnabled else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let s: WalletSnapshot = try await WalletAPI.call("GET", "/wallet")
            ServerClock.sync(serverTimeMs: s.server_time_ms)
            snapshot = s
            if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: key("snapshot")) }
            error = nil
            await loadEvents()
        } catch let e as WalletAPIError where e.code == "WALLET_DISABLED" {
            flags.walletEnabled = false
            defaults.set(false, forKey: key("enabled"))
        } catch {
            self.error = "Couldn't refresh your balance. Showing the last one."
        }
    }

    /// `GET /wallet/events` into `openEvents` (kept on the phone so the LIVE bar works offline).
    func loadEvents() async {
        struct Reply: Decodable { let events: [OpenWalletEvent]? }
        guard let r: Reply = try? await WalletAPI.call("GET", "/wallet/events") else { return }
        openEvents = r.events ?? []
        if let data = try? JSONEncoder().encode(openEvents) { defaults.set(data, forKey: key("events")) }
    }

    // MARK: - Device key

    /// Creates and registers this phone's payer key when needed.
    func ensureKey() async throws {
        if kid != nil, walletID != nil, PayerKey.publicKeyRaw() != nil { return }
        let pub = try PayerKey.generate()
        let ts = ServerClock.nowSeconds ?? UInt64(Date().timeIntervalSince1970)
        let pop = try await PayerKey.signPop("RVRKEY1|\(userID)|\(ts)")
        let r: KeyRegistration = try await WalletAPI.call("POST", "/wallet/keys", body: [
            "public_key": pub.base64EncodedString(), "platform": "ios",
            "ts": ts, "pop_sig": pop.base64EncodedString(),
        ])
        ServerClock.sync(serverTimeMs: r.server_time_ms)
        defaults.set(r.kid, forKey: key("kid"))
        defaults.set(r.wallet_id, forKey: key("wid"))
    }

    /// A counter that never repeats on this phone: seeded from the clock, then +1 per QR, saved first.
    private func nextCounter() -> Int64 {
        let stored = defaults.object(forKey: key("ctr")) as? Int64
        let next = (stored ?? Int64(Date().timeIntervalSince1970 * 1000)) + 1
        defaults.set(next, forKey: key("ctr"))
        return next
    }

    // MARK: - Paying

    /// Signs a payer QR for `amount` tokens (asks for Face ID / passcode).
    func makePaymentQR(amount: Int) async throws -> PaymentQR {
        guard amount >= 1 else { throw WalletError.notReady("Enter an amount.") }
        guard !isFrozen else { throw WalletError.notReady(WalletMessages.forCode("WALLET_FROZEN", nil)) }
        guard amount <= balance else { throw WalletError.notReady(WalletMessages.forCode("INSUFFICIENT_BALANCE", nil)) }
        if ServerClock.nowSeconds == nil { await refresh() }
        try await ensureKey()
        guard let kid, let wid = walletID else { throw WalletError.keyMissing }
        guard let ts = ServerClock.nowSeconds else { throw WalletError.clockNotSynced }
        let ctr = nextCounter()
        let payload = QrPayload(eid: 0, wid: wid, kid: UInt64(kid), ctr: UInt64(ctr), amt: UInt64(amount), ts: ts)
        let sig = try await PayerKey.sign(payload.signedBytes, reason: "Pay \(amount) Rave Tokens")
        return PaymentQR(qr: payload.qr(signature: sig), amount: amount, kid: kid, ctr: ctr, signedAt: .now)
    }

    /// The charge for `qr`, matched by (kid, ctr), once the server has it.
    func charge(for qr: PaymentQR) async -> WalletSnapshot.HistoryItem? {
        await refresh()
        return history.first { $0.isQrCharge && $0.kid == qr.kid && $0.ctr == qr.ctr }
    }

    // MARK: - Loading tokens

    /// Loads tokens through Cashfree. Nil when credited, else the message.
    func load(amount: Int, phone: String?) async -> String? {
        do {
            switch try await GatewayCheckout.payTopup(amount: amount, phone: phone) {
            case .paid: await refresh(); return nil
            case .pending: await refresh(); return "Your last load is still processing. We'll update it shortly."
            case .failed(let m): return m
            }
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "Couldn't load tokens. You have not been charged."
        }
    }

    // MARK: - Taking payments (party admins)

    /// Outcome of an admin receive (Android `ReceiveResult`). Only `.declined` means nothing was taken.
    enum ReceiveResult: Equatable {
        case approved(amount: Int, replay: Bool)
        case declined(String)
        /// No reply (offline, timeout, 5xx): the receipt may have committed. Retry the same code or check Received.
        case unknown(String)
    }

    /// This admin's recent receipts (`GET /wallet/admin/receipts`), newest first.
    private(set) var receipts: [AdminReceipt] = []

    /// "rcv-" + the first 32 hex digits of SHA-256(qr): the same code gives the same id, so a retry replays.
    static func receiveOrderID(_ qr: String) -> String {
        "rcv-" + SHA256.hash(data: Data(qr.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// `POST /wallet/admin/receive`: takes `amount` from a payer QR at party `eid`.
    func receive(qr: String, amount: Int, eid: Int) async -> ReceiveResult {
        guard amount > 0 else { return .declined("Enter an amount") }
        guard eid > 0 else { return .declined(WalletMessages.receiveNoParty) }
        do {
            let r: AdminReceiveResult = try await WalletAPI.call("POST", "/wallet/admin/receive", body: [
                "qr": qr, "amount": amount, "order_id": Self.receiveOrderID(qr), "eid": eid,
            ])
            if r.status == "APPROVED" { return .approved(amount: r.amount ?? amount, replay: r.replay == true) }
            return .declined(WalletMessages.forReceiveCode(r.code ?? "BAD_REQUEST", r.message))
        } catch let e as WalletAPIError {
            // A 401 never got past auth: nothing can have been taken. A 5xx may have committed.
            if e.status == 401 { return .declined(WalletMessages.sessionExpired) }
            if e.status >= 500 || e.status == 0 { return .unknown(WalletMessages.receiveUnconfirmed) }
            return .declined(WalletMessages.forReceiveCode(e.code ?? "BAD_REQUEST", e.code == nil ? e.message : nil))
        } catch {
            return .unknown(WalletMessages.receiveUnconfirmed)
        }
    }

    /// `GET /wallet/admin/receipts` into `receipts`.
    func loadReceipts() async {
        struct Reply: Decodable { let receipts: [AdminReceipt]? }
        if let r: Reply = try? await WalletAPI.call("GET", "/wallet/admin/receipts") { receipts = r.receipts ?? [] }
    }
}
