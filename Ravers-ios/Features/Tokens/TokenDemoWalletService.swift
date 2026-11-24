#if DEBUG
import Foundation
import CryptoKit

/// Local test credits only. This public, deterministic TEST issuer and its
/// demo.ravers.local project are never accepted by the production backend.
/// All demo keys/files are separate from the live wallet and excluded from backup.
@MainActor
final class TokenDemoWalletService: TokenWalletServicing {
    let project = "demo.ravers.local"
    let isDemo = true
    static let eventID = "ravers-local-demo-v1"
    private let userID: String
    private let signer: any TokenDeviceSigning
    private let name: String
    private let file: URL
    private let issuer: P256.Signing.PrivateKey
    private var ledger: DemoLedger

    private struct DemoConfirmation: Codable { let record: TokenServerTransfer; let packet: TokenPacket }
    private struct DemoLedger: Codable {
        let userID: String
        let deviceID: String
        var granted = false
        var wallets: [TokenAccount] = []
        var allowances: [TokenSignedAllowance] = []
        var confirmations: [DemoConfirmation] = []
    }

    init(userID: String, signer: any TokenDeviceSigning, displayName: String, directory: URL? = nil) throws {
        self.userID = userID; self.signer = signer
        name = String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        issuer = try P256.Signing.PrivateKey(rawRepresentation: Data((1...32).map { UInt8($0) }))
        let directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Raverse/DemoTokenBackend", isDirectory: true)
        file = directory.appendingPathComponent(userID + "-" + signer.deviceID).appendingPathExtension("json")
        if FileManager.default.fileExists(atPath: file.path) {
            ledger = try JSONDecoder().decode(DemoLedger.self, from: Data(contentsOf: file))
            guard ledger.userID == userID, ledger.deviceID == signer.deviceID else { throw TokenError.message("Demo wallet belongs to another test device.") }
        } else { ledger = DemoLedger(userID: userID, deviceID: signer.deviceID) }
    }

    static func makeStore(userID: String, displayName: String) throws -> TokenWalletStore {
        guard let id = UUID(uuidString: userID) else { throw TokenError.message("Sign in to try demo tokens.") }
        let keys = try TokenDeviceKeys(userID: userID, namespace: ".demo")
        let backend = try TokenDemoWalletService(userID: userID, signer: keys, displayName: displayName)
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Raverse/DemoTokenJournal", isDirectory: true)
        return TokenWalletStore(userID: id, service: backend,
            persistence: TokenJournalStore(directory: folder, namespace: ".demo"), signer: keys, observeNetwork: false)
    }

    func grantDemoTokens() async throws {
        guard !ledger.granted else { return } // Tapping Test again never tops up twice.
        var next = ledger
        let expiry = Date(timeIntervalSince1970: Double(Int64(Date.now.addingTimeInterval(7 * 86400).timeIntervalSince1970)))
        next.wallets.append(TokenAccount(id: Self.id("initial|" + userID + signer.deviceID), user_id: userID,
            event_id: Self.eventID, event_name: "Demo event · local test", ticket_id: nil, kind: "demo",
            balance: 200, reserved: 0, expires_at: expiry))
        next.granted = true
        try save(next)
    }

    func bootstrap(deviceID: String, publicKey: String) async throws -> TokenBootstrap {
        guard deviceID == signer.deviceID, publicKey == signer.publicKey else { throw TokenError.message("Wrong demo device.") }
        try refresh()
        let identity = TokenIdentity(version: 1, kind: "identity", project: project, user_id: userID,
            receiver_id: Self.id("receiver|" + userID), device_id: deviceID, public_key: publicKey,
            display_name: name.isEmpty ? "Demo Raver" : name, expires_at: Int64(Date.now.timeIntervalSince1970) + 30 * 86400)
        return TokenBootstrap(issuer_key: issuer.publicKey.derRepresentation.base64EncodedString(),
            identity: try document(identity), snapshot: TokenSnapshot(wallets: ledger.wallets,
                allowances: ledger.allowances.filter { ($0.value?.redeem_until ?? 0) > Int64(Date.now.timeIntervalSince1970) },
                transfers: ledger.confirmations.map(\.record)))
    }

    func reserve(_ request: TokenReserveRequest, deviceID: String) async throws -> TokenSignedAllowance {
        guard deviceID == signer.deviceID else { throw TokenError.message("Wrong demo device.") }
        if let existing = ledger.allowances.first(where: { $0.value?.id == request.id }), let value = existing.value {
            guard value.wallet_id == request.walletID, value.amount == request.amount else { throw TokenError.message("Demo reservation changed.") }
            return existing
        }
        try refresh()
        guard let index = ledger.wallets.firstIndex(where: { $0.id == request.walletID }),
              (1...500).contains(request.amount), ledger.wallets[index].available() >= request.amount else {
            throw TokenError.message("Not enough available demo tokens.")
        }
        let wallet = ledger.wallets[index]
        let expires = min(Int64(wallet.expires_at.timeIntervalSince1970), Int64(Date.now.timeIntervalSince1970) + 86400)
        let value = TokenAllowance(version: 1, kind: "allowance", project: project, id: request.id,
            user_id: userID, device_id: deviceID, wallet_id: wallet.id, event_id: Self.eventID, amount: request.amount,
            expires_at: expires, redeem_until: expires + 48 * 3600,
            received_expires_at: Int64(wallet.expires_at.timeIntervalSince1970))
        let allowance = TokenSignedAllowance(document: try document(value), spent: 0)
        var next = ledger
        next.wallets[index] = Self.account(wallet, balance: wallet.balance, reserved: wallet.reserved + request.amount)
        next.allowances.append(allowance)
        try save(next)
        return allowance
    }

