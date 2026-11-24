import Foundation

enum TokenError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { text } else { nil } }
}

struct TokenDocument: Codable, Equatable {
    let payload: String
    let signature: String
    func value<T: Decodable>(_ type: T.Type) throws -> T {
        guard payload.utf8.count <= 24_000, let data = Data(base64Encoded: payload) else {
            throw TokenError.message("This token code is invalid.")
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

struct TokenIdentity: Codable, Equatable {
    let version: Int
    let kind: String
    let project: String
    let user_id: String
    let receiver_id: String
    let device_id: String
    let public_key: String
    let display_name: String
    let expires_at: Int64
}

struct TokenAllowance: Codable, Equatable, Identifiable {
    let version: Int
    let kind: String
    let project: String
    let id: String
    let user_id: String
    let device_id: String
    let wallet_id: String
    let event_id: String
    let amount: Int
    let expires_at: Int64
    let redeem_until: Int64
    let received_expires_at: Int64
}

struct TokenSignedAllowance: Codable, Equatable {
    let document: TokenDocument
    var spent: Int
    var value: TokenAllowance? { try? document.value(TokenAllowance.self) }
}

struct TokenPayment: Codable, Equatable, Identifiable {
    var version = 1
    var kind = "payment"
    let project: String
    let id: String
    let sender_id: String
    let recipient_id: String
    let sender_device_id: String
    let recipient_device_id: String
    let wallet_id: String
    let event_id: String
    let allowance_id: String
    let amount: Int
    let sequence: Int
}

struct TokenPacket: Codable, Equatable {
    let sender: TokenDocument
    let recipient: TokenDocument
    let allowance: TokenDocument
    let transfer: TokenDocument
    var receipt: String?
    func payment() throws -> TokenPayment { try transfer.value(TokenPayment.self) }
    var receiptMessage: String { "ravers-token-receipt-v1|\(transfer.payload)|\(transfer.signature)" }
}

struct TokenAccount: Codable, Identifiable, Equatable {
    let id: String
    let user_id: String
    let event_id: String
    let event_name: String
    let ticket_id: String?
    let kind: String
    let balance: Int
    let reserved: Int
    let expires_at: Date
    func available(at date: Date = .now) -> Int { expires_at > date ? max(0, balance - reserved) : 0 }
}

struct TokenServerTransfer: Codable, Identifiable, Equatable {
    let id: String
    let sender_id: String
    let recipient_id: String
    let event_id: String
    let amount: Int
    let status: String
    let reason: String?
    let created_at: Date
}

struct TokenSnapshot: Codable {
    var wallets: [TokenAccount] = []
    var allowances: [TokenSignedAllowance] = []
    var transfers: [TokenServerTransfer] = []
}

struct TokenBootstrap: Decodable {
    let issuer_key: String
    let identity: TokenDocument
    let snapshot: TokenSnapshot
}

@MainActor
protocol TokenWalletServicing {
    var project: String { get }
    var isDemo: Bool { get }
    func bootstrap(deviceID: String, publicKey: String) async throws -> TokenBootstrap
    func reserve(_ request: TokenReserveRequest, deviceID: String) async throws -> TokenSignedAllowance
    func settle(_ packet: TokenPacket) async throws -> TokenServerTransfer
    func grantDemoTokens() async throws
}

extension TokenWalletServicing {
    var isDemo: Bool { false }
    func grantDemoTokens() async throws { throw TokenError.message("Demo credits aren't available in the live wallet.") }
}

enum TokenTransferState: String, Codable {
    case prepared, delivered, confirmed, rejected
}

struct TokenLocalTransfer: Codable, Identifiable {
    let id: String
    var packet: TokenPacket
    var state: TokenTransferState
    var reason: String?
    let createdAt: Date
}

struct TokenReserveRequest: Codable {
    let id: String
    let walletID: String
    let amount: Int
}

struct TokenJournal: Codable {
    let userID: String
    var issuerKey: String?
    var identity: TokenDocument?
    var snapshot = TokenSnapshot()
    var transfers: [TokenLocalTransfer] = []
    var reserveRequest: TokenReserveRequest?
}

enum TokenProtocol {
    static let qrPrefix = "ravers-token:v1:"
    static let serviceUUID = "CB87B789-CEB9-4A76-83AA-C8B0C13E5501"
    static let writeUUID = "CB87B789-CEB9-4A76-83AA-C8B0C13E5502"
    static let notifyUUID = "CB87B789-CEB9-4A76-83AA-C8B0C13E5503"
    static let maxMessageBytes = 32_768
    static let encoder = JSONEncoder()
    static func identifier() -> String { UUID().uuidString.lowercased() }
    static func qr(_ identity: TokenDocument) throws -> String {
        qrPrefix + (try encoder.encode(identity)).base64EncodedString()
    }
    static func identity(from qr: String) throws -> TokenDocument {
        guard qr.hasPrefix(qrPrefix), qr.utf8.count <= 8_000,
              let data = Data(base64Encoded: String(qr.dropFirst(qrPrefix.count))) else {
            throw TokenError.message("Scan a Ravers Receive QR code.")
        }
        return try JSONDecoder().decode(TokenDocument.self, from: data)
    }
    static func amount(_ text: String) throws -> Int {
        guard !text.isEmpty, text.utf8.count <= 7,
              text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text),
              (1...1_000_000).contains(value) else {
            throw TokenError.message("Enter a whole-token amount between 1 and 1,000,000.")
        }
        return value
    }
}

// Length-prefixed framing works over BLE's variable MTUs. A frame may span many
// writes or notifications. Never use a text sentinel that may occur in a packet.
struct TokenFrameDecoder {
    private var buffer = Data()
    mutating func append(_ data: Data) throws -> [Data] {
        guard buffer.count + data.count <= TokenProtocol.maxMessageBytes + 4 else {
            buffer.removeAll(); throw TokenError.message("Bluetooth message is too large.")
        }
        buffer.append(data)
        var frames: [Data] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard (1...TokenProtocol.maxMessageBytes).contains(length) else {
                buffer.removeAll(); throw TokenError.message("Invalid Bluetooth message length.")
            }
            guard buffer.count >= length + 4 else { break }
            frames.append(Data(buffer.dropFirst(4).prefix(length)))
            buffer = Data(buffer.dropFirst(length + 4))
        }
        return frames
    }
    static func frame(_ data: Data) throws -> Data {
        guard (1...TokenProtocol.maxMessageBytes).contains(data.count) else {
            throw TokenError.message("Bluetooth message is too large.")
        }
        let length = UInt32(data.count)
        return Data([UInt8((length >> 24) & 255), UInt8((length >> 16) & 255), UInt8((length >> 8) & 255), UInt8(length & 255)]) + data
    }
}

// The wire envelope is shared with the standalone simulated BLE exchange tests.
struct TokenBLEMessage: Codable {
    let type: String
    var nonce: String?
    var device_id: String?
    var identity: TokenDocument?
    var signature: String?
    var packet: TokenPacket?
    var transfer_id: String?
    var error: String?
}
