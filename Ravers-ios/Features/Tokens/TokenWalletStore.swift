import Foundation
import Observation
import Network

@MainActor
@Observable
final class TokenWalletStore {
    let userID: String
    private(set) var journal: TokenJournal
    private(set) var isLoading = false
    private(set) var isPreparing = false
    private(set) var errorMessage: String?
    private(set) var lastSynced: Date?
    private(set) var storageAvailable = true
    private let service: any TokenWalletServicing
    private let persistence: any TokenJournalPersisting
    private let keys: (any TokenDeviceSigning)?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var reloadRequested = false
    var wallets: [TokenAccount] { journal.snapshot.wallets }
    var project: String { service.project }
    var isDemo: Bool { service.isDemo }
    var deviceID: String? { keys?.deviceID }
    var identity: TokenIdentity? { try? receiverIdentity() }
    var receiveQR: String? { journal.identity.flatMap { try? TokenProtocol.qr($0) } }
    var transfers: [TokenLocalTransfer] { journal.transfers.sorted { $0.createdAt > $1.createdAt } }

    init(userID: UUID, service: any TokenWalletServicing,
         persistence: (any TokenJournalPersisting)? = nil, signer: (any TokenDeviceSigning)? = nil,
         observeNetwork: Bool = true) {
        let user = userID.uuidString.lowercased()
        self.userID = user
        self.service = service
        self.persistence = persistence ?? TokenJournalStore()
        journal = TokenJournal(userID: user)
        do {
            keys = try signer ?? TokenDeviceKeys(userID: user)
        } catch {
            keys = nil
            errorMessage = error.localizedDescription
            storageAvailable = false
        }
        do { journal = try self.persistence.load(userID: user) ?? journal }
        catch { storageAvailable = false; errorMessage = "Couldn't read saved token records. Offline sending is locked. \(error.localizedDescription)" }
        if observeNetwork {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor [weak self] in await self?.load() }
            }
            monitor.start(queue: DispatchQueue(label: "app.ravers.token-connectivity"))
            self.monitor = monitor
        }
    }

    deinit { monitor?.cancel() }

    private func save(_ next: TokenJournal) throws {
        guard storageAvailable else { throw TokenError.message("Offline wallet storage is unavailable. Contact support before resetting it.") }
        try persistence.save(next)
        journal = next
    }
    func receiverIdentity() throws -> TokenIdentity {
        guard storageAvailable, let document = journal.identity, let issuer = journal.issuerKey, let keys else {
            throw TokenError.message("Connect to the internet once to activate your Receive QR.")
        }
        let value = try TokenCrypto.identity(document, key: issuer, project: project)
        guard value.user_id == userID, value.device_id == keys.deviceID, value.public_key == keys.publicKey else {
            throw TokenError.message("This Receive QR belongs to a different wallet device.")
        }
        return value
    }
    func addDemoTokens() async throws {
        guard service.isDemo else { throw TokenError.message("Use the demo wallet to load test credits.") }
        try await service.grantDemoTokens()
        await load()
    }
    func recipient(from qr: String) throws -> (TokenDocument, TokenIdentity) {
        _ = try receiverIdentity()
        guard let issuer = journal.issuerKey else { throw TokenError.message("Activate your wallet online first.") }
        let document = try TokenProtocol.identity(from: qr)
        let value = try TokenCrypto.identity(document, key: issuer, project: project)
        guard value.user_id != userID else { throw TokenError.message("You can't send tokens to your own account.") }
        return (document, value)
    }
    func signProof(nonce: String, device: String) throws -> String {
        let identity = try receiverIdentity()
        guard UUID(uuidString: nonce) != nil, device == identity.device_id, let keys else {
            throw TokenError.message("This Bluetooth connection belongs to another receiver.")
        }
        return try keys.sign(TokenCrypto.proofMessage(nonce: nonce, device: device))
    }

    func load() async {
        guard storageAvailable, let keys else { return }
        if isLoading || isPreparing { reloadRequested = true; return }
        isLoading = true
        defer {
            isLoading = false
            if reloadRequested {
                reloadRequested = false
                Task { await load() }
            }
        }
        do {
            // An uncertain reservation is retried with its original ID, never
            // replaced with another reservation that could lock the funds twice.
            if let request = journal.reserveRequest {
                let saved = try await service.reserve(request, deviceID: keys.deviceID)
                try applyAllowance(saved, request: request)
            }
            var pendingError: String?
            for entry in journal.transfers where entry.state == .delivered && entry.packet.receipt != nil {
                do {
                    let saved = try await service.settle(entry.packet)
                    try apply(saved)
                } catch { pendingError = error.localizedDescription }
            }
            let result = try await service.bootstrap(deviceID: keys.deviceID, publicKey: keys.publicKey)
            let identity = try TokenCrypto.identity(result.identity, key: result.issuer_key, project: project)
            guard identity.user_id == userID, identity.device_id == keys.deviceID, identity.public_key == keys.publicKey,
                  result.snapshot.wallets.allSatisfy({ $0.user_id == userID }) else {
                throw TokenError.message("The token service returned a different account.")
            }
            for signed in result.snapshot.allowances {
                let value = try TokenCrypto.verifyDocument(signed.document, type: TokenAllowance.self, key: result.issuer_key)
                guard value.user_id == userID, value.device_id == keys.deviceID, value.project == project,
                      value.kind == "allowance", value.version == 1, (1...1_000_000).contains(value.amount),
                      (0...value.amount).contains(signed.spent) else { throw TokenError.message("Invalid offline allowance.") }
            }
            var next = journal
            next.issuerKey = result.issuer_key; next.identity = result.identity; next.snapshot = result.snapshot
            for saved in result.snapshot.transfers {
                if let index = next.transfers.firstIndex(where: { $0.id == saved.id }) {
                    next.transfers[index].state = saved.status == "confirmed" ? .confirmed : .rejected
                    next.transfers[index].reason = saved.reason
                }
            }
            try save(next)
            errorMessage = pendingError
            lastSynced = .now
        } catch { errorMessage = error.localizedDescription }
    }

    func prepareOffline(walletID: String, amountText: String) async throws {
        guard !isPreparing, !isLoading, let keys else { throw TokenError.message("Your wallet is updating. Try again in a moment.") }
        _ = try receiverIdentity()
        let amount = try TokenProtocol.amount(amountText)
        guard let wallet = wallets.first(where: { $0.id == walletID }), amount <= wallet.available() else {
            throw TokenError.message("Not enough available tokens in this event wallet.")
        }
        isPreparing = true
        defer {
            isPreparing = false
            if reloadRequested {
                reloadRequested = false
                Task { await load() }
            }
        }
        let request: TokenReserveRequest
        if let previous = journal.reserveRequest {
            guard previous.walletID == walletID && previous.amount == amount else {
                throw TokenError.message("Refresh to finish your previous offline preparation before changing the amount.")
            }
            request = previous
        } else {
            request = TokenReserveRequest(id: TokenProtocol.identifier(), walletID: walletID, amount: amount)
            var next = journal; next.reserveRequest = request
            try save(next)
        }
        let saved = try await service.reserve(request, deviceID: keys.deviceID)
        try applyAllowance(saved, request: request)
        // Refresh the server balance so prepared funds aren't also shown as online available.
        isPreparing = false
        await load()
    }
    private func applyAllowance(_ signed: TokenSignedAllowance, request: TokenReserveRequest) throws {
        guard let issuer = journal.issuerKey, let keys else { throw TokenError.message("Refresh your wallet online.") }
        let value = try TokenCrypto.verifyDocument(signed.document, type: TokenAllowance.self, key: issuer)
        guard value.id == request.id, value.wallet_id == request.walletID, value.amount == request.amount,
              value.user_id == userID, value.device_id == keys.deviceID,
              value.project == project, value.version == 1, value.kind == "allowance" else {
            throw TokenError.message("Offline preparation couldn't be verified.")
        }
        var next = journal
        next.snapshot.allowances.removeAll { $0.value?.id == value.id }
        next.snapshot.allowances.append(signed)
        next.reserveRequest = nil
        try save(next)
    }

    // The maximum single-allowance payment. Allowances aren't silently combined.
    func offlineAvailable(walletID: String, at date: Date = .now) -> Int {
        journal.snapshot.allowances.compactMap { signed -> Int? in
            guard let allowance = signed.value, allowance.wallet_id == walletID,
                  allowance.expires_at > Int64(date.timeIntervalSince1970) else { return nil }
            return remaining(signed)
        }.max() ?? 0
    }
    private func remaining(_ signed: TokenSignedAllowance) -> Int {
        guard let allowance = signed.value else { return 0 }
        let committed = journal.transfers.compactMap { try? $0.packet.payment() }
            .filter { $0.sender_id == userID && $0.allowance_id == allowance.id }.reduce(0) { $0 + $1.amount }
        return max(0, allowance.amount - max(signed.spent, committed))
    }
    func preparePayment(recipient: TokenDocument, walletID: String, amountText: String) throws -> TokenPacket {
        let own = try receiverIdentity()
        guard let issuer = journal.issuerKey, let keys, let ownDocument = journal.identity else { throw TokenError.message("Activate your wallet online.") }
        let receiver = try TokenCrypto.identity(recipient, key: issuer, project: project)
        let amount = try TokenProtocol.amount(amountText)
        guard receiver.user_id != userID, let wallet = wallets.first(where: { $0.id == walletID }), wallet.expires_at > .now else {
            throw TokenError.message("Choose an active event wallet and another recipient.")
        }
        // Retry the same uncertain payment after an interrupted connection.
        if let existing = journal.transfers.first(where: {
            guard $0.state == .prepared, let value = try? $0.packet.payment() else { return false }
            return value.recipient_device_id == receiver.device_id && value.wallet_id == walletID && value.amount == amount
        }) { return existing.packet }
        guard let signed = journal.snapshot.allowances.first(where: {
            guard let value = $0.value else { return false }
            return value.wallet_id == walletID && value.expires_at > Int64(Date.now.timeIntervalSince1970) && remaining($0) >= amount
        }), let allowance = signed.value else {
            throw TokenError.message("Prepare an offline allowance large enough for this payment while connected.")
        }
        let sequence = (journal.transfers.compactMap { try? $0.packet.payment() }
            .filter { $0.sender_id == userID && $0.allowance_id == allowance.id }.map(\.sequence).max() ?? 0) + 1
        let payment = TokenPayment(project: project, id: TokenProtocol.identifier(), sender_id: userID,
            recipient_id: receiver.user_id, sender_device_id: own.device_id, recipient_device_id: receiver.device_id,
            wallet_id: walletID, event_id: wallet.event_id, allowance_id: allowance.id, amount: amount, sequence: sequence)
        let packet = TokenPacket(sender: ownDocument, recipient: recipient, allowance: signed.document,
                                 transfer: try keys.document(payment))
        _ = try TokenCrypto.payment(packet, issuerKey: issuer, project: project, requireReceipt: false)
        var next = journal
        next.transfers.append(TokenLocalTransfer(id: payment.id, packet: packet, state: .prepared, createdAt: .now))
        try save(next) // Must succeed before any BLE transmission or balance change.
        return packet
    }

    func receive(_ packet: TokenPacket) throws -> String {
        guard let keys, let issuer = journal.issuerKey else { throw TokenError.message("Activate your token wallet online first.") }
        let raw = try packet.payment()
        guard raw.recipient_id == userID, raw.recipient_device_id == keys.deviceID else {
            throw TokenError.message("This payment is addressed to another wallet.")
        }
        if let previous = journal.transfers.first(where: { $0.id == raw.id }) {
            var before = previous.packet; before.receipt = nil
            var after = packet; after.receipt = nil
            guard before == after, let receipt = previous.packet.receipt else { throw TokenError.message("Transfer ID was reused with different details.") }
            return receipt
        }
        let payment = try TokenCrypto.payment(packet, issuerKey: issuer, project: project, requireReceipt: false)
        let related = journal.transfers.compactMap { try? $0.packet.payment() }.filter { $0.allowance_id == payment.allowance_id }
        guard !related.contains(where: { $0.sequence == payment.sequence }),
              let allowance = try? packet.allowance.value(TokenAllowance.self),
              related.reduce(0, { $0 + $1.amount }) + payment.amount <= allowance.amount else {
            throw TokenError.message("This offline allowance has already been used on this device.")
        }
        let receipt = try keys.sign(packet.receiptMessage)
        var acknowledged = packet; acknowledged.receipt = receipt
        var next = journal
        next.transfers.append(TokenLocalTransfer(id: payment.id, packet: acknowledged, state: .delivered, createdAt: .now))
        try save(next)
        Task { await load() }
        return receipt
    }

    func acknowledge(id: String, receipt: String) throws {
        guard let index = journal.transfers.firstIndex(where: { $0.id == id }),
              let receiver = try? journal.transfers[index].packet.recipient.value(TokenIdentity.self) else {
            throw TokenError.message("No matching outgoing transfer.")
        }
        try TokenCrypto.verify(journal.transfers[index].packet.receiptMessage, signature: receipt, publicKey: receiver.public_key)
        var next = journal
        next.transfers[index].packet.receipt = receipt
        if next.transfers[index].state == .prepared { next.transfers[index].state = .delivered }
        try save(next)
    }
    private func apply(_ saved: TokenServerTransfer) throws {
        guard let index = journal.transfers.firstIndex(where: { $0.id == saved.id }), let payment = try? journal.transfers[index].packet.payment(),
              saved.sender_id == payment.sender_id, saved.recipient_id == payment.recipient_id,
              saved.amount == payment.amount, saved.event_id == payment.event_id else { throw TokenError.message("Server receipt did not match this transfer.") }
        var next = journal
        next.transfers[index].state = saved.status == "confirmed" ? .confirmed : .rejected
        next.transfers[index].reason = saved.reason
        try save(next)
    }
    func entry(_ id: String) -> TokenLocalTransfer? { journal.transfers.first { $0.id == id } }
}