    func settle(_ packet: TokenPacket) async throws -> TokenServerTransfer {
        let raw = try packet.payment()
        guard raw.sender_id == userID || raw.recipient_id == userID else { throw TokenError.message("This demo transfer belongs to another account.") }
        if let existing = ledger.confirmations.first(where: { $0.record.id == raw.id }) {
            guard existing.packet == packet else { throw TokenError.message("Demo transfer ID was reused.") }
            return existing.record
        }
        let allowance = try packet.allowance.value(TokenAllowance.self)
        let verificationTime = Date(timeIntervalSince1970: Double(min(Int64(Date.now.timeIntervalSince1970), allowance.expires_at - 1)))
        let payment = try TokenCrypto.payment(packet, issuerKey: issuer.publicKey.derRepresentation.base64EncodedString(),
            project: project, at: verificationTime, requireReceipt: true)
        guard payment.event_id == Self.eventID, allowance.redeem_until > Int64(Date.now.timeIntervalSince1970),
              allowance.received_expires_at > Int64(Date.now.timeIntervalSince1970) else { throw TokenError.message("These demo credits expired.") }
        guard !ledger.confirmations.contains(where: {
            guard let existing = try? $0.packet.payment() else { return false }
            return existing.allowance_id == payment.allowance_id && existing.sequence == payment.sequence
        }) else { throw TokenError.message("Duplicate demo sequence.") }
        var next = ledger
        if payment.sender_id == userID {
            guard let index = next.wallets.firstIndex(where: { $0.id == payment.wallet_id }),
                  let reserved = next.allowances.firstIndex(where: { $0.value?.id == payment.allowance_id }),
                  next.allowances[reserved].spent + payment.amount <= allowance.amount else { throw TokenError.message("Demo allowance already used.") }
            let wallet = next.wallets[index]
            guard wallet.balance >= payment.amount, wallet.reserved >= payment.amount else { throw TokenError.message("Insufficient demo credits.") }
            next.wallets[index] = Self.account(wallet, balance: wallet.balance - payment.amount, reserved: wallet.reserved - payment.amount)
            next.allowances[reserved].spent += payment.amount
        } else {
            let totalReceived = next.confirmations.compactMap { try? $0.packet.payment() }
                .filter { $0.allowance_id == payment.allowance_id }.reduce(0) { $0 + $1.amount }
            guard totalReceived + payment.amount <= allowance.amount else { throw TokenError.message("Demo allowance already used.") }
            let expiry = Date(timeIntervalSince1970: Double(allowance.received_expires_at))
            if let index = next.wallets.firstIndex(where: { $0.expires_at == expiry && $0.kind == "received" }) {
                let wallet = next.wallets[index]
                next.wallets[index] = Self.account(wallet, balance: wallet.balance + payment.amount, reserved: wallet.reserved)
            } else {
                next.wallets.append(TokenAccount(id: Self.id("received|" + userID + String(allowance.received_expires_at)), user_id: userID,
                    event_id: Self.eventID, event_name: "Demo event · local test", ticket_id: nil, kind: "received",
                    balance: payment.amount, reserved: 0, expires_at: expiry))
            }
        }
        let record = TokenServerTransfer(id: payment.id, sender_id: payment.sender_id, recipient_id: payment.recipient_id,
            event_id: payment.event_id, amount: payment.amount, status: "confirmed", reason: nil, created_at: .now)
        next.confirmations.append(DemoConfirmation(record: record, packet: packet))
        try save(next)
        return record
    }

    private func refresh() throws {
        var next = ledger
        let now = Int64(Date.now.timeIntervalSince1970)
        for index in next.wallets.indices {
            let wallet = next.wallets[index]
            let oldHeld = next.allowances.filter { $0.value?.wallet_id == wallet.id && ($0.value?.redeem_until ?? 0) <= now }
                .reduce(0) { $0 + max(0, ($1.value?.amount ?? 0) - $1.spent) }
            let reserved = max(0, wallet.reserved - oldHeld)
            next.wallets[index] = Self.account(wallet, balance: wallet.expires_at > .now ? wallet.balance : reserved, reserved: reserved)
        }
        next.allowances.removeAll { ($0.value?.redeem_until ?? 0) <= now }
        try save(next)
    }
    private func document<T: Encodable>(_ value: T) throws -> TokenDocument {
        let payload = try JSONEncoder().encode(value).base64EncodedString()
        return TokenDocument(payload: payload, signature: try issuer.signature(for: Data(payload.utf8)).rawRepresentation.base64EncodedString())
    }
    private func save(_ next: DemoLedger) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = directory; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #if os(iOS)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        #endif
        ledger = next
    }
    private static func account(_ value: TokenAccount, balance: Int, reserved: Int) -> TokenAccount {
        TokenAccount(id: value.id, user_id: value.user_id, event_id: value.event_id, event_name: value.event_name,
                     ticket_id: value.ticket_id, kind: value.kind, balance: balance, reserved: reserved, expires_at: value.expires_at)
    }
    private static func id(_ text: String) -> String {
        var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x40; bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let chars = Array(hex)
        return String(chars[0..<8]) + "-" + String(chars[8..<12]) + "-" + String(chars[12..<16]) + "-" + String(chars[16..<20]) + "-" + String(chars[20..<32])
    }
}
#endif
