import CryptoKit
import Foundation
import LocalAuthentication
import Security

// The Rave Tokens wallet protocol, byte-for-byte the same as Android (core/wallet/QrPayload.kt, Cbor.kt,
// Base45.kt, DeviceKeyManager.kt) and the `wallet` / `till` Edge Functions:
//
//   qr     = "RVR1:" + Base45(CBOR([v, eid, wid, kid, ctr, amt, ts, sig]))
//   signed = CBOR([v, eid, wid, kid, ctr, amt, ts])       sig = raw 64-byte r||s, low-S, ECDSA P-256 / SHA-256
//
// Never use the QR string or signature as a dedupe key (ECDSA is malleable); key on (kid, ctr).

enum Cbor {
    static let maxSafeInt: UInt64 = 9_007_199_254_740_991

    enum Item {
        case uint(UInt64)
        case bytes(Data)
        case array([Item])
    }

    static func encode(_ item: Item) -> Data {
        var out = Data()
        write(&out, item)
        return out
    }

    private static func write(_ out: inout Data, _ item: Item) {
        switch item {
        case .uint(let v): head(&out, 0, v)
        case .bytes(let b): head(&out, 2, UInt64(b.count)); out.append(b)
        case .array(let items): head(&out, 4, UInt64(items.count)); items.forEach { write(&out, $0) }
        }
    }

    /// Shortest-form head, as Android writes it (decoding is canonical, so both sides sign the same bytes).
    private static func head(_ out: inout Data, _ major: UInt8, _ v: UInt64) {
        precondition(v <= maxSafeInt, "cbor: value out of range")
        let mt = major << 5
        func be(_ n: Int) { for shift in stride(from: n - 1, through: 0, by: -1) { out.append(UInt8((v >> (UInt64(shift) * 8)) & 0xff)) } }
        switch v {
        case 0..<24: out.append(mt | UInt8(v))
        case 24...0xff: out.append(mt | 24); be(1)
        case 0x100...0xffff: out.append(mt | 25); be(2)
        case 0x10000...0xffff_ffff: out.append(mt | 26); be(4)
        default: out.append(mt | 27); be(8)
        }
    }
}

enum Base45 {
    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:")

    static func encode(_ bytes: Data) -> String {
        let b = [UInt8](bytes)
        var s = ""
        var i = 0
        while i + 1 < b.count {
            let n = Int(b[i]) << 8 | Int(b[i + 1])
            s.append(alphabet[n % 45]); s.append(alphabet[n / 45 % 45]); s.append(alphabet[n / 2025])
            i += 2
        }
        if i < b.count {
            let n = Int(b[i])
            s.append(alphabet[n % 45]); s.append(alphabet[n / 45])
        }
        return s
    }
}

/// QR payload v1. All integers are in 0…2^53−1 and `amt >= 1`.
struct QrPayload {
    static let prefix = "RVR1:"
    let eid: UInt64
    let wid: UUID
    let kid: UInt64
    let ctr: UInt64
    let amt: UInt64
    let ts: UInt64
    let v: UInt64 = 1

    private var items: [Cbor.Item] {
        let u = wid.uuid
        let wb = Data([u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7, u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15])
        return [.uint(v), .uint(eid), .bytes(wb), .uint(kid), .uint(ctr), .uint(amt), .uint(ts)]
    }

    /// The exact bytes that are signed: CBOR array(7).
    var signedBytes: Data { Cbor.encode(.array(items)) }

    func qr(signature: Data) -> String {
        precondition(signature.count == 64, "qr: signature must be 64 bytes")
        return Self.prefix + Base45.encode(Cbor.encode(.array(items + [.bytes(signature)])))
    }
}

/// Low-S normalisation: returns r || (s > n/2 ? n − s : s). Both verify; only low-S is ever emitted.
enum EcdsaLowS {
    // P-256 group order n, big-endian.
    private static let n: [UInt8] = [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84, 0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51,
    ]
    // floor(n / 2)
    private static let halfN: [UInt8] = [
        0x7F, 0xFF, 0xFF, 0xFF, 0x80, 0x00, 0x00, 0x00, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0xDE, 0x73, 0x7D, 0x56, 0xD3, 0x8B, 0xCF, 0x42, 0x79, 0xDC, 0xE5, 0x61, 0x7E, 0x31, 0x92, 0xA8,
    ]

