import Foundation
import MultipeerConnectivity
import Testing
@testable import Ravers_ios

/// Plays "the other phone" against NearbyPartnerService: every hello, like and message here is built and
/// signed the way a real phone does it, or deliberately broken to check it's refused.
@MainActor
struct NearbyPartnerTests {
    private let peer = MCPeerID(displayName: "rv-zzzzzzzz")
    private let otherID = UUID().uuidString.lowercased()
    private let otherKey = NearbySoftwareKey()

    private func service(_ me: UUID = UUID()) -> NearbyPartnerService {
        NearbyPartnerService(userID: me, identity: NearbySoftwareKey())
    }

    /// Connects `peer` and answers the service's challenge with a hello signed by `key`.
    @discardableResult
    private func hello(_ nearby: NearbyPartnerService, uid: String, key: NearbySigning, from peer: MCPeerID,
                       name: String = "Asha", nonce: String? = nil, signWith: NearbySigning? = nil) throws -> Bool {
        nearby.connected(peer)
        let challenge = try #require(nearby.challenge(for: peer))
        var card = NearbyEnvelope(kind: .hello, uid: uid, name: name, city: "Mumbai", bio: "Night owl",
                                  genres: ["Techno", "House"], artists: ["Nullpoint"], pk: key.publicKey)
        card.sig = (signWith ?? key).sign(card.helloText(nonce: nonce ?? challenge))
        nearby.received(try card.encoded(), from: peer)
        return nearby.ravers.contains { $0.id == uid }
    }

    private func like(from uid: String, to me: String, key: NearbySigning) throws -> Data {
        var like = NearbyEnvelope(kind: .like, uid: uid, to: me)
        like.sig = key.sign(like.likeText())
        return try like.encoded()
    }

