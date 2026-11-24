import Foundation
import CryptoKit
import Security

enum TokenCrypto {
    static func verify(_ text: String, signature: String, publicKey: String) throws {
        guard let keyData = Data(base64Encoded: publicKey), let sig = Data(base64Encoded: signature) else {
            throw TokenError.message("Invalid wallet signature.")
        }
        let key = try P256.Signing.PublicKey(derRepresentation: keyData)
        let value = try P256.Signing.ECDSASignature(rawRepresentation: sig)
        guard key.isValidSignature(value, for: Data(text.utf8)) else {
            throw TokenError.message("Wallet signature could not be verified.")
        }
    }
    static func verifyDocument<T: Decodable>(_ document: TokenDocument, type: T.Type, key: String) throws -> T {
        try verify(document.payload, signature: document.signature, publicKey: key)
        return try document.value(type)
    }
    static func identity(_ document: TokenDocument, key: String, project: String, at date: Date = .now) throws -> TokenIdentity {
        let value = try verifyDocument(document, type: TokenIdentity.self, key: key)
        guard value.version == 1, value.kind == "identity", value.project == project,
              UUID(uuidString: value.user_id) != nil, UUID(uuidString: value.receiver_id) != nil,
              UUID(uuidString: value.device_id) != nil, (1...80).contains(value.display_name.count),
              value.expires_at > Int64(date.timeIntervalSince1970) else {
            throw TokenError.message("This Receive QR has expired or belongs to another Ravers project. Ask the receiver to refresh it online.")
        }
        return value
    }
    static func payment(_ packet: TokenPacket, issuerKey: String, project: String, at date: Date = .now, requireReceipt: Bool) throws -> TokenPayment {
        let sender = try identity(packet.sender, key: issuerKey, project: project, at: date)
        let receiver = try identity(packet.recipient, key: issuerKey, project: project, at: date)
        let allowance = try verifyDocument(packet.allowance, type: TokenAllowance.self, key: issuerKey)
        let payment = try verifyDocument(packet.transfer, type: TokenPayment.self, key: sender.public_key)
        let now = Int64(date.timeIntervalSince1970)
        guard payment.version == 1, payment.kind == "payment", payment.project == project,
              allowance.version == 1, allowance.kind == "allowance", allowance.project == project,
              allowance.expires_at > now, allowance.redeem_until > now, allowance.received_expires_at > now,
              (1...1_000_000).contains(payment.amount), payment.amount <= allowance.amount,
              (1...Int(Int32.max)).contains(payment.sequence), !payment.event_id.isEmpty,
              payment.event_id.utf8.count <= 500,
              [payment.id, payment.wallet_id, payment.allowance_id].allSatisfy({ UUID(uuidString: $0) != nil }),
              sender.user_id != receiver.user_id,
              payment.sender_id == sender.user_id, payment.recipient_id == receiver.user_id,
              payment.sender_device_id == sender.device_id, payment.recipient_device_id == receiver.device_id,
              payment.allowance_id == allowance.id, payment.wallet_id == allowance.wallet_id,
              payment.event_id == allowance.event_id, allowance.user_id == sender.user_id,
              allowance.device_id == sender.device_id else {
            throw TokenError.message("The payment does not match its event, amount or offline allowance.")
        }
        if requireReceipt {
            guard let receipt = packet.receipt else { throw TokenError.message("Waiting for the receiver's acknowledgment.") }
            try verify(packet.receiptMessage, signature: receipt, publicKey: receiver.public_key)
        }
        return payment
    }
    static func proofMessage(nonce: String, device: String) -> String { "ravers-token-proof-v1|\(nonce)|\(device)" }
}

@MainActor
protocol TokenDeviceSigning {
    var deviceID: String { get }
    var publicKey: String { get }
    func sign(_ text: String) throws -> String
}

extension TokenDeviceSigning {
    func document<T: Encodable>(_ value: T) throws -> TokenDocument {
        let payload = try JSONEncoder().encode(value).base64EncodedString()
        return TokenDocument(payload: payload, signature: try sign(payload))
    }
}

@MainActor
final class TokenDeviceKeys: TokenDeviceSigning {
    private let key: P256.Signing.PrivateKey
    let deviceID: String
    let userID: String
    private let service: String
    var publicKey: String { key.publicKey.derRepresentation.base64EncodedString() }

    init(userID: String, namespace: String = "") throws {
        self.userID = userID
        service = "app.ravers.token-device.v1" + namespace
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: userID,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            let saved = try JSONDecoder().decode(SavedKey.self, from: data)
            key = try P256.Signing.PrivateKey(rawRepresentation: saved.secret)
            deviceID = saved.deviceID
        } else if status == errSecItemNotFound {
            let created = P256.Signing.PrivateKey()
            let device = TokenProtocol.identifier()
            let encoded = try JSONEncoder().encode(SavedKey(deviceID: device, secret: created.rawRepresentation))
            var insert = query
            insert.removeValue(forKey: kSecReturnData as String)
            insert.removeValue(forKey: kSecMatchLimit as String)
            insert[kSecValueData as String] = encoded
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw TokenError.message("Couldn't securely set up this wallet device.") }
            key = created; deviceID = device
        } else {
            throw TokenError.message("Unlock your device to access the token wallet.")
        }
    }
    func sign(_ text: String) throws -> String { try key.signature(for: Data(text.utf8)).rawRepresentation.base64EncodedString() }
    func document<T: Encodable>(_ value: T) throws -> TokenDocument {
        let payload = try JSONEncoder().encode(value).base64EncodedString()
        return TokenDocument(payload: payload, signature: try sign(payload))
    }
    private struct SavedKey: Codable { let deviceID: String; let secret: Data }
}
