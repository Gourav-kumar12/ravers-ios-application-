//
//  SquadBluetooth.swift
//  Offline Groups over Bluetooth LE: the radio iPhone and Android phones share, so group members on
//  either can chat with no internet. Same mesh protocol as Multipeer (SquadMesh), carried in frames over
//  one GATT service. Byte-for-byte spec, shared with Android: docs/offline-groups-protocol.md.
//
//  Every phone is both a peripheral (advertises the service, receives writes, sends notifications) and a
//  central (scans, connects). Only the phone with the smaller node id connects, so a pair opens one link.
//  The first frame each way is "hi" with the group tags: no shared group, no link (as with Multipeer).
//  After that SquadMesh does the challenge, proof of account and catch-up, exactly as over Wi-Fi.
//

@preconcurrency import CoreBluetooth
import Foundation

/// Framing over a Bluetooth byte stream: [type 1 byte][length 4 bytes big endian][payload].
nonisolated enum SquadFrames {
    static let hi: UInt8 = 1
    static let data: UInt8 = 2
    static let bye: UInt8 = 3
    static let maxPayload = 460_000

    static func frame(_ type: UInt8, _ payload: Data = Data()) -> Data {
        let n = UInt32(payload.count)
        var out = Data([type, UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)])
        out.append(payload)
        return out
    }

    /// Joins chunks back into frames.
    struct Reader {
        private var buffer = Data()

        /// Adds received bytes; returns the frames now complete, or nil if the stream is broken (close the link).
        mutating func push(_ bytes: Data) -> [(type: UInt8, payload: Data)]? {
            buffer.append(bytes)
            var out: [(type: UInt8, payload: Data)] = []
            while buffer.count >= 5 {
                let s = buffer.startIndex
                let len = Int(buffer[s + 1]) << 24 | Int(buffer[s + 2]) << 16 | Int(buffer[s + 3]) << 8 | Int(buffer[s + 4])
                guard len <= SquadFrames.maxPayload else { return nil }
                guard buffer.count >= 5 + len else { break }
                out.append((buffer[s], Data(buffer[(s + 5)..<(s + 5 + len)])))
                buffer = Data(buffer[(s + 5 + len)...])
            }
            return out
        }
    }

    /// The first frame: who I am on the air and my group tags.
    struct Hi: Codable, Equatable {
        var v: Int
        var n: String
        var t: String
    }

    static func isNode(_ s: String) -> Bool { s.count == 8 && s.allSatisfy { $0.isHexDigit && !$0.isUppercase } }

    /// The other phone's node id from its advertisement: Android sends it as service data, iPhone in its name.
    static func node(serviceData: Data?, localName: String?) -> String? {
        if let d = serviceData, d.count >= 4 {
            return d.prefix(4).map { String(format: "%02x", $0) }.joined()
        }
        if let name = localName?.lowercased(), name.hasPrefix("rg") {
            let n = String(name.dropFirst(2))
            if isNode(n) { return n }
        }
        return nil
    }
}

@MainActor
final class SquadBluetooth: NSObject, SquadTransport {
    static let service = CBUUID(string: "F88B0001-3C25-415C-960B-FB446A4A4658")
    static let rx = CBUUID(string: "F88B0002-3C25-415C-960B-FB446A4A4658")
    static let tx = CBUUID(string: "F88B0003-3C25-415C-960B-FB446A4A4658")
    private static let maxCentralLinks = 6
    private static let maxQueuedBytes = 2_000_000

    let rank = 1
    let node: String = (0..<4).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()

    private unowned let mesh: SquadMesh
    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var txCharacteristic: CBMutableCharacteristic?
    private var running = false
    private var tried: [UUID: Date] = [:]
    /// Node ids learned from "hi", for phones whose advert doesn't show one.
    private var learned: [UUID: String] = [:]

    private final class Link {
        let id: String
        let isCentral: Bool
        var node: String?
        var reader = SquadFrames.Reader()
        var outbox: [Data] = []
        var current = Data()
        var offset = 0
        var accepted = false
        var closing = false
        var peripheral: CBPeripheral?
        var rx: CBCharacteristic?
        var central: CBCentral?

        init(id: String, isCentral: Bool) { self.id = id; self.isCentral = isCentral }

        var queued: Int { outbox.reduce(current.count - offset) { $0 + $1.count } }
        var hasBytes: Bool { offset < current.count || !outbox.isEmpty }

        /// The next chunk to send (not yet consumed).
        func peek(_ limit: Int) -> Data? {
            if offset >= current.count {
                guard !outbox.isEmpty else { return nil }
                // Small frames (text, hello, catch-up lists) go before a photo still waiting.
                let i = outbox.firstIndex { $0.count < 4096 } ?? 0
                current = outbox.remove(at: i)
                offset = 0
            }
            let end = min(current.count, offset + max(20, limit))
            return current.subdata(in: offset..<end)
        }

        func consumed(_ n: Int) { offset += n }
    }

    private var links: [String: Link] = [:]

