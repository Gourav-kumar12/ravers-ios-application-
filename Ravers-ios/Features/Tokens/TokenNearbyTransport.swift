import Foundation
import Observation
@preconcurrency import CoreBluetooth

@MainActor
@Observable
final class TokenNearbyTransport: NSObject {
    private(set) var status = "Bluetooth is off."
    private(set) var isReceiving = false
    private(set) var isSending = false
    private(set) var lastReceivedID: String?
    private let store: TokenWalletStore
    private var central: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var peer: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBMutableCharacteristic?
    private var subscriber: CBCentral?
    private var incoming = TokenFrameDecoder()
    private var outgoing = Data()
    private var writeQueue: [Data] = []
    private var sendingChunkCount = 0
    private var notificationQueue = Data()
    private var target: TokenIdentity?
    private var payment: TokenPacket?
    private var challenge: String?
    private var provedPeer = false
    private var tried: Set<UUID> = []
    private var timeout: Task<Void, Never>?
    private var connectionTimeout: Task<Void, Never>?
    private var completion: CheckedContinuation<String, Error>?
    private let serviceID = CBUUID(string: TokenProtocol.serviceUUID)
    private let writeID = CBUUID(string: TokenProtocol.writeUUID)
    private let notifyID = CBUUID(string: TokenProtocol.notifyUUID)

    init(store: TokenWalletStore) { self.store = store; super.init() }

    static func requirePhysicalDevice() throws {
        #if targetEnvironment(simulator)
        throw TokenError.message("Nearby token transfers need two physical phones. The iOS Simulator can test QR and wallet logic, but cannot send over Bluetooth.")
        #endif
    }

