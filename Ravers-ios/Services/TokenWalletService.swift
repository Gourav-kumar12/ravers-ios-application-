import Foundation
import Supabase

@MainActor
final class TokenWalletService: TokenWalletServicing {
    let userID: UUID
    var project: String { URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? "")?.host ?? "" }
    init(userID: UUID) { self.userID = userID }
    func bootstrap(deviceID: String, publicKey: String) async throws -> TokenBootstrap {
        try await call(BootstrapRequest(device_id: deviceID, public_key: publicKey))
    }
    func reserve(_ request: TokenReserveRequest, deviceID: String) async throws -> TokenSignedAllowance {
        try await call(ReserveRequest(device_id: deviceID, wallet_id: request.walletID, amount: request.amount, request_id: request.id))
    }
    func settle(_ packet: TokenPacket) async throws -> TokenServerTransfer { try await call(SettleRequest(packet: packet)) }

    private func call<Input: Encodable, Output: Decodable>(_ input: Input) async throws -> Output {
        let client = try SupabaseManager.shared.makeClient()
        let session = try await client.auth.session
        guard session.user.id == userID, AuthService.isVerifiedEmailUser(session.user),
              let root = URL(string: Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? ""), root.scheme == "https" else {
            throw TokenError.message("Sign in again to sync your token wallet.")
        }
        var request = URLRequest(url: root.appendingPathComponent("functions/v1/token-wallet"))
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Bundle.main.infoDictionary?["SUPABASE_ANON_KEY"] as? String ?? "", forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(input)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard client.auth.currentUser?.id == userID else { throw TokenError.message("Your account changed. Open the wallet again.") }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let detail = try? JSONDecoder().decode(ServerError.self, from: data)
            throw TokenError.message(detail?.error ?? "The token service isn't available. Try again when connected.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { value in
            let text = try value.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: text) else { throw TokenError.message("The token service returned an invalid date.") }
            return date
        }
        return try decoder.decode(Output.self, from: data)
    }
    private struct ServerError: Decodable { let error: String }
    private struct BootstrapRequest: Encodable { let action = "bootstrap"; let device_id: String; let public_key: String }
    private struct ReserveRequest: Encodable { let action = "reserve"; let device_id: String; let wallet_id: String; let amount: Int; let request_id: String }
    private struct SettleRequest: Encodable { let action = "settle"; let packet: TokenPacket }
}
