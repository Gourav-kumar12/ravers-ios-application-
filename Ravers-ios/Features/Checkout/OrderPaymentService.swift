//
//  OrderPaymentService.swift
//  Raverse-ios
//
//  Online payment for product orders through Cashfree — the same native in-app
//  checkout used for token top-ups. The server (`order-payment` Edge Function)
//  computes the total, saves the order as pending and creates the Cashfree
//  order. Only the server (webhook / status check) can mark the order paid.
//

import Foundation
import Supabase

@MainActor
enum OrderPaymentService {
    /// TEST keys → sandbox. Flip to false together with production Cashfree keys.
    static let sandbox = GlobalTokenTopupView.sandbox

    struct Gateway: Decodable {
        struct Row: Decodable { let id: String; let payment_status: String; let total: Int }
        let order: Row
        let payment_session_id: String?
        let cf_order_id: String?
    }

    enum PaymentError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { m } else { nil } }
    }

    /// Saves the order (pending) and returns the Cashfree session to pay it.
    static func create(id: UUID, items: [VaultItem], address: ShippingAddress, fromVault: Bool) async throws -> Gateway {
        try await call(CreateRequest(id: id, items: items, address: address, from_vault: fromVault))
    }

    /// Server-side verification with Cashfree. Marks the order paid if it is.
    static func status(id: UUID) async throws -> Gateway {
        try await call(StatusRequest(id: id))
    }

    /// Full pay flow: create → native Cashfree checkout → verify. Returns the
    /// persisted order (paid, or still pending if the bank hasn't confirmed yet).
    static func pay(id: UUID, items: [VaultItem], address: ShippingAddress, fromVault: Bool) async throws -> Order {
        let created = try await create(id: id, items: items, address: address, fromVault: fromVault)
        guard created.order.id.lowercased() == id.uuidString.lowercased() else {
            throw PaymentError.message("The order could not be verified. Please try again.")
        }
        if created.order.payment_status != "paid" {
            guard let session = created.payment_session_id, let cfOrderID = created.cf_order_id else {
                throw PaymentError.message("Payment checkout is unavailable. Please try again.")
            }
            guard CashfreeCheckout.shared.isAvailable else { throw CashfreeCheckout.CheckoutError.sdkUnavailable }
            try await CashfreeCheckout.shared.pay(orderID: cfOrderID, paymentSessionID: session, sandbox: sandbox)

            // Checkout finished — confirm with the server. UPI can take a few seconds.
            var verified = try await status(id: id)
            var attempt = 0
            while verified.order.payment_status == "pending" && attempt < 5 {
                attempt += 1
                try await Task.sleep(for: .seconds(2))
                verified = try await status(id: id)
            }
        }
        return try await fetchOrder(id: id)
    }

    static func fetchOrder(id: UUID) async throws -> Order {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        return try await client.from("orders").select()
            .eq("id", value: id.uuidString).eq("user_id", value: session.user.id.uuidString)
            .single().execute().value
    }

    // MARK: - Transport

    private struct CreateRequest: Encodable {
        let action = "create"
        let id: UUID
        let items: [VaultItem]
        let address: ShippingAddress
        let from_vault: Bool
    }

    private struct StatusRequest: Encodable {
        let action = "status"
        let id: UUID
    }

    private struct ErrorBody: Decodable { let error: String }

    private static func call<Input: Encodable>(_ input: Input) async throws -> Gateway {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        guard AuthService.isVerifiedEmailUser(session.user),
              let root = URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? ""),
              root.scheme == "https" else {
            throw PaymentError.message("Sign in again to pay.")
        }
        var request = URLRequest(url: root.appendingPathComponent("functions/v1/order-payment"))
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String ?? "", forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(input)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PaymentError.message("Couldn't connect to the payment service.")
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 404 {
                throw PaymentError.message("Online payments are temporarily unavailable. Please try again later.")
            }
            let detail = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw PaymentError.message(detail?.error ?? "Payment could not be started. You have not been charged.")
        }
        return try JSONDecoder().decode(Gateway.self, from: data)
    }
}