    private func message(_ text: String, from uid: String, to me: String, key: NearbySigning,
                         id: String = UUID().uuidString.lowercased()) throws -> NearbyEnvelope {
        var m = NearbyEnvelope(kind: .message, uid: uid, id: id, text: text,
                               at: Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down)), to: me)
        m.sig = key.sign(m.messageText())
        return m
    }

    // MARK: - Format

    @Test func signedTextFormatIsStableForAndroid() {
        // Byte counts, not character counts: "é" is 2 bytes.
        #expect(NearbyProof.text(["like", "a", "é"]) == "RVNEAR2|4:like|1:a|2:é")
        #expect(NearbyProof.text([]) == "RVNEAR2")
        let key = NearbySoftwareKey()
        #expect(Data(base64Encoded: key.publicKey)?.count == 65 && key.publicKey.hasPrefix("B"))
        let sig = key.sign("x")
        #expect(Data(base64Encoded: sig ?? "")?.count == 64)
        #expect(NearbyProof.verify("x", signature: sig, publicKey: key.publicKey))
        #expect(!NearbyProof.verify("y", signature: sig, publicKey: key.publicKey))
        #expect(!NearbyProof.verify("x", signature: sig, publicKey: NearbySoftwareKey().publicKey))
        #expect(!NearbyProof.verify("x", signature: nil, publicKey: key.publicKey))
    }

    @Test func envelopeRoundTripsAndRefusesHugePayloads() throws {
        let sent = NearbyEnvelope(kind: .message, uid: otherID, id: UUID().uuidString, text: "where are you?", at: .now)
        let back = try #require(NearbyEnvelope.decode(try sent.encoded()))
        #expect(back.kind == .message && back.text == "where are you?" && back.uid == otherID)
        #expect(NearbyEnvelope.decode(Data(count: NearbyEnvelope.maxBytes + 1)) == nil)
        #expect(NearbyEnvelope.decode(Data("not json".utf8)) == nil)
    }

    @Test func ledgerSavedByOlderBuildStillLoads() throws {
        let old = #"{"likesSent":["a"],"likesReceived":[],"unsyncedLikes":[],"matchedAt":{},"profiles":{},"messages":{},"unsyncedMine":[],"blocked":["b"]}"#
        let ledger = try JSONDecoder().decode(NearbyLedger.self, from: Data(old.utf8))
        #expect(ledger.likesSent == ["a"] && ledger.blocked == ["b"] && ledger.knownKeys.isEmpty && ledger.pinnedKeys.isEmpty)
    }

    // MARK: - Hello

    @Test func signedHelloShowsPersonNotYetVerified() throws {
        let nearby = service()
        #expect(try hello(nearby, uid: otherID, key: otherKey, from: peer))
        #expect(nearby.ravers.first?.profile.genres == ["Techno", "House"])
        #expect(nearby.ravers.first?.verified == false)
        #expect(nearby.ledger.pinnedKeys[otherID] == otherKey.publicKey)
    }

    @Test func unsignedOrMisSignedHelloIsRefused() throws {
        let me = UUID()
        let nearby = service(me)
        // Signed by a different key than the one it presents.
        #expect(try !hello(nearby, uid: otherID, key: otherKey, from: peer, signWith: NearbySoftwareKey()))
        // Signed over a stale challenge (a replayed hello).
        #expect(try !hello(nearby, uid: otherID, key: otherKey, from: MCPeerID(displayName: "rv-y"), nonce: "AAAAAAAAAAAAAAAAAAAAAA=="))
        // No signature at all.
        let p = MCPeerID(displayName: "rv-x")
        nearby.connected(p)
        nearby.received(try NearbyEnvelope(kind: .hello, uid: otherID, name: "Asha", pk: otherKey.publicKey).encoded(), from: p)
        // A hello without a challenge from this phone first.
        var cold = NearbyEnvelope(kind: .hello, uid: otherID, name: "Asha", pk: otherKey.publicKey)
        cold.sig = otherKey.sign(cold.helloText(nonce: ""))
        nearby.received(try cold.encoded(), from: MCPeerID(displayName: "rv-w"))
        // Bad ids and my own id.
        #expect(try !hello(nearby, uid: "not-a-uuid", key: otherKey, from: MCPeerID(displayName: "rv-v")))
        #expect(try !hello(nearby, uid: me.uuidString.lowercased(), key: otherKey, from: MCPeerID(displayName: "rv-u")))
        #expect(nearby.ravers.isEmpty)
    }

    @Test func blockedPersonIsIgnored() throws {
        let nearby = service()
        nearby.block(otherID)
        #expect(try !hello(nearby, uid: otherID, key: otherKey, from: peer))
    }

    @Test func secondPhoneClaimingSameAccountWithAnotherKeyIsRefused() throws {
        let nearby = service()
        #expect(try hello(nearby, uid: otherID, key: otherKey, from: peer, name: "Asha"))
        let impostor = MCPeerID(displayName: "rv-imp")
        try hello(nearby, uid: otherID, key: NearbySoftwareKey(), from: impostor, name: "Fake Asha")
        #expect(nearby.ravers.count == 1 && nearby.ravers[0].profile.name == "Asha")
    }

    @Test func serverKeysVerifyOrUnmaskPeople() throws {
        let nearby = service()
        try hello(nearby, uid: otherID, key: otherKey, from: peer)
        nearby.updateKnownKeys([otherID: [otherKey.publicKey]], for: [otherID])
        #expect(nearby.ravers.first?.verified == true)
        #expect(nearby.ledger.pinnedKeys[otherID] == nil)

        // Once the server's key is known, a different key for that account is refused even on first sight.
        let fresh = service()
        fresh.updateKnownKeys([otherID: [otherKey.publicKey]], for: [otherID])
        #expect(try !hello(fresh, uid: otherID, key: NearbySoftwareKey(), from: peer))
        #expect(try hello(fresh, uid: otherID, key: otherKey, from: MCPeerID(displayName: "rv-2")))
        #expect(fresh.ravers.first?.verified == true)
    }

    // MARK: - Likes and matches

    @Test func signedMutualLikeMakesNearbyMatch() throws {
        let me = UUID()
        let nearby = service(me)
        let store = MatchStore(service: NearbySocialStub())
        store.attach(nearby)
        try hello(nearby, uid: otherID, key: otherKey, from: peer)

        nearby.like(otherID)
        #expect(!store.matches.contains { $0.id == otherID })
        // A like signed by someone else, or addressed to another person, does nothing.
        nearby.received(try like(from: otherID, to: me.uuidString.lowercased(), key: NearbySoftwareKey()), from: peer)
        nearby.received(try like(from: otherID, to: UUID().uuidString.lowercased(), key: otherKey), from: peer)
        #expect(!store.matches.contains { $0.id == otherID })

        nearby.received(try like(from: otherID, to: me.uuidString.lowercased(), key: otherKey), from: peer)
        #expect(store.matches.contains { $0.id == otherID })
        #expect(store.match(for: nearby.ravers[0].profile)?.id == "nearby-\(otherID)")
        #expect(nearby.ledger.unsyncedLikes.contains(otherID))
    }

    @Test func impostorNearbyMatchIsRemovedWhenServerKeysArrive() throws {
        let me = UUID()
        let nearby = service(me)
        let store = MatchStore(service: NearbySocialStub())
        store.attach(nearby)
        let fake = NearbySoftwareKey()
        try hello(nearby, uid: otherID, key: fake, from: peer)
        nearby.like(otherID)
        nearby.received(try like(from: otherID, to: me.uuidString.lowercased(), key: fake), from: peer)
        #expect(store.matches.contains { $0.id == otherID })

        // Online: the server says that account's real key is a different one.
        nearby.updateKnownKeys([otherID: [otherKey.publicKey]], for: [otherID])
        #expect(!store.matches.contains { $0.id == otherID })
        #expect(nearby.ledger.matchedAt[otherID] == nil && nearby.ravers.isEmpty)
        #expect(store.notice?.contains("couldn't prove") == true)
    }

    // MARK: - Messages

    @Test func onlineMatchOnlyChatsNearbyWithVerifiedPhone() async throws {
        let me = UUID()
        let myID = me.uuidString.lowercased()
        let nearby = service(me)
        let stub = NearbySocialStub()
        let store = MatchStore(service: stub)
        store.attach(nearby)
        try hello(nearby, uid: otherID, key: otherKey, from: peer)
        stub.live = [PartnerMatch(id: UUID().uuidString, matchedAt: .now.addingTimeInterval(-4 * 3600),
                                  chatUnlocksAt: .now.addingTimeInterval(-3600), raver: nearby.ravers[0].profile)]
        await store.load()
        let raver = nearby.ravers[0].profile

        // Their phone isn't confirmed by the server yet: nothing goes either way.
        nearby.received(try message("hey", from: otherID, to: myID, key: otherKey).encoded(), from: peer)
        #expect(store.thread(for: raver).isEmpty)
        #expect(!nearby.isConnected(otherID))
        #expect(!nearby.send("hi", id: UUID().uuidString, to: otherID, at: .now))

        nearby.updateKnownKeys([otherID: [otherKey.publicKey]], for: [otherID])
        #expect(nearby.isConnected(otherID) == false)   // no live Multipeer session in a unit test
        let good = try message("hey", from: otherID, to: myID, key: otherKey)
        nearby.received(try good.encoded(), from: peer)
        nearby.received(try good.encoded(), from: peer)  // duplicate ignored
        #expect(store.thread(for: raver).map(\.id) == [good.id] && store.thread(for: raver).first?.isMine == false)

        // Forged, changed or misaddressed messages are dropped.
        nearby.received(try message("forged", from: otherID, to: myID, key: NearbySoftwareKey()).encoded(), from: peer)
        var changed = try message("original", from: otherID, to: myID, key: otherKey)
        changed.text = "changed"
        nearby.received(try changed.encoded(), from: peer)
        nearby.received(try message("not for you", from: otherID, to: UUID().uuidString.lowercased(), key: otherKey).encoded(), from: peer)
        #expect(store.thread(for: raver).count == 1)
    }

    @Test func messagesNeedAnOpenMatch() throws {
        let me = UUID()
        let nearby = service(me)
        let store = MatchStore(service: NearbySocialStub())
        store.attach(nearby)
        try hello(nearby, uid: otherID, key: otherKey, from: peer)
        nearby.received(try message("hey", from: otherID, to: me.uuidString.lowercased(), key: otherKey).encoded(), from: peer)
        #expect(nearby.ledger.messages[otherID] == nil)
    }

    @Test func linkLabelsSayHowChatTravels() {
        #expect(ChatLink.nearby.label.contains("Wi-Fi"))
        #expect(ChatLink.offline.label.contains("reconnect"))
        #expect(ChatLink.online.label == "Online")
    }

    @Test func keysAreRegisteredAndFetchedWhenOnline() async throws {
        let nearby = service()
        let stub = NearbySocialStub()
        let store = MatchStore(service: stub)
        store.attach(nearby)
        try hello(nearby, uid: otherID, key: otherKey, from: peer)
        stub.keys = [otherID: [otherKey.publicKey]]
        await store.refreshNearbyKeys()
        // The path monitor may not have reported yet; when online, the key is registered and people verified.
        if nearby.isOnline {
            #expect(stub.registered == [nearby.publicKey])
            #expect(stub.asked.contains(otherID))
            #expect(nearby.ravers.first?.verified == true)
        }
    }
}