    init(mesh: SquadMesh) { self.mesh = mesh }

    // MARK: SquadTransport

    func start() {
        guard !running else { return }
        running = true
        // Created on first use, so the Bluetooth prompt only appears for people in a group.
        if centralManager == nil { centralManager = CBCentralManager(delegate: self, queue: nil) }
        if peripheralManager == nil { peripheralManager = CBPeripheralManager(delegate: self, queue: nil) }
        if centralManager?.state == .poweredOn { scan() }
        if peripheralManager?.state == .poweredOn { publish() }
    }

    func stop() {
        running = false
        centralManager?.stopScan()
        peripheralManager?.stopAdvertising()
        peripheralManager?.removeAllServices()
        txCharacteristic = nil
        for link in links.values { if let p = link.peripheral { centralManager?.cancelPeripheralConnection(p) } }
        links = [:]
        tried = [:]
        learned = [:]
    }

    func refresh() {
        guard running else { return }
        let old = Date.now.addingTimeInterval(-60)
        tried = tried.filter { $0.value > old }
        if centralManager?.state == .poweredOn, centralManager?.isScanning == false { scan() }
    }

    func send(_ data: Data, on id: String) -> Bool {
        guard let link = links[id], link.accepted, !link.closing, link.queued + data.count <= Self.maxQueuedBytes else { return false }
        enqueue(SquadFrames.frame(SquadFrames.data, data), on: link)
        return true
    }

    func close(_ id: String) {
        guard let link = links[id] else { return }
        shut(link, tellThem: true)
    }

    // MARK: Links

    private func enqueue(_ frame: Data, on link: Link) {
        link.outbox.append(frame)
        pump(link)
    }

    /// Sends as many chunks as the radio will take now; the rest go when it says it's ready.
    private func pump(_ link: Link) {
        if link.isCentral {
            guard let p = link.peripheral, let rx = link.rx, p.state == .connected else { return }
            let max = p.maximumWriteValueLength(for: .withoutResponse)
            while p.canSendWriteWithoutResponse, let chunk = link.peek(max) {
                p.writeValue(chunk, for: rx, type: .withoutResponse)
                link.consumed(chunk.count)
            }
        } else {
            guard let pm = peripheralManager, let tx = txCharacteristic, let c = link.central else { return }
            while let chunk = link.peek(c.maximumUpdateValueLength) {
                guard pm.updateValue(chunk, for: tx, onSubscribedCentrals: [c]) else { return }   // full: wait for ready
                link.consumed(chunk.count)
            }
        }
    }

    private func opened(_ link: Link) {
        let hi = SquadFrames.Hi(v: 1, n: node, t: mesh.currentTags().joined(separator: ","))
        guard let payload = try? JSONEncoder().encode(hi) else { return }
        enqueue(SquadFrames.frame(SquadFrames.hi, payload), on: link)
    }

    private func received(_ bytes: Data, on link: Link) {
        guard !link.closing else { return }
        guard let frames = link.reader.push(bytes) else { return shut(link, tellThem: true) }
        for frame in frames where !link.closing {
            switch frame.type {
            case SquadFrames.hi:
                guard !link.accepted, let hi = try? JSONDecoder().decode(SquadFrames.Hi.self, from: frame.payload),
                      SquadFrames.isNode(hi.n), hi.n != node, mesh.sharesGroup(hi.t) else { return shut(link, tellThem: true) }
                link.node = hi.n
                if link.isCentral, let p = link.peripheral { learned[p.identifier] = hi.n }
                // Two links to the same phone: both keep the one whose central has the smaller node id.
                if let other = links.values.first(where: { $0 !== link && $0.accepted && $0.node == hi.n }) {
                    if centralNode(link) > centralNode(other) { return shut(link, tellThem: false) }
                    shut(other, tellThem: false)
                }
                link.accepted = true
                mesh.connected(link.id, via: self)
            case SquadFrames.data:
                guard link.accepted else { return shut(link, tellThem: true) }
                mesh.received(frame.payload, on: link.id)
            case SquadFrames.bye:
                return shut(link, tellThem: false)
            default:
                continue   // a newer frame type: ignore
            }
        }
    }

    private func centralNode(_ link: Link) -> String { link.isCentral ? node : (link.node ?? "") }