    func startReceiving() throws {
        _ = try store.receiverIdentity()
        guard !isSending else { throw TokenError.message("Finish sending before switching to Receive.") }
        isReceiving = true
        lastReceivedID = nil
        status = "Starting Bluetooth…"
        if peripheralManager == nil { peripheralManager = CBPeripheralManager(delegate: self, queue: .main) }
        else { configurePeripheral() }
    }
    func stopReceiving() {
        isReceiving = false
        peripheralManager?.stopAdvertising()
        subscriber = nil
        notificationQueue.removeAll()
        incoming = TokenFrameDecoder()
    }
    func stop() {
        stopReceiving()
        finish(.failure(TokenError.message("Connection closed. An unacknowledged payment stays reserved; retry the same payment to check delivery.")))
    }
    func send(_ packet: TokenPacket, to recipient: TokenIdentity) async throws -> String {
        try Self.requirePhysicalDevice()
        guard !isSending else { throw TokenError.message("A token transfer is already in progress.") }
        stopReceiving()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                isSending = true
                payment = packet; target = recipient
                tried.removeAll(); provedPeer = false
                status = "Looking for \(recipient.display_name)…"
                timeout = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    self?.finish(.failure(TokenError.message("Couldn't confirm delivery. Keep both apps open with Receive enabled, then retry the same amount. Your tokens remain reserved.")))
                }
                if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
                else { scan() }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }
    private func scan() {
        guard isSending, let central else { return }
        switch central.state {
        case .poweredOn: central.scanForPeripherals(withServices: [serviceID]); status = "Keep the receiver's QR screen open nearby."
        case .unknown, .resetting: break
        case .unauthorized: finish(.failure(TokenError.message("Allow Bluetooth access in Settings to send tokens.")))
        case .unsupported: finish(.failure(TokenError.message("Bluetooth transfers need a physical device with BLE support. The iOS Simulator cannot test this connection.")))
        default: finish(.failure(TokenError.message("Turn on Bluetooth to send tokens.")))
        }
    }
    private func configurePeripheral() {
        guard isReceiving, let manager = peripheralManager else { return }
        switch manager.state {
        case .poweredOn:
            manager.removeAllServices()
            // Link encryption is required in addition to signed application
            // records. Android must use the same encrypted GATT permissions.
            let write = CBMutableCharacteristic(type: writeID, properties: [.write], value: nil, permissions: [.writeEncryptionRequired])
            let notify = CBMutableCharacteristic(type: notifyID, properties: [.notify, .notifyEncryptionRequired], value: nil, permissions: [])
            let service = CBMutableService(type: serviceID, primary: true)
            service.characteristics = [write, notify]
            notifyCharacteristic = notify
            manager.add(service)
            status = "Preparing Receive…"
        case .unauthorized: status = "Allow Bluetooth access in Settings to receive tokens."
        case .unsupported: status = "Use a physical BLE-capable phone to receive."
        case .unknown, .resetting: status = "Starting Bluetooth…"
        default: status = "Turn on Bluetooth to receive tokens."
        }
    }
    private func queueWrite(_ message: TokenBLEMessage) throws {
        let frame = try TokenFrameDecoder.frame(JSONEncoder().encode(message))
        if outgoing.isEmpty { outgoing = frame } else { writeQueue.append(frame) }
        writeNext()
    }
    private func writeNext() {
        guard let peer, let characteristic = writeCharacteristic, !outgoing.isEmpty, sendingChunkCount == 0 else { return }
        sendingChunkCount = min(outgoing.count, peer.maximumWriteValueLength(for: .withResponse))
        peer.writeValue(Data(outgoing.prefix(sendingChunkCount)), for: characteristic, type: .withResponse)
    }
    private func queueNotify(_ message: TokenBLEMessage) throws {
        guard notificationQueue.isEmpty else { throw TokenError.message("Receiver is busy. Retry the same transfer.") }
        notificationQueue = try TokenFrameDecoder.frame(JSONEncoder().encode(message))
        notifyNext()
    }
    private func notifyNext() {
        guard let manager = peripheralManager, let characteristic = notifyCharacteristic, let subscriber else { return }
        while !notificationQueue.isEmpty {
            let count = min(notificationQueue.count, subscriber.maximumUpdateValueLength)
            guard count > 0, manager.updateValue(Data(notificationQueue.prefix(count)), for: characteristic, onSubscribedCentrals: [subscriber]) else { return }
            notificationQueue.removeFirst(count)
        }
    }
    private func abandonPeer() {
        connectionTimeout?.cancel(); connectionTimeout = nil
        if let peer { central?.cancelPeripheralConnection(peer) }
        peer = nil; writeCharacteristic = nil; outgoing.removeAll(); writeQueue.removeAll(); sendingChunkCount = 0
        incoming = TokenFrameDecoder(); provedPeer = false
        scan()
    }
    private func finish(_ result: Result<String, Error>) {
        timeout?.cancel(); timeout = nil
        connectionTimeout?.cancel(); connectionTimeout = nil
        central?.stopScan()
        let continuation = completion; completion = nil
        isSending = false
        if let peer { central?.cancelPeripheralConnection(peer) }
        peer = nil; payment = nil; target = nil; challenge = nil
        writeCharacteristic = nil; outgoing.removeAll(); writeQueue.removeAll(); sendingChunkCount = 0; incoming = TokenFrameDecoder()
        switch result {
        case .success: status = "Receiver acknowledged the transfer."
        case .failure(let error): if continuation != nil { status = error.localizedDescription }
        }
        continuation?.resume(with: result)
    }
    private func receiveCentral(_ data: Data) throws {
        for frame in try incoming.append(data) {
            let message = try JSONDecoder().decode(TokenBLEMessage.self, from: frame)
            if message.type == "proof" {
                guard let target, let nonce = challenge, message.nonce == nonce,
                      let signature = message.signature, message.device_id == target.device_id else {
                    abandonPeer(); return
                }
                try TokenCrypto.verify(TokenCrypto.proofMessage(nonce: nonce, device: target.device_id), signature: signature, publicKey: target.public_key)
                provedPeer = true
                connectionTimeout?.cancel()
                guard let payment else { throw TokenError.message("No payment is prepared.") }
                status = "Sending signed payment…"
                try queueWrite(TokenBLEMessage(type: "payment", packet: payment))
            } else if message.type == "receipt" {
                guard provedPeer, let payment, let value = try? payment.payment(), message.transfer_id == value.id,
                      let receipt = message.signature else { throw TokenError.message("Unexpected Bluetooth receipt.") }
                try store.acknowledge(id: value.id, receipt: receipt)
                finish(.success(value.id))
            } else if message.type == "error" {
                throw TokenError.message(message.error ?? "Receiver couldn't accept this transfer.")
            } else { throw TokenError.message("Unsupported Bluetooth response.") }
        }
    }
    private func receivePeripheral(_ data: Data, from central: CBCentral) throws {
        guard isReceiving, subscriber?.identifier == central.identifier else { throw TokenError.message("Open Receive before accepting a payment.") }
        for frame in try incoming.append(data) {
            let message = try JSONDecoder().decode(TokenBLEMessage.self, from: frame)
            if message.type == "challenge" {
                guard let nonce = message.nonce, let device = message.device_id else { throw TokenError.message("Invalid pairing request.") }
                let signature = try store.signProof(nonce: nonce, device: device)
                try queueNotify(TokenBLEMessage(type: "proof", nonce: nonce, device_id: device, signature: signature))
            } else if message.type == "payment", let packet = message.packet {
                let receipt = try store.receive(packet)
                let value = try packet.payment()
                lastReceivedID = value.id
                status = "\(value.amount) tokens received. Verification pending."
                try queueNotify(TokenBLEMessage(type: "receipt", signature: receipt, transfer_id: value.id))
            } else { throw TokenError.message("Unsupported Bluetooth payment.") }
        }
    }
}