    static func normalize(_ raw: Data) -> Data {
        precondition(raw.count == 64)
        let r = [UInt8](raw.prefix(32))
        let s = [UInt8](raw.suffix(32))
        guard s.lexicographicallyPrecedes(halfN) || s == halfN else {
            // n − s (both 32-byte big-endian, n > s).
            var out = [UInt8](repeating: 0, count: 32)
            var borrow = 0
            for i in stride(from: 31, through: 0, by: -1) {
                var d = Int(n[i]) - Int(s[i]) - borrow
                borrow = d < 0 ? 1 : 0
                if d < 0 { d += 256 }
                out[i] = UInt8(d)
            }
            return Data(r + out)
        }
        return raw
    }
}

/// The payer's signing key: P-256 in the Secure Enclave when the device has one (else the Keychain), used
/// only after Face ID / Touch ID / passcode. The private key never leaves the device.
@MainActor
enum PayerKey {
    private static let account = "ravers_wallet_v1"

    /// 65-byte uncompressed public key, or nil when no key exists.
    static func publicKeyRaw() -> Data? {
        (try? load(context: nil))?.publicKey
    }

    /// Creates a new key, replacing any old one, and returns its public key.
    static func generate() throws -> Data {
        delete()
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                          [.privateKeyUsage, .userPresence], &error) else {
            throw error!.takeRetainedValue() as Error
        }
        let blob: Data
        let pub: Data
        if SecureEnclave.isAvailable {
            let k = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            blob = k.dataRepresentation
            pub = k.publicKey.x963Representation
        } else {
            // Simulator / no Secure Enclave: a software key kept in the Keychain (still device-only).
            let k = P256.Signing.PrivateKey()
            blob = k.rawRepresentation
            pub = k.publicKey.x963Representation
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
            kSecAttrService as String: "in.ravers.wallet", kSecValueData as String: blob,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrLabel as String: SecureEnclave.isAvailable ? "se" : "sw",
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return pub
    }

    static func delete() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                       kSecAttrService as String: "in.ravers.wallet"] as CFDictionary)
    }

    /// Asks for Face ID / Touch ID / passcode, then signs. Returns the 64-byte low-S raw signature.
    static func sign(_ bytes: Data, reason: String) async throws -> Data {
        let context = LAContext()
        context.localizedReason = reason
        if !SecureEnclave.isAvailable {
            // The software key has no hardware gate, so ask explicitly.
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        }
        guard let key = try load(context: context) else { throw WalletError.keyMissing }
        return EcdsaLowS.normalize(try key.signer(bytes))
    }

    /// A signature for the registration proof (no user prompt beyond the key's own).
    static func signPop(_ message: String) async throws -> Data {
        try await sign(Data(message.utf8), reason: "Set up Rave Tokens on this device")
    }

    private struct Loaded {
        let publicKey: Data
        let signer: (Data) throws -> Data
    }

    private static func load(context: LAContext?) throws -> Loaded? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
            kSecAttrService as String: "in.ravers.wallet", kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
        ]
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let dict = out as? [String: Any], let blob = dict[kSecValueData as String] as? Data else { return nil }
        let label = dict[kSecAttrLabel as String] as? String
        if label == "se" {
            let k = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
            return Loaded(publicKey: k.publicKey.x963Representation) { try k.signature(for: $0).rawRepresentation }
        }
        let k = try P256.Signing.PrivateKey(rawRepresentation: blob)
        return Loaded(publicKey: k.publicKey.x963Representation) { try k.signature(for: $0).rawRepresentation }
    }
}

enum WalletError: LocalizedError {
    case keyMissing, clockNotSynced, notReady(String), server(String)
    var errorDescription: String? {
        switch self {
        case .keyMissing: "Set up Rave Tokens on this phone again."
        case .clockNotSynced: "Connect to the internet once so your QR has the right time."
        case .notReady(let m), .server(let m): m
        }
    }
}

