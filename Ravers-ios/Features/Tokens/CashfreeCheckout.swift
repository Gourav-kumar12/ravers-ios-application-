import Foundation
#if canImport(CashfreePG)
import CashfreePG
import CashfreePGCoreSDK
import UIKit
#endif

/// Thin async wrapper around Cashfree's native iOS checkout (`CFWebCheckoutPayment`).
///
/// Integration steps performed elsewhere:
///   • Swift Package `https://github.com/cashfree/core-ios-sdk.git` → product `CashfreePG`
///   • `Info.plist` → `LSApplicationQueriesSchemes` (so UPI apps like GPay/PhonePe show)
///
/// The backend (`token-topup`) already creates the order and returns the
/// `payment_session_id`; here we only present the checkout and wait for the
/// customer to finish. Crediting is still confirmed server-side (webhook +
/// `checkTopupPayment`) — a completed SDK flow is never treated as proof of payment.
@MainActor
final class CashfreeCheckout: NSObject {
    static let shared = CashfreeCheckout()

    enum CheckoutError: LocalizedError {
        case sdkUnavailable
        case presenterUnavailable
        case cancelled
        var errorDescription: String? {
            switch self {
            case .sdkUnavailable: return "In-app payments are unavailable in this build."
            case .presenterUnavailable: return "Couldn't open the payment screen. Try again."
            case .cancelled:      return "Payment was cancelled."
            }
        }
    }

    /// True when the Cashfree package is linked into the build.
    var isAvailable: Bool {
        #if canImport(CashfreePG)
        return true
        #else
        return false
        #endif
    }

    private var continuation: CheckedContinuation<Void, Error>?

    private override init() {
        super.init()
        #if canImport(CashfreePG)
        CFPaymentGatewayService.getInstance().setCallback(self)
        #endif
    }

    /// Presents the native checkout sheet and resolves once the customer completes
    /// the flow (still verify server-side). Throws on error or cancellation.
    /// - Parameters:
    ///   - orderID: Cashfree order id, i.e. `topup.cashfreeOrderID` (`rt-<uuid>`).
    ///   - paymentSessionID: Cashfree `payment_session_id` from the created top-up.
    ///   - sandbox: `true` for TEST keys, `false` for production.
    func pay(orderID: String, paymentSessionID: String, sandbox: Bool) async throws {
        #if canImport(CashfreePG)
        // A previous checkout that never reported back (e.g. the sheet was dismissed
        // without an SDK callback, or a failed presentation) would otherwise wedge
        // every future payment at the guard below. Abandon the stale one and start clean.
        if continuation != nil { finish(throwing: CheckoutError.cancelled) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            do {
                let session = try CFSession.CFSessionBuilder()
                    .setOrderID(orderID)
                    .setPaymentSessionId(paymentSessionID)
                    .setEnvironment(sandbox ? .SANDBOX : .PRODUCTION)
                    .build()
                let paymentBuilder = CFWebCheckoutPayment.CFWebCheckoutPaymentBuilder()
                let payment = try paymentBuilder
                    .setSession(session)
                    .build()
                guard let presenter = Self.topMostViewController() else {
                    throw CheckoutError.presenterUnavailable
                }
                try CFPaymentGatewayService.getInstance().doPayment(payment, viewController: presenter)
            } catch {
                self.finish(throwing: error)
            }
        }
        #else
        throw CheckoutError.sdkUnavailable
        #endif
    }

    #if canImport(CashfreePG)
    /// The controller actually on screen. The checkout flow is itself a presented
    /// sheet, so presenting on the window's root (which is already presenting that
    /// sheet) silently fails — we must present on the top-most presented controller.
    private static func topMostViewController() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
    #endif

    private func finish(throwing error: Error? = nil) {
        guard let cont = continuation else { return }
        continuation = nil
        if let error { cont.resume(throwing: error) } else { cont.resume() }
    }
}

#if canImport(CashfreePG)
extension CashfreeCheckout: CFResponseDelegate {
    // The customer finished the payment; the merchant must verify it (we do, via
    // checkTopupPayment against our backend). Treat this as "flow complete".
    nonisolated func verifyPayment(order_id: String) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func onError(_ error: CFErrorResponse, order_id: String) {
        let message = error.message ?? "Payment was not completed."
        Task { @MainActor in self.finish(throwing: TokenError.message(message)) }
    }
}
#endif
