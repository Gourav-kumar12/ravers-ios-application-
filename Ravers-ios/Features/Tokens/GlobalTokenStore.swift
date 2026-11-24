import Foundation
import Observation
import Supabase

struct GlobalTokenAccount: Decodable {
    let user_id: UUID
    let email: String
    let balance: Int
    let reserved: Int
    let total_added: Int
    let total_sent: Int
    let total_received: Int
    let total_spent: Int
    var available: Int { balance - reserved }
}

struct GlobalTokenTopup: Decodable, Identifiable {
    let id: UUID
    let user_id: UUID
    let amount: Int
    let status: String
    let payment_reference: String?
    let created_at: String
    let email: String?
    let checkout_url: URL?
    let funding_source: String?
    /// Cashfree payment_session_id, used to launch the native checkout SDK.
    /// Present on a freshly created gateway top-up; may be nil in snapshot rows.
    let gateway_session_id: String?

    /// The Cashfree order id the backend created for this top-up (`rt-<uuid>`).
    var cashfreeOrderID: String { "rt-\(id.uuidString)" }
}

struct GlobalTokenPayment: Decodable, Identifiable {
    let id: UUID
    let sender_id: UUID
    let recipient_id: UUID?
    let amount: Int
    let status: String
    let expires_at: String
    let qr: String?
    var expiry: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: expires_at) ?? ISO8601DateFormatter().date(from: expires_at)
    }
}

struct GlobalTokenLedgerEntry: Decodable, Identifiable {
    let id: Int
    let reference_id: UUID
    let kind: String
    let amount: Int
    let balance_after: Int
    let created_at: String
}

struct GlobalTokenSnapshot: Decodable {
    let account: GlobalTokenAccount
    let can_receive: Bool
    let is_admin: Bool
    let topups: [GlobalTokenTopup]
    let payments: [GlobalTokenPayment]
    let ledger: [GlobalTokenLedgerEntry]
}

struct GlobalTokenReceiver: Decodable, Identifiable {
    var id: UUID { user_id }
    let user_id: UUID
    let email: String
    let enabled: Bool
    let balance: Int?
    let total_received: Int?
}

struct GlobalTokenAdminData: Decodable {
    let receivers: [GlobalTokenReceiver]
}

/// Balances, approval and settlement are authoritative only on the server.
/// No demo credit, event grant, offline receipt or client balance mutation is used.
@MainActor @Observable
final class GlobalTokenStore {
    let userID: UUID
    private(set) var snapshot: GlobalTokenSnapshot?
    private(set) var isLoading = false
    private(set) var isBusy = false
    private(set) var permissionsAreCurrent = false
    private(set) var errorMessage: String?
    private(set) var adminData: GlobalTokenAdminData?
    var canReceive: Bool { permissionsAreCurrent && snapshot?.can_receive == true }
    var isAdmin: Bool { permissionsAreCurrent && snapshot?.is_admin == true }
    var available: Int { snapshot?.account.available ?? 0 }

    init(userID: UUID) { self.userID = userID }

    func load() async {
        guard !isLoading, !isBusy else { return }
        isLoading = true
        defer { isLoading = false }
        await refresh()
    }

    private func refresh() async {
        do {
            let value: GlobalTokenSnapshot = try await rpc("global_token_snapshot", Empty())
            guard value.account.user_id == userID else { throw TokenError.message("Wallet account changed. Sign in again.") }
            snapshot = value
            permissionsAreCurrent = true
            errorMessage = nil
            if !value.is_admin { adminData = nil }
        } catch {
            permissionsAreCurrent = false
            adminData = nil
            errorMessage = error.localizedDescription
        }
    }

