import Foundation
import Testing
import UIKit
@testable import Ravers_ios

/// Offline Groups: sending online and offline, and checking what nearby phones pass along.
@MainActor
struct SquadTests {
    private let me = UUID()
    private let friendID = UUID().uuidString.lowercased()
    private let friendKey = NearbySoftwareKey()
    private let groupID = UUID().uuidString.lowercased()

    private func squad(members extra: [String] = []) -> Squad {
        Squad(id: groupID, name: "Front left", inviteCode: "ABC123", partyName: nil, isOwner: true,
              members: [SquadMember(id: me.uuidString.lowercased(), name: "Me", avatarPath: nil, role: "owner"),
                        SquadMember(id: friendID, name: "Asha", avatarPath: nil, role: "member")]
                + extra.map { SquadMember(id: $0, name: "Extra", avatarPath: nil, role: "member") },
              lastMessageAt: nil, lastMessage: nil)
    }

    private func store(_ stub: SquadStub) async -> SquadStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("squads-\(UUID())", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let s = SquadStore(userID: me, identity: NearbySoftwareKey(), service: stub, root: root, watchNetwork: false, radios: false)
        await s.refresh()
        return s
    }

    /// A message as the friend's phone would sign and send it.
    private func wire(_ kind: SquadMessageKind = .text, body: String = "at the bar", from uid: String? = nil,
                      key: NearbySigning? = nil, group: String? = nil, at: Date = .now, photo: Data? = nil,
                      sticker: String? = nil, lat: Double? = nil, lng: Double? = nil) -> SquadWire {
        let author = uid ?? friendID
        let k = key ?? friendKey
        var m = SquadMessage(id: UUID().uuidString.lowercased(), groupID: group ?? groupID, senderID: author,
                             senderName: "Asha", kind: kind, body: body, sticker: sticker, lat: lat, lng: lng,
                             sentAt: Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down)), delivery: .nearby)
        m.pk = k.publicKey
        m.sig = k.sign(m.proofText(photo: photo))
        return SquadWire(m, photo: photo)!
    }

    private func jpeg() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }.jpegData(compressionQuality: 0.8)!
    }

    // MARK: - Same text as the server

    @Test func textIsCleanedLikeTheServer() {
        // community_private.clean: drop control chars except newline, btrim spaces only, then cut by code points.
        #expect(SquadText.clean("  hi\u{07}there  ", max: 100) == "hithere")
        #expect(SquadText.clean("line1\nline2", max: 100) == "line1\nline2")
        #expect(SquadText.clean("\tTab", max: 100) == "Tab")
        #expect(SquadText.clean("   ", max: 100) == nil)
        #expect(SquadText.clean("abcdef", max: 3) == "abc")
        #expect(SquadText.clean("👍🏽x", max: 2) == "👍🏽")   // 2 code points: thumbs up + skin tone
        #expect(SquadText.clean("\n hi \n", max: 100) == "\n hi \n")   // newlines are not trimmed by btrim
    }

    @Test func proofCoversEveryField() {
        let key = NearbySoftwareKey()
        var m = SquadMessage(id: UUID().uuidString.lowercased(), groupID: groupID, senderID: friendID, senderName: "A",
                             kind: .location, body: "Gate 2", lat: 19.076012, lng: 72.8777, sentAt: .now, delivery: .nearby)
        let sig = key.sign(m.proofText(photo: nil))
        #expect(NearbyProof.verify(m.proofText(photo: nil), signature: sig, publicKey: key.publicKey))
        m.lat = 19.076013
        #expect(!NearbyProof.verify(m.proofText(photo: nil), signature: sig, publicKey: key.publicKey))
        #expect(SquadMessage.coord(72.8777) == "72.877700")
    }

    @Test func wireRoundTripsWithPhoto() throws {
        let photo = jpeg()
        let w = wire(.image, body: "", photo: photo)
        let back = try #require(SquadWire.decode(try w.encoded()))
        #expect(back.photo == photo && back.message?.kind == .image && back.sig == w.sig)
        #expect(SquadWire.decode(Data(count: SquadWire.maxBytes + 1)) == nil)
    }

    @Test func photosAreShrunkUnderTheLimit() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 4000, height: 3000)).image { ctx in
            for i in 0..<200 {
                UIColor(hue: CGFloat(i) / 200, saturation: 1, brightness: 1, alpha: 1).setFill()
                ctx.fill(CGRect(x: i * 20, y: (i * 37) % 3000, width: 400, height: 300))
            }
        }.pngData()!
        let small = try #require(SquadPhoto.prepare(big))
        #expect(small.count <= SquadPhoto.maxBytes && UIImage(data: small) != nil)
    }

    // MARK: - Sending

    @Test func offlineMessageWaitsThenGoesOnlineSigned() async throws {
        let stub = SquadStub(squads: [squad()])
        let s = await store(stub)
        #expect(s.squads.map(\.id) == [groupID])
        stub.offline = true
        #expect(s.send(.text("  meet at gate 2  "), to: groupID))
        try await Task.sleep(for: .milliseconds(50))
        let waiting = try #require(s.thread(groupID).last)
        #expect(waiting.body == "meet at gate 2" && waiting.delivery == .waiting && waiting.sig != nil)

        stub.offline = false
        await s.refresh()
        #expect(s.thread(groupID).last?.delivery == .server)
        let sent = try #require(stub.sent.first)
        #expect(sent.id == waiting.id && sent.pk == waiting.pk)
        #expect(NearbyProof.verify(sent.proofText(photo: nil), signature: sent.sig, publicKey: try #require(sent.pk)))
        #expect(stub.registered.count == 1)
    }

    @Test func everyKindIsPreparedForTheServer() async throws {
        let stub = SquadStub(squads: [squad()])
        let s = await store(stub)
        #expect(s.send(.sticker("drop_fire"), to: groupID))
        #expect(!s.send(.sticker("not_a_sticker"), to: groupID))
        #expect(s.send(.location(lat: 19.07601234, lng: 72.8777, label: "Gate 2"), to: groupID))
        #expect(!s.send(.location(lat: 95, lng: 0, label: ""), to: groupID))
        #expect(s.send(.photo(jpeg(), caption: " stage "), to: groupID))
        #expect(!s.send(.text("   "), to: groupID))
        try await Task.sleep(for: .milliseconds(100))
        await s.refresh()
        let kinds = stub.sent.map(\.kind)
        #expect(Set(kinds) == [.sticker, .location, .image])
        let photo = try #require(stub.sent.first { $0.kind == .image })
        #expect(photo.mediaPath == "\(groupID)/\(photo.id).jpg" && photo.body == "stage")
        #expect(stub.uploaded[photo.mediaPath!] != nil)
        let loc = try #require(stub.sent.first { $0.kind == .location })
        #expect(loc.lat == 19.076012)
        #expect(s.latestLocations(groupID).map(\.id) == [loc.id])
    }

    // MARK: - Messages from nearby phones

    @Test func acceptsSignedMessageFromMemberOnce() async {
        let s = await store(SquadStub(squads: [squad()]))
        let w = wire()
        #expect(s.accept(w))
        #expect(!s.accept(w))   // duplicate
        let got = s.thread(groupID).last
        #expect(got?.senderName == "Asha" && got?.delivery == .nearby && !s.isMine(got!))
    }

    @Test func refusesForgedOrChangedMessages() async {
        let s = await store(SquadStub(squads: [squad()]))
        #expect(s.accept(wire()))   // pins Asha's key

        var forged = wire(); forged.sig = NearbySoftwareKey().sign("x")
        #expect(!s.accept(forged))
        var changed = wire(); changed.body = "send me money"
        #expect(!s.accept(changed))
        #expect(!s.accept(wire(key: NearbySoftwareKey())))                // someone else's key for Asha
        #expect(!s.accept(wire(from: UUID().uuidString.lowercased())))     // not a member
        #expect(!s.accept(wire(group: UUID().uuidString.lowercased())))    // not my group
        #expect(!s.accept(wire(at: .now.addingTimeInterval(3600))))        // from the future
        #expect(!s.accept(wire(body: "  padded  ")))                       // not what the server would store
        #expect(!s.accept(wire(.sticker, body: "", sticker: "Bad!")))
        #expect(!s.accept(wire(.location, body: "", lat: 120, lng: 0)))
        var swapped = wire(.image, body: "", photo: jpeg()); swapped.photo = Data(repeating: 1, count: 100)
        #expect(!s.accept(swapped))
        #expect(s.thread(groupID).count == 1)
    }

    @Test func serverKeysOverrideTheFirstKeySeen() async {
        let stub = SquadStub(squads: [squad()])
        let real = NearbySoftwareKey()
        stub.keyMap = [friendID: [real.publicKey]]
        let s = await store(stub)
        #expect(!s.accept(wire(key: NearbySoftwareKey())))
        #expect(s.accept(wire(key: real)))
    }

    @Test func acceptedPhotoIsKeptForOfflineViewing() async {
        let s = await store(SquadStub(squads: [squad()]))
        let photo = jpeg()
        let w = wire(.image, body: "", photo: photo)
        #expect(s.accept(w))
        #expect(s.photoData(w.id!) == photo)
        #expect(s.thread(groupID).last?.mediaPath == "\(groupID)/\(w.id!).jpg")
    }

    // MARK: - Phone to phone

    @Test func meshAdmitsOnlyProvenMembers() async throws {
        let s = await store(SquadStub(squads: [squad()]))
        let mesh = s.mesh
        func hello(_ uid: String, _ key: NearbySigning, peer: String, signWith: NearbySigning? = nil) throws {
            mesh.connected(peer)
            let nonce = try #require(mesh.challenge(for: peer))
            var h = SquadWire(kind: .hello, uid: uid, pk: key.publicKey)
            h.sig = (signWith ?? key).sign(h.helloText(nonce: nonce))
            mesh.received(try h.encoded(), on: peer)
        }
        try hello(UUID().uuidString.lowercased(), NearbySoftwareKey(), peer: "mc:rg-stranger")
        try hello(friendID, friendKey, peer: "ble:c:forger", signWith: NearbySoftwareKey())
        #expect(mesh.membersInRange(groupID).isEmpty)
        let asha = "ble:p:asha"
        try hello(friendID, friendKey, peer: asha)
        #expect(mesh.membersInRange(groupID) == [friendID])
        #expect(s.link(for: groupID) == .online(nearby: 1))

        // A message from the proven phone is stored.
        let w = wire()
        mesh.received(try w.encoded(), on: asha)
        #expect(s.thread(groupID).contains { $0.id == w.id })
    }

    @Test func phonesOnlyConnectWhenTheyShareAGroup() async {
        let s = await store(SquadStub(squads: [squad()]))
        let mesh = s.mesh
        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        mesh.now = { fixed }
        let hour = Int(fixed.timeIntervalSince1970 / 3600)
        let mine = SquadMesh.tag(groupID, hour: hour)
        #expect(mesh.currentTags() == [mine])
        #expect(mine.count == 10 && !mine.contains(groupID.prefix(8)))   // a hash, not the id
        #expect(mesh.sharesGroup("abc,\(mine)"))
        #expect(mesh.sharesGroup(SquadMesh.tag(groupID, hour: hour - 1)))    // a little clock skew is fine
        #expect(!mesh.sharesGroup(SquadMesh.tag(groupID, hour: hour - 5)))   // old tags don't work
        #expect(!mesh.sharesGroup(SquadMesh.tag(UUID().uuidString.lowercased(), hour: hour)))
        #expect(!mesh.sharesGroup(nil) && !mesh.sharesGroup(""))
        #expect(SquadMesh.tag(groupID, hour: hour) != SquadMesh.tag(groupID, hour: hour + 1))   // rotates hourly
    }

    @Test func catchUpSendsOnlyWhatsMissing() async throws {
        let s = await store(SquadStub(squads: [squad()]))
        #expect(s.send(.text("first"), to: groupID))
        let mine = try #require(s.thread(groupID).last)
        let peer = "mc:rg-asha"
        s.mesh.connected(peer)
        var h = SquadWire(kind: .hello, uid: friendID, pk: friendKey.publicKey)
        h.sig = friendKey.sign(h.helloText(nonce: try #require(s.mesh.challenge(for: peer))))
        s.mesh.received(try h.encoded(), on: peer)
        // The store offers the message for catch-up, and can rebuild it as a signed wire.
        let w = try #require(s.mesh.wire?(groupID, mine.id))
        #expect(w.message?.body == "first")
        #expect(NearbyProof.verify(try #require(w.message).proofText(photo: nil), signature: w.sig, publicKey: try #require(w.pk)))
    }

    // MARK: - Bluetooth (iPhone and Android)

    @Test func bluetoothFramesSurviveAnyChunking() throws {
        let big = Data((0..<70_000).map { UInt8($0 % 251) })
        let stream = SquadFrames.frame(SquadFrames.hi, Data("{\"v\":1}".utf8)) + SquadFrames.frame(SquadFrames.data, big)
            + SquadFrames.frame(SquadFrames.bye)
        for size in [1, 20, 182, 509, 100_000] {
            var reader = SquadFrames.Reader()
            var got: [(type: UInt8, payload: Data)] = []
            var i = 0
            while i < stream.count {
                let frames = reader.push(stream.subdata(in: i..<min(stream.count, i + size)))
                got += try #require(frames)
                i += size
            }
            #expect(got.map(\.type) == [1, 2, 3])
            #expect(got[1].payload == big && got[2].payload.isEmpty)
        }
        // A length over the limit breaks the link instead of buffering forever.
        var bad = SquadFrames.Reader()
        let broken = bad.push(Data([2, 0x7f, 0xff, 0xff, 0xff]))
        #expect(broken == nil)
        // Same bytes as Android writes (docs/offline-groups-protocol.md).
        #expect([UInt8](SquadFrames.frame(SquadFrames.data, Data("ab".utf8))) == [2, 0, 0, 0, 2, 0x61, 0x62])
    }

    @Test func bluetoothNodeIdsFromIPhoneAndAndroidAdverts() throws {
        #expect(SquadFrames.node(serviceData: Data([0x1a, 0x2b, 0x3c, 0x4d]), localName: "Pixel 8") == "1a2b3c4d")   // Android
        #expect(SquadFrames.node(serviceData: nil, localName: "rg0a0b0c0d") == "0a0b0c0d")                         // iPhone
        #expect(SquadFrames.node(serviceData: nil, localName: "Galaxy") == nil)
        #expect(SquadFrames.node(serviceData: nil, localName: "rgXYZ") == nil)
        let hi = SquadFrames.Hi(v: 1, n: "0a0b0c0d", t: "abc")
        #expect(try JSONDecoder().decode(SquadFrames.Hi.self, from: JSONEncoder().encode(hi)) == hi)
    }

    /// A message signed by the Android app (SquadProtocolTest.printVectorForIPhone): Kotlin JSON, Android
    /// Keystore-style DER signature turned raw r||s. The iPhone must read it and accept the signature.
    @Test func readsAndVerifiesAMessageSignedOnAndroid() throws {
        let json = #"{"kind":"msg","uid":"c3d2e1f0-1234-4567-89ab-cdef01234567","pk":"BBEr64AqnekpjyxVxdXhLgNUuGosSCDeTzUmmHyDaoilslfU1X7s5m5SKqr6K5cqhL/worG/P+kg/f3wmTO1nUQ=","sig":"ViyDC3/uHgiDCyDaTWzRUe4YEK1JMO0uOVTEfSqASsZG9PYVRjpBg4RwmOa+TuSJGYCBA2Mzc7DRqme1P/NYUQ==","group":"6f1c2b3a-1111-4222-8333-944455556666","id":"2b5e7a9c-aaaa-4bbb-8ccc-dddddddddddd","type":"location","body":"Bar 🍹","lat":-0.1234565,"lng":77.5945625,"at":1.7658002E9,"name":"Ravi"}"#
        let wire = try #require(SquadWire.decode(Data(json.utf8)))
        let m = try #require(wire.message)
        #expect(m.proofText(photo: nil) == "RVNEAR2|9:squad-msg|36:6f1c2b3a-1111-4222-8333-944455556666|36:2b5e7a9c-aaaa-4bbb-8ccc-dddddddddddd|36:c3d2e1f0-1234-4567-89ab-cdef01234567|8:location|8:Bar 🍹|0:|9:-0.123456|9:77.594562|10:1765800200|0:")
        #expect(NearbyProof.verify(m.proofText(photo: nil), signature: wire.sig, publicKey: try #require(wire.pk)))
        var changed = m
        changed.body = "Bar"
        #expect(!NearbyProof.verify(changed.proofText(photo: nil), signature: wire.sig, publicKey: try #require(wire.pk)))
    }

    @Test func memberOnTwoLinksGetsEachMessageOnceOverTheFasterOne() async throws {
        let s = await store(SquadStub(squads: [squad()]))
        let mesh = s.mesh
        let wifi = FakeTransport(rank: 0), ble = FakeTransport(rank: 1)
        mesh.start()
        func prove(_ link: String, _ t: FakeTransport) throws {
            mesh.connected(link, via: t)
            var h = SquadWire(kind: .hello, uid: friendID, pk: friendKey.publicKey)
            h.sig = friendKey.sign(h.helloText(nonce: try #require(mesh.challenge(for: link))))
            mesh.received(try h.encoded(), on: link)
        }
        try prove("ble:c:asha", ble)
        let catchUp = ble.sent.count   // challenge + inventory
        try prove("mc:rg-asha", wifi)
        #expect(mesh.membersInRange(groupID) == [friendID])
        #expect(wifi.sent.count == 1)   // challenge only: already caught up over Bluetooth
        #expect(s.send(.text("over wifi"), to: groupID))
        #expect(wifi.sent.count == 2 && ble.sent.count == catchUp)
        // Wi-Fi drops: the next message goes over Bluetooth.
        mesh.disconnected("mc:rg-asha")
        #expect(s.send(.text("over bluetooth"), to: groupID))
        #expect(ble.sent.count == catchUp + 1)
        let lastData = try #require(ble.sent.last)
        let last = try #require(SquadWire.decode(lastData))
        #expect(last.body == "over bluetooth")
        mesh.stop()
    }

    @Test func linkSaysOfflineWhenServerUnreachable() async {
        let stub = SquadStub(squads: [squad()])
        let s = await store(stub)
        #expect(s.link(for: groupID) == .online(nearby: 0))
        stub.offline = true
        await s.refresh()
        #expect(s.link(for: groupID) == .offlineAlone)
        #expect(s.squads.count == 1)   // still there offline
    }

    @Test func groupsAndChatsSurviveARestartOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("squads-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let key = NearbySoftwareKey()
        let stub = SquadStub(squads: [squad()])
        let first = SquadStore(userID: me, identity: key, service: stub, root: root, watchNetwork: false, radios: false)
        await first.refresh()
        #expect(first.accept(wire()))
        stub.offline = true
        let second = SquadStore(userID: me, identity: key, service: stub, root: root, watchNetwork: false, radios: false)
        #expect(second.squads.map(\.id) == [groupID] && second.thread(groupID).count == 1)
    }
}

@MainActor
private final class SquadStub: SquadServicing {
    var squads: [Squad]
    var offline = false
    var sent: [SquadMessage] = []
    var uploaded: [String: Data] = [:]
    var registered: [String] = []
    var keyMap: [String: [String]] = [:]

    init(squads: [Squad]) { self.squads = squads }

    private func check() throws { if offline { throw URLError(.notConnectedToInternet) } }
    func mySquads() async throws -> [Squad] { try check(); return squads }
    func create(name: String) async throws -> String { try check(); return UUID().uuidString.lowercased() }
    func join(code: String) async throws -> String { try check(); return squads[0].id }
    func leave(_ groupID: String) async throws { try check() }
    func messages(_ groupID: String, me: String) async throws -> [SquadMessage] {
        try check()
        return sent.filter { $0.groupID == groupID }.map { var m = $0; m.delivery = .server; return m }
    }
    func send(_ message: SquadMessage) async throws {
        try check()
        if !sent.contains(where: { $0.id == message.id }) { sent.append(message) }
    }
    func upload(photo: Data, path: String) async throws { try check(); uploaded[path] = photo }
    func download(path: String) async throws -> Data {
        try check()
        guard let d = uploaded[path] else { throw URLError(.fileDoesNotExist) }
        return d
    }
    func registerKey(_ publicKey: String) async throws { try check(); registered.append(publicKey) }
    func keys(_ users: [String]) async throws -> [String: [String]] { try check(); return keyMap }
}

/// Records what the mesh sends over a link.
@MainActor
private final class FakeTransport: SquadTransport {
    let rank: Int
    var sent: [Data] = []
    init(rank: Int) { self.rank = rank }
    func start() {}
    func stop() {}
    func refresh() {}
    func send(_ data: Data, on link: String) -> Bool { sent.append(data); return true }
    func close(_ link: String) {}
}
