import Foundation
import Supabase

/// Card / UPI payments for store orders and party passes through the shared `wallet` Edge Function
/// (the same server flow as Android, docs in Ravers-android/supabase/functions/wallet/handler.ts):
///
///   POST /checkout/orders/{id}/pay   or   /checkout/tickets/{id}/pay   {phone?}
///        -> {gateway_order_id, gateway, amount, checkout: {type, payment_session_id, order_id, environment}}
///        or {status: "pending", gateway_order_id}  (already paid at Cashfree, not credited yet)
///   POST /checkout/{gateway_order_id}/confirm  -> {status: paid | pending | failed, code?}
///
/// The server opens the gateway order with its own price, and only a Cashfree-side status or a signed
/// webhook marks anything paid. The SDK finishing is never taken as proof of payment.
@MainActor
enum GatewayCheckout {
    enum Outcome: Equatable { case paid, pending, failed(String) }

    struct Checkout: Decodable {
        let type: String
        let payment_session_id: String?
        let order_id: String?
        let environment: String?
    }
    struct PayResponse: Decodable {
        let status: String?
        let gateway_order_id: String
        let checkout: Checkout?
    }
    struct ConfirmResponse: Decodable { let status: String; let code: String? }
    private struct ErrorBody: Decodable { let code: String?; let message: String? }

    enum PaymentError: LocalizedError {
        case message(String)
        case alreadyPaid
        var errorDescription: String? {
            switch self {
            case .message(let m): m
            case .alreadyPaid: "This is already paid."
            }
        }
    }

    /// Pays an order the user just placed (status pending). Returns once the server knows the result.
    static func payOrder(_ orderID: String, phone: String? = nil) async throws -> Outcome {
        try await pay(path: "/checkout/orders/\(orderID.lowercased())/pay", phone: phone)
    }

    /// Pays a pass the user just booked (status pending).
    static func payTicket(_ ticketID: String, phone: String? = nil) async throws -> Outcome {
        try await pay(path: "/checkout/tickets/\(ticketID.lowercased())/pay", phone: phone)
    }

    /// Loads Rave Tokens through Cashfree (`POST /wallet/topups {amount, phone?}`).
    static func payTopup(amount: Int, phone: String? = nil) async throws -> Outcome {
        var body: [String: Any] = ["amount": amount]
        if let phone { body["phone"] = phone }
        return try await pay(path: "/wallet/topups", body: body, ref: "topup-\(amount)")
    }

    /// Confirms every payment remembered on this phone whose result was lost (app closed mid-payment,
    /// callback missed). Runs at launch and on resume, like Android.
    static func confirmPending() async {
        let prefix = "raverse.gateway."
        let refs = UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
        for ref in refs { _ = await confirmRemembered(ref: ref) }
    }

    /// Asks the server for the final word on a payment remembered from an earlier attempt.
    static func confirmRemembered(ref: String) async -> Outcome? {
        guard let gid = UserDefaults.standard.string(forKey: key(ref)) else { return nil }
        return try? await confirm(gid, ref: ref)
    }

    private static func pay(path: String, phone: String?) async throws -> Outcome {
        try await pay(path: path, body: phone.map { ["phone": $0] } ?? [:], ref: String(path.split(separator: "/")[2]))
    }

    private static func pay(path: String, body: [String: Any], ref: String) async throws -> Outcome {
        let started: PayResponse
        do {
            started = try await call("POST", path, body: body)
        } catch PaymentError.alreadyPaid {
            return .paid
        }
        UserDefaults.standard.set(started.gateway_order_id, forKey: key(ref))

        if started.status != "pending", let c = started.checkout {
            switch c.type {
            case "dummy":
                // Simulated payments are never allowed in a release build.
                #if !DEBUG
                throw PaymentError.message("Payments are temporarily unavailable. You have not been charged.")
                #endif
            case "cashfree":
                guard let session = c.payment_session_id, !session.isEmpty, let orderID = c.order_id,
                      let env = c.environment?.uppercased(), env == "SANDBOX" || env == "PRODUCTION" else {
                    throw PaymentError.message("Payment checkout is unavailable. You have not been charged.")
                }
                guard CashfreeCheckout.shared.isAvailable else { throw CashfreeCheckout.CheckoutError.sdkUnavailable }
                do {
                    try await CashfreeCheckout.shared.pay(orderID: orderID, paymentSessionID: session, sandbox: env == "SANDBOX")
                } catch CashfreeCheckout.CheckoutError.cancelled {
                    // Cancelled on screen, but money may still have moved (UPI app): ask the server.
                }
            default:
                throw PaymentError.message("Unsupported payment type. You have not been charged.")
            }
        }

        // Confirm with the server. UPI can take a few seconds to settle.
        var outcome = try await confirm(started.gateway_order_id, ref: ref)
        var attempt = 0
        while outcome == .pending && attempt < 5 {
            attempt += 1
            try await Task.sleep(for: .seconds(2))
            outcome = try await confirm(started.gateway_order_id, ref: ref)
        }
        return outcome
    }

    private static func confirm(_ gid: String, ref: String) async throws -> Outcome {
        let r: ConfirmResponse = try await call("POST", "/checkout/\(gid)/confirm", body: [:])
        switch r.status {
        case "paid":
            UserDefaults.standard.removeObject(forKey: key(ref))
            return .paid
        case "failed":
            UserDefaults.standard.removeObject(forKey: key(ref))
            return .failed(r.code.map { WalletMessages.forCode($0, nil) } ?? "Payment didn't go through. Try again.")
        default:
            return .pending
        }
    }

    private static func key(_ ref: String) -> String { "raverse.gateway.\(ref.lowercased())" }

    private static func call<T: Decodable>(_ method: String, _ path: String, body: [String: Any]) async throws -> T {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        guard AuthService.isVerifiedEmailUser(session.user),
              let root = URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? ""),
              root.scheme == "https" else {
            throw PaymentError.message("Sign in again to pay.")
        }
        var request = URLRequest(url: URL(string: root.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                                          + "/functions/v1/wallet" + path)!)
        request.httpMethod = method
        request.timeoutInterval = 25
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String ?? "", forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await PinnedSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PaymentError.message("Couldn't connect to the payment service.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let err = try? JSONDecoder().decode(ErrorBody.self, from: data)
            switch err?.code {
            case "ORDER_ALREADY_PAID": throw PaymentError.alreadyPaid
            case "PRICE_MISMATCH": throw PaymentError.message("The price changed. Go back and try again. You have not been charged.")
            case "SOLD_OUT": throw PaymentError.message("This pass just sold out. You have not been charged.")
            default:
                throw PaymentError.message(WalletMessages.forCode(err?.code, err?.message ?? "Payment could not be started.")
                                           + " You have not been charged.")
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