    /// Ends a link. A central disconnects; a peripheral can't, so it says bye and stops listening.
    private func shut(_ link: Link, tellThem: Bool) {
        guard !link.closing else { return }
        link.closing = true
        if link.accepted { mesh.disconnected(link.id) }
        link.accepted = false
        if link.isCentral {
            links[link.id] = nil
            if let p = link.peripheral { centralManager?.cancelPeripheralConnection(p) }
        } else {
            if tellThem {
                link.outbox = [SquadFrames.frame(SquadFrames.bye)]
                link.current = Data(); link.offset = 0
                pump(link)
            }
            let id = link.id
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if self?.links[id] === link { self?.links[id] = nil }
            }
        }
    }

    private func gone(_ id: String) {
        guard let link = links.removeValue(forKey: id) else { return }
        if link.accepted { mesh.disconnected(id) }
    }

    // MARK: Central side

    private func scan() {
        guard running else { return }
        centralManager?.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    fileprivate func discovered(_ p: CBPeripheral, _ ad: [String: Any]) {
        guard running else { return }
        let serviceData = (ad[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[Self.service]
        let theirs = SquadFrames.node(serviceData: serviceData, localName: ad[CBAdvertisementDataLocalNameKey] as? String)
            ?? learned[p.identifier]
        // The smaller node connects. If the advert doesn't show a node, connect anyway: "hi" then keeps one link.
        if let theirs, node >= theirs { return }
        let id = "ble:c:" + p.identifier.uuidString
        guard links[id] == nil, theirs == nil || !links.values.contains(where: { $0.node == theirs }),
              links.values.filter(\.isCentral).count < Self.maxCentralLinks,
              (tried[p.identifier] ?? .distantPast) < Date.now.addingTimeInterval(-10) else { return }
        tried[p.identifier] = .now
        let link = Link(id: id, isCentral: true)
        link.peripheral = p
        link.node = theirs
        links[id] = link
        p.delegate = self
        centralManager?.connect(p)
        // CoreBluetooth never gives up on a connection by itself.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, let l = self.links[id], l === link, !l.accepted, l.rx == nil else { return }
            self.links[id] = nil
            self.centralManager?.cancelPeripheralConnection(p)
        }
    }

    private func centralLink(_ p: CBPeripheral) -> Link? { links["ble:c:" + p.identifier.uuidString] }
}

// MARK: - CoreBluetooth delegates (main queue)

extension SquadBluetooth: CBCentralManagerDelegate, CBPeripheralDelegate, CBPeripheralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            if central.state == .poweredOn { scan() } else {
                for link in links.values where link.isCentral { gone(link.id) }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated { discovered(peripheral, advertisementData) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard centralLink(peripheral) != nil else {
                central.cancelPeripheralConnection(peripheral)
                return
            }
            peripheral.discoverServices([Self.service])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { gone("ble:c:" + peripheral.identifier.uuidString) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { gone("ble:c:" + peripheral.identifier.uuidString) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let s = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
                centralManager?.cancelPeripheralConnection(peripheral)
                return
            }
            peripheral.discoverCharacteristics([Self.rx, Self.tx], for: s)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard let link = centralLink(peripheral),
                  let rx = service.characteristics?.first(where: { $0.uuid == Self.rx }),
                  let tx = service.characteristics?.first(where: { $0.uuid == Self.tx }) else {
                centralManager?.cancelPeripheralConnection(peripheral)
                return
            }
            link.rx = rx
            peripheral.setNotifyValue(true, for: tx)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let link = centralLink(peripheral), characteristic.uuid == Self.tx else { return }
            if characteristic.isNotifying { opened(link) } else { centralManager?.cancelPeripheralConnection(peripheral) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.tx, let value = characteristic.value, let link = centralLink(peripheral) else { return }
            received(value, on: link)
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated { if let link = centralLink(peripheral) { pump(link) } }
    }

    // Peripheral side

    fileprivate func publish() {
        guard running, let pm = peripheralManager, txCharacteristic == nil else { return }
        let rx = CBMutableCharacteristic(type: Self.rx, properties: [.write, .writeWithoutResponse], value: nil, permissions: [.writeable])
        let tx = CBMutableCharacteristic(type: Self.tx, properties: [.notify], value: nil, permissions: [.readable])
        let service = CBMutableService(type: Self.service, primary: true)
        service.characteristics = [rx, tx]
        txCharacteristic = tx
        pm.removeAllServices()
        pm.add(service)
    }

    nonisolated func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            if peripheral.state == .poweredOn { txCharacteristic = nil; publish() } else {
                txCharacteristic = nil
                for link in links.values where !link.isCentral { gone(link.id) }
            }
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard running, error == nil else { txCharacteristic = nil; return }
            peripheral.startAdvertising([CBAdvertisementDataLocalNameKey: "rg" + node,
                                         CBAdvertisementDataServiceUUIDsKey: [Self.service]])
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        MainActor.assumeIsolated {
            guard running, characteristic.uuid == Self.tx else { return }
            let id = "ble:p:" + central.identifier.uuidString
            if let old = links[id] { gone(old.id) }
            let link = Link(id: id, isCentral: false)
            link.central = central
            links[id] = link
            opened(link)
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        MainActor.assumeIsolated { gone("ble:p:" + central.identifier.uuidString) }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        MainActor.assumeIsolated {
            for r in requests where r.characteristic.uuid == Self.rx {
                if let link = links["ble:p:" + r.central.identifier.uuidString], let value = r.value { received(value, on: link) }
            }
            if let first = requests.first { peripheral.respond(to: first, withResult: .success) }
        }
    }

    nonisolated func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated { for link in links.values where !link.isCentral { pump(link) } }
    }
}