/// Server-corrected time. Anchored to the device's uptime, so changing the phone's clock doesn't move it;
/// it needs one server answer after each restart.
@MainActor
enum ServerClock {
    private static var anchor: (serverMs: Double, uptime: TimeInterval)?

    static func sync(serverTimeMs: Int64?) {
        guard let ms = serverTimeMs else { return }
        anchor = (Double(ms), ProcessInfo.processInfo.systemUptime)
    }

    static var nowSeconds: UInt64? {
        guard let a = anchor else { return nil }
        let ms = a.serverMs + (ProcessInfo.processInfo.systemUptime - a.uptime) * 1000
        return UInt64(ms / 1000)
    }
}

// MARK: - Decoding (till and admin checks, Android QrPayload.parse)

extension Base45 {
    /// Nil for a string that isn't valid Base45.
    static func decode(_ text: String) -> Data? {
        let lookup = Dictionary(uniqueKeysWithValues: Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:").enumerated().map { ($1, $0) })
        let chars = Array(text)
        guard chars.count % 3 != 1 else { return nil }
        var out = Data()
        var i = 0
        while i < chars.count {
            let n = min(3, chars.count - i)
            var value = 0
            var factor = 1
            for j in 0..<n {
                guard let d = lookup[chars[i + j]] else { return nil }
                value += d * factor
                factor *= 45
            }
            if n == 3 {
                guard value <= 0xffff else { return nil }
                out.append(UInt8(value >> 8)); out.append(UInt8(value & 0xff))
            } else {
                guard value <= 0xff else { return nil }
                out.append(UInt8(value))
            }
            i += n
        }
        return out
    }
}

extension Cbor {
    /// Decodes the subset the QR uses (uint, bytes, array). Nil on anything else or trailing bytes.
    static func decode(_ data: Data) -> Item? {
        let b = [UInt8](data)
        var i = 0
        func read(_ depth: Int) -> Item? {
            guard depth < 4, i < b.count else { return nil }
            let major = b[i] >> 5
            let info = b[i] & 0x1f
            i += 1
            var v: UInt64
            switch info {
            case 0..<24: v = UInt64(info)
            case 24, 25, 26, 27:
                let n = 1 << Int(info - 24)
                guard i + n <= b.count else { return nil }
                v = 0
                for k in 0..<n { v = v << 8 | UInt64(b[i + k]) }
                i += n
            default: return nil
            }
            switch major {
            case 0: return .uint(v)
            case 2:
                guard v <= UInt64(b.count - i) else { return nil }
                let bytes = Data(b[i..<(i + Int(v))])
                i += Int(v)
                return .bytes(bytes)
            case 4:
                guard v <= 16 else { return nil }
                var items: [Item] = []
                for _ in 0..<v { guard let item = read(depth + 1) else { return nil }; items.append(item) }
                return .array(items)
            default: return nil
            }
        }
        guard let item = read(0), i == b.count else { return nil }
        return item
    }
}

extension QrPayload {
    /// Parses a scanned "RVR1:" code (format only; the signature is checked by the server). Nil when malformed.
    static func parse(_ qr: String) -> QrPayload? {
        let text = qr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(prefix), let raw = Base45.decode(String(text.dropFirst(prefix.count))),
              case .array(let items)? = Cbor.decode(raw), items.count == 8 else { return nil }
        func uint(_ i: Int) -> UInt64? { if case .uint(let v) = items[i] { return v }; return nil }
        guard uint(0) == 1, let eid = uint(1), case .bytes(let w) = items[2], w.count == 16,
              let kid = uint(3), let ctr = uint(4), let amt = uint(5), let ts = uint(6),
              case .bytes(let sig) = items[7], sig.count == 64 else { return nil }
        let u = [UInt8](w)
        let wid = UUID(uuid: (u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]))
        return QrPayload(eid: eid, wid: wid, kid: kid, ctr: ctr, amt: amt, ts: ts)
    }
}