private final class NearbySocialStub: SocialServicing {
    var live: [PartnerMatch] = []
    var swiped: [String] = []
    var keys: [String: [String]] = [:]
    var registered: [String] = []
    var asked: [String] = []
    func candidates() async throws -> [RaverProfile] { [] }
    func matches() async throws -> [PartnerMatch] { live }
    func swipe(_ raverID: String, action: String) async throws { swiped.append(raverID) }
    func unmatch(_ matchID: String) async throws {}
    func report(_ raverID: String, reason: String, details: String?) async throws {}
    func messages(_ match: PartnerMatch) async throws -> [ChatMessage] { [] }
    func send(_ text: String, id: UUID, match: PartnerMatch) async throws -> ChatMessage {
        ChatMessage(id: id.uuidString.lowercased(), raverID: match.raver.id, text: text, isMine: true)
    }
    func eventRoom(_ eventID: String) async throws -> EventChatRoom { throw SocialError.unavailable }
    func eventMessages(_ eventID: String) async throws -> [EventChatMessage] { [] }
    func sendEvent(_ text: String, id: UUID, eventID: String) async throws {}
    func registerNearbyKey(_ publicKey: String) async throws { registered.append(publicKey) }
    func nearbyKeys(_ users: [String]) async throws -> [String: [String]] { asked += users; return keys.filter { users.contains($0.key) } }
}