extension TokenNearbyTransport: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) { scan() }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isSending, peer == nil, !tried.contains(peripheral.identifier) else { return }
        if let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
           let target, name.hasPrefix("RV-") {
            let expected = "RV-" + String(target.device_id.prefix(12))
            // Advertising names may be shortened or include the full UUID on
            // Android. Discovery is only a hint; the signed challenge is binding.
            if !expected.hasPrefix(name) && !name.hasPrefix(expected) { return }
        }
        tried.insert(peripheral.identifier)
        peer = peripheral; peripheral.delegate = self
        central.stopScan(); central.connect(peripheral)
        connectionTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.abandonPeer()
        }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isSending, peer?.identifier == peripheral.identifier else { central.cancelPeripheralConnection(peripheral); return }
        peripheral.discoverServices([serviceID])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { if peer?.identifier == peripheral.identifier { abandonPeer() } }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if isSending, peer?.identifier == peripheral.identifier { abandonPeer() }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isSending, peer?.identifier == peripheral.identifier else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else { abandonPeer(); return }
        peripheral.discoverCharacteristics([writeID, notifyID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard isSending, peer?.identifier == peripheral.identifier else { return }
        guard error == nil, let write = service.characteristics?.first(where: { $0.uuid == writeID }),
              let notify = service.characteristics?.first(where: { $0.uuid == notifyID }) else { abandonPeer(); return }
        writeCharacteristic = write
        peripheral.setNotifyValue(true, for: notify)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard isSending, peer?.identifier == peripheral.identifier, characteristic.uuid == notifyID else { return }
        guard error == nil, characteristic.isNotifying, let target else { abandonPeer(); return }
        let nonce = TokenProtocol.identifier(); challenge = nonce
        do { try queueWrite(TokenBLEMessage(type: "challenge", nonce: nonce, device_id: target.device_id)) }
        catch { finish(.failure(error)) }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isSending, peer?.identifier == peripheral.identifier, characteristic.uuid == writeID else { return }
        if let error { finish(.failure(error)); return }
        guard sendingChunkCount <= outgoing.count else { return }
        outgoing.removeFirst(sendingChunkCount); sendingChunkCount = 0
        if outgoing.isEmpty, !writeQueue.isEmpty { outgoing = writeQueue.removeFirst() }
        writeNext()
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isSending, peer?.identifier == peripheral.identifier, characteristic.uuid == notifyID else { return }
        if let error { finish(.failure(error)); return }
        guard let data = characteristic.value else { return }
        do { try receiveCentral(data) }
        catch { if provedPeer { finish(.failure(error)) } else { abandonPeer() } }
    }
}

extension TokenNearbyTransport: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) { configurePeripheral() }
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard isReceiving, error == nil, let device = store.deviceID else { status = error?.localizedDescription ?? "Couldn't start Receive."; return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID], CBAdvertisementDataLocalNameKey: "RV-" + String(device.prefix(12))])
        status = "Ready. Keep this screen open while the sender scans."
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard isReceiving, subscriber == nil || subscriber?.identifier == central.identifier else { return }
        subscriber = central; incoming = TokenFrameDecoder(); notificationQueue.removeAll()
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        if subscriber?.identifier == central.identifier { subscriber = nil; incoming = TokenFrameDecoder(); notificationQueue.removeAll() }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            guard request.characteristic.uuid == writeID, request.offset == 0, let data = request.value else {
                peripheral.respond(to: request, withResult: .invalidOffset); continue
            }
            do {
                try receivePeripheral(data, from: request.central)
                peripheral.respond(to: request, withResult: .success)
            } catch {
                status = error.localizedDescription
                peripheral.respond(to: request, withResult: .unlikelyError)
                try? queueNotify(TokenBLEMessage(type: "error", error: error.localizedDescription))
                incoming = TokenFrameDecoder()
            }
        }
    }
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { notifyNext() }
}