    static func amount(_ text: String) throws -> Int {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }),
              let amount = Int(value), (1...1_000_000).contains(amount) else {
            throw TokenError.message("Enter 1 to 1,000,000 whole tokens.")
        }
        return amount
    }

    // Retain the request ID on timeout, app restart or decoding failure. Retrying
    // the same operation cannot create a second top-up or a second reservation.
    private func operationID(_ action: String, value: String) -> UUID {
        let key = "ravers.global-token.\(userID).\(action).\(value)"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }
    private func finishOperation(_ action: String, value: String) {
        UserDefaults.standard.removeObject(forKey: "ravers.global-token.\(userID).\(action).\(value)")
    }

    func startTopupPayment(amountText: String) async throws -> GlobalTokenTopup {
        let amount = try Self.amount(amountText)
        try begin()
        defer { isBusy = false }
        let value = String(amount)
        let id = operationID("paid-topup", value: value)
        let result = try await paymentGateway(TopupPaymentRequest(action: "create", id: id, amount: amount))
        guard result.id == id, result.user_id == userID, result.amount == amount else { throw TokenError.message("The payment details could not be verified. Please try again.") }
        if result.status == "pending" {
            guard let url = result.checkout_url, url.scheme == "https", url.host != nil else {
                throw TokenError.message("Payment checkout is unavailable. Please try again later.")
            }
        }
        finishOperation("paid-topup", value: value)
        await refresh()
        return result
    }

    func checkTopupPayment(_ id: UUID) async throws -> GlobalTokenTopup {
        try begin(); defer { isBusy = false }
        let result = try await paymentGateway(TopupPaymentRequest(action: "status", id: id, amount: nil))
        guard result.id == id, result.user_id == userID else { throw TokenError.message("This payment belongs to another account.") }
        await refresh()
        return result
    }

    /// Checkout creation and payment verification run on the server. Neither the
    /// amount entered in the app nor a checkout redirect can credit a balance.
    private func paymentGateway(_ input: TopupPaymentRequest) async throws -> GlobalTokenTopup {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        guard session.user.id == userID, AuthService.isVerifiedEmailUser(session.user),
              let root = URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? ""), root.scheme == "https" else {
            throw TokenError.message("Sign in again to add money.")
        }
        var request = URLRequest(url: root.appendingPathComponent("functions/v1/token-topup"))
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String ?? "", forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(input)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard client.auth.currentUser?.id == userID else { throw TokenError.message("Your account changed. Open the wallet again.") }
        guard let http = response as? HTTPURLResponse else { throw TokenError.message("Couldn't connect to the payment service.") }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 404 || http.statusCode == 503 {
                throw TokenError.message("Wallet payments are temporarily unavailable. Please try again later.")
            }
            let detail = try? JSONDecoder().decode(GatewayError.self, from: data)
            throw TokenError.message(detail?.error ?? "Payment could not be started. No tokens have been added.")
        }
        return try JSONDecoder().decode(GlobalTokenTopup.self, from: data)
    }

    func createPayment(amountText: String, minutes: Int) async throws -> GlobalTokenPayment {
        let amount = try Self.amount(amountText)
        try begin()
        defer { isBusy = false }
        let value = "\(amount)-\(minutes)"
        let payment: GlobalTokenPayment = try await rpc("global_token_create_payment", PaymentRequest(p_id: operationID("payment", value: value), p_amount: amount, p_minutes: minutes))
        finishOperation("payment", value: value)
        await refresh()
        return payment
    }

    func cancelPayment(_ id: UUID) async throws {
        try begin(); defer { isBusy = false }
        let _: GlobalTokenPayment = try await rpc("global_token_cancel_payment", IDRequest(p_id: id))
        await refresh()
    }

    func cancelTopup(_ id: UUID) async throws {
        try begin(); defer { isBusy = false }
        let _: VoidResponse = try await rpc("global_token_cancel_topup", IDRequest(p_id: id))
        await refresh()
    }

    func redeem(_ qr: String, confirm: Bool) async throws -> GlobalTokenPayment {
        guard canReceive else { throw TokenError.message("Your account is not approved to receive tokens. Refresh your profile.") }
        try begin(); defer { isBusy = false }
        do {
            let result: GlobalTokenPayment = try await rpc("global_token_redeem", RedeemRequest(p_qr: qr, p_confirm: confirm))
            await refresh()
            return result
        } catch {
            // A revoked receiver must also lose the scanner UI after rejection.
            await refresh()
            throw error
        }
    }

    func loadAdmin() async throws {
        try begin(); defer { isBusy = false }
        adminData = try await rpc("global_token_admin_data", Empty())
    }

    func setReceiver(identifier: String, enabled: Bool) async throws {
        try begin(); defer { isBusy = false }
        let _: GlobalTokenReceiver = try await rpc("global_token_set_receiver", ReceiverRequest(p_identifier: identifier, p_enabled: enabled))
        adminData = try await rpc("global_token_admin_data", Empty())
        await refresh()
    }

    func buyOrder(id: UUID, items: [VaultItem], address: ShippingAddress, fromVault: Bool) async throws -> Order {
        try begin(); defer { isBusy = false }
        let result: Order = try await rpc("global_token_checkout", CheckoutRequest(p_id: id, p_kind: "product", p_payload: ProductPayload(items: items, address: address, from_vault: fromVault)))
        await refresh()
        return result
    }

    func buyTicket(id: UUID, event: Event, tier: Pass) async throws -> Ticket {
        try begin(); defer { isBusy = false }
        let result: Ticket = try await rpc("global_token_checkout", CheckoutRequest(p_id: id, p_kind: "ticket", p_payload: TicketPayload(event: event, tier: tier)))
        await refresh()
        return result
    }

    private func begin() throws {
        guard !isBusy, !isLoading else { throw TokenError.message("Your wallet is updating. Please wait.") }
        isBusy = true
    }

    private func rpc<Input: Encodable, Output: Decodable>(_ name: String, _ params: Input) async throws -> Output {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        guard session.user.id == userID, AuthService.isVerifiedEmailUser(session.user) else { throw TokenError.message("Sign in again to use your wallet.") }
        let result: Output = try await client.rpc(name, params: params).execute().value
        guard client.auth.currentUser?.id == userID else { throw TokenError.message("Your account changed. Open the wallet again.") }
        return result
    }

    private struct Empty: Encodable {}
    private struct IDRequest: Encodable { let p_id: UUID }
    private struct TopupPaymentRequest: Encodable { let action: String; let id: UUID; let amount: Int? }
    private struct GatewayError: Decodable { let error: String }
    private struct PaymentRequest: Encodable { let p_id: UUID; let p_amount: Int; let p_minutes: Int }
    private struct RedeemRequest: Encodable { let p_qr: String; let p_confirm: Bool }
    private struct ReceiverRequest: Encodable { let p_identifier: String; let p_enabled: Bool }
    private struct CheckoutRequest<Payload: Encodable>: Encodable { let p_id: UUID; let p_kind: String; let p_payload: Payload }
    private struct ProductPayload: Encodable { let items: [VaultItem]; let address: ShippingAddress; let from_vault: Bool }
    private struct TicketPayload: Encodable { let event: Event; let tier: Pass }
    private struct VoidResponse: Decodable { init(from decoder: Decoder) throws {} }
}
