//
//  NearbyIdentity.swift
//  Proves who a nearby phone belongs to.
//
//  Each account on each phone has a P-256 signing key (Secure Enclave when there is one, else a software
//  key in the Keychain; this device only). Its public key is registered on the server while online
//  (`nearby_key_register`), and phones download the keys of people they've met (`nearby_keys`).
//  Offline, a hello card, a like and every chat message must be signed with the claimed account's key:
//    * hello  - signed over a fresh random challenge from the receiving phone, so it can't be replayed;
//    * like   - signed over sender and receiver;
//    * message- signed over sender, receiver, id, time and text, so it can't be redirected or changed.
//
//  Signed text (portable; Android must build the same bytes):
//    "RVNEAR2" then, for each field, "|" + <UTF-8 byte count> + ":" + <field>.
//  Keys: public = base64(65-byte X9.63 point), signature = base64(64-byte raw r||s).
//

import CryptoKit
import Foundation
import Security

protocol NearbySigning: AnyObject {
    /// base64 of the 65-byte uncompressed public key.
    var publicKey: String { get }
    /// base64 raw (r||s) signature, or nil if the key can't sign right now.
    func sign(_ text: String) -> String?
}

enum NearbyProof {
    static func text(_ fields: [String]) -> String {
        "RVNEAR2" + fields.map { "|\($0.utf8.count):\($0)" }.joined()
    }

    static func list(_ values: [String]) -> String { text(values) }

    static func photoDigest(_ photo: Data?) -> String {
        guard let photo else { return "" }
        return Data(SHA256.hash(data: photo)).base64EncodedString()
    }

    static func verify(_ text: String, signature: String?, publicKey: String) -> Bool {
        guard let signature, let sig = Data(base64Encoded: signature), sig.count == 64,
              let raw = Data(base64Encoded: publicKey), raw.count == 65,
              let key = try? P256.Signing.PublicKey(x963Representation: raw),
              let value = try? P256.Signing.ECDSASignature(rawRepresentation: sig) else { return false }
        return key.isValidSignature(value, for: Data(text.utf8))
    }

    static func nonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
        }
        return Data(bytes).base64EncodedString()
    }
}

/// A software key held in memory (tests, and the fallback when the Keychain refuses).
final class NearbySoftwareKey: NearbySigning {
    private let key: P256.Signing.PrivateKey
    init(_ key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) { self.key = key }
    var publicKey: String { key.publicKey.x963Representation.base64EncodedString() }
    func sign(_ text: String) -> String? {
        (try? key.signature(for: Data(text.utf8)))?.rawRepresentation.base64EncodedString()
    }
}

/// The phone's nearby key for one account, kept in the Keychain (this device only, no Face ID prompt:
/// it only says "this is me", it can't move money).
final class NearbyDeviceKey: NearbySigning {
    private enum Kind { case enclave(SecureEnclave.P256.Signing.PrivateKey), software(P256.Signing.PrivateKey) }
    private let kind: Kind

    private static let service = "in.ravers.nearby"

    /// Loads this account's key, creating it the first time.
    static func load(userID: String) -> NearbySigning {
        let account = "nearby_v1.\(userID.lowercased())"
        if let saved = read(account), let key = decode(saved) { return key }
        let made: NearbyDeviceKey
        let blob: Data
        let label: String
        if SecureEnclave.isAvailable, let k = try? SecureEnclave.P256.Signing.PrivateKey() {
            made = NearbyDeviceKey(kind: .enclave(k)); blob = k.dataRepresentation; label = "se"
        } else {
            let k = P256.Signing.PrivateKey()
            made = NearbyDeviceKey(kind: .software(k)); blob = k.rawRepresentation; label = "sw"
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecValueData as String: blob, kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
        _ = SecItemAdd(query as CFDictionary, nil)   // if saving fails, the key still works for this launch
        return made
    }

    private init(kind: Kind) { self.kind = kind }

    private static func read(_ account: String) -> (Data, String)? {
        var out: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true,
            kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ] as CFDictionary, &out)
        guard status == errSecSuccess, let item = out as? [String: Any],
              let data = item[kSecValueData as String] as? Data else { return nil }
        return (data, item[kSecAttrLabel as String] as? String ?? "sw")
    }

    private static func decode(_ saved: (Data, String)) -> NearbyDeviceKey? {
        if saved.1 == "se" {
            return (try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: saved.0)).map { .init(kind: .enclave($0)) }
        }
        return (try? P256.Signing.PrivateKey(rawRepresentation: saved.0)).map { .init(kind: .software($0)) }
    }

    var publicKey: String {
        switch kind {
        case .enclave(let k): k.publicKey.x963Representation.base64EncodedString()
        case .software(let k): k.publicKey.x963Representation.base64EncodedString()
        }
    }

    func sign(_ text: String) -> String? {
        let data = Data(text.utf8)
        switch kind {
        case .enclave(let k): return (try? k.signature(for: data))?.rawRepresentation.base64EncodedString()
        case .software(let k): return (try? k.signature(for: data))?.rawRepresentation.base64EncodedString()
        }
    }
}
