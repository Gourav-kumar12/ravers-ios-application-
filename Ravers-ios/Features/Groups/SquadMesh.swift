//
//  SquadMesh.swift
//  Offline Groups without internet: phones of group members find each other and pass messages along,
//  member to member, so a message can hop across the venue. Two transports carry the same protocol:
//    * MultipeerConnectivity (iPhone to iPhone, fast Wi-Fi + Bluetooth), below;
//    * Bluetooth LE GATT (iPhone and Android), SquadBluetooth.swift.
//  The wire format is shared with Android: docs/offline-groups-protocol.md.
//
//  Safety
//    * Phones only connect when they share a group: each advertises short tags (a hash of each group id and
//      the current hour), so strangers can't tell who you are, which groups you're in, or follow you
//      from hour to hour. Only members know the group id needed to make a matching tag.
//    * Each phone proves its account with a challenge and its nearby key (same key and rules as Nearby
//      Partner, NearbyIdentity.swift). A phone that shares no group with me is disconnected.
//    * Every message carries its author's signature over all its content (photo bytes included), so a phone
//      that passes it on can't change it or write as someone else. Messages go only to members of that group.
//    * Multipeer sessions are encrypted (MCEncryptionPreference.required). Names on the air are random codes.
//
//  Protocol (one JSON object per send):
//    challenge {nonce} -> hello {uid, pk, sig over ["squad-hello", uid, pk, nonce]}
//    inv {group, ids}  -> want {group, ids} -> msg {...}   catch-up after connecting
//    msg {...}                                              new messages, forwarded to other members once
//

import CryptoKit
import Foundation
@preconcurrency import MultipeerConnectivity

/// What travels between phones.
nonisolated struct SquadWire: Codable {
    enum Kind: String, Codable { case challenge, hello, inv, want, msg }
    var kind: Kind
    var nonce: String? = nil
    var uid: String? = nil
    var pk: String? = nil
    var sig: String? = nil
    var group: String? = nil
    var ids: [String]? = nil
    // msg
    var id: String? = nil
    var type: String? = nil
    var body: String? = nil
    var sticker: String? = nil
    var lat: Double? = nil
    var lng: Double? = nil
    var at: Date? = nil
    var name: String? = nil
    var photo: Data? = nil

    static let maxBytes = 450_000

    func helloText(nonce: String) -> String { NearbyProof.text(["squad-hello", uid ?? "", pk ?? "", nonce]) }

    func encoded() throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return try e.encode(self)
    }

    static func decode(_ data: Data) -> SquadWire? {
        guard data.count <= maxBytes else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return try? d.decode(SquadWire.self, from: data)
    }

    init(kind: Kind, nonce: String? = nil, uid: String? = nil, pk: String? = nil, sig: String? = nil,
         group: String? = nil, ids: [String]? = nil) {
        self.kind = kind; self.nonce = nonce; self.uid = uid; self.pk = pk; self.sig = sig
        self.group = group; self.ids = ids
    }

    /// A stored message, ready to pass on (needs the author's proof).
    init?(_ m: SquadMessage, photo: Data?) {
        guard let pk = m.pk, let sig = m.sig else { return nil }
        if m.kind == .image && photo == nil { return nil }
        self.init(kind: .msg, uid: m.senderID, pk: pk, sig: sig, group: m.groupID)
        id = m.id; type = m.kind.rawValue; body = m.body; sticker = m.sticker; lat = m.lat; lng = m.lng
        at = m.sentAt; name = m.senderName; self.photo = m.kind == .image ? photo : nil
    }

    /// The message this wire carries (not yet checked).
    var message: SquadMessage? {
        guard kind == .msg, let group, let id, let uid, let type, let kind = SquadMessageKind(rawValue: type), let at else { return nil }
        return SquadMessage(id: id.lowercased(), groupID: group.lowercased(), senderID: uid.lowercased(),
                            senderName: name ?? "Raver", kind: kind, body: body ?? "", mediaPath: nil,
                            sticker: sticker, lat: lat, lng: lng, sentAt: at, delivery: .nearby, pk: pk, sig: sig)
    }
}

/// Text cleaned exactly like the server's community_private.clean, so the author signs what the server stores.
enum SquadText {
    static func clean(_ text: String, max: Int) -> String? {
        let dropped = String(String.UnicodeScalarView(text.unicodeScalars.filter { s in
            !((0x01...0x09).contains(s.value) || (0x0B...0x1F).contains(s.value) || s.value == 0x7F)
        }))
        // Postgres btrim() trims spaces only, then left() counts code points.
        let trimmed = dropped.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        let cut = String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(max)))
        return cut.isEmpty ? nil : cut
    }
}

/// One way of reaching nearby phones. Links are named by the transport ("mc:…", "ble:…").
@MainActor
protocol SquadTransport: AnyObject {
    /// Lower is faster; a person reachable both ways gets messages over the lower one.
    var rank: Int { get }
    func start()
    func stop()
    /// My groups changed or the hour turned (new tags), or a periodic nudge to look again.
    func refresh()
    @discardableResult func send(_ data: Data, on link: String) -> Bool
    func close(_ link: String)
}

/// The group protocol over any transport: prove who each phone is, catch up, pass messages on.
@MainActor
final class SquadMesh {
    private static let maxLinks = 30

    private(set) var isRunning = false
    /// Proven member uid per open link.
    private(set) var peerUser: [String: String] = [:]

    // Set by SquadStore.
    /// May this account (with this key) connect? True when it shares a group with me and the key is trusted.
    var allowPeer: ((String, String) -> Bool)?
    /// A message arrived; return true if it was new and accepted (it is then passed on).
    var onMessage: ((SquadWire, String) -> Bool)?
    /// Groups this account and I share.
    var sharedGroups: ((String) -> [String])?
    /// Recent message ids of a group (for catch-up).
    var inventory: ((String) -> [String])?
    /// A stored message as a wire, for catch-up.
    var wire: ((String, String) -> SquadWire?)?
    /// Connected phones changed.
    var onPeersChanged: (() -> Void)?
    /// My group ids (for the rotating tags).
    var groupIDs: (() -> [String])?
    /// Clock, for tests.
    var now: () -> Date = { .now }

    let userID: String
    private let identity: NearbySigning
    private(set) var transports: [SquadTransport] = []
    private var links: [String: SquadTransport] = [:]
    private var sentNonce: [String: String] = [:]

    init(userID: String, identity: NearbySigning, radios: Bool = true) {
        self.userID = userID.lowercased()
        self.identity = identity
        if radios { transports = [SquadMultipeer(mesh: self), SquadBluetooth(mesh: self)] }
    }

    // MARK: Group tags

    /// A group's tag for one hour: first 10 hex of SHA-256("ravers-grp|<group>|<hour>").
    nonisolated static func tag(_ group: String, hour: Int) -> String {
        let digest = SHA256.hash(data: Data("ravers-grp|\(group.lowercased())|\(hour)".utf8))
        return digest.prefix(5).map { String(format: "%02x", $0) }.joined()
    }

    private var hour: Int { Int(now().timeIntervalSince1970 / 3600) }

    /// Tags I advertise now (up to 30 groups, fits Bonjour's 400-byte limit).
    func currentTags() -> [String] {
        let h = hour
        return (groupIDs?() ?? []).prefix(30).map { Self.tag($0, hour: h) }.sorted()
    }

    /// True when a phone's tags include one of my groups (this hour, or the next / previous one in case
    /// the clocks differ a little).
    func sharesGroup(_ tags: String?) -> Bool {
        guard let tags, !tags.isEmpty else { return false }
        let theirs = Set(tags.split(separator: ",").map(String.init).prefix(30))
        let h = hour
        for group in groupIDs?() ?? [] {
            for x in [h - 1, h, h + 1] where theirs.contains(Self.tag(group, hour: x)) { return true }
        }
        return false
    }

    // MARK: Start / stop

    func start() {
        guard !isRunning else { return }
        isRunning = true
        transports.forEach { $0.start() }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        transports.forEach { $0.stop() }
        links = [:]
        sentNonce = [:]
        peerUser = [:]
        onPeersChanged?()
    }

    /// My groups changed, the hour turned, or it's time to look around again.
    func refreshTags() {
        guard isRunning else { return }
        transports.forEach { $0.refresh() }
    }

    // MARK: Who's here

    /// Distinct members of `group` connected right now.
    func membersInRange(_ group: String) -> Set<String> {
        Set(peerUser.values.filter { sharedGroups?($0).contains(group) == true })
    }

    /// One link per member of `group` (the fastest one).
    private func links(in group: String) -> [String] {
        var best: [String: String] = [:]
        for (link, uid) in peerUser where sharedGroups?(uid).contains(group) == true {
            if let old = best[uid], (links[old]?.rank ?? 9, old) <= (links[link]?.rank ?? 9, link) { continue }
            best[uid] = link
        }
        return Array(best.values)
    }

    // MARK: Sending

    /// Sends a message to every connected member of its group (except the one it came from). Returns how many got it.
    @discardableResult
    func broadcast(_ wire: SquadWire, except: String? = nil) -> Int {
        guard let group = wire.group, let data = try? wire.encoded(), data.count <= SquadWire.maxBytes else { return 0 }
        let source = except.flatMap { peerUser[$0] }
        var sent = 0
        for link in links(in: group) where link != except && peerUser[link] != source {
            if links[link]?.send(data, on: link) == true { sent += 1 }
        }
        return sent
    }

    @discardableResult
    private func send(_ wire: SquadWire, on link: String) -> Bool {
        guard let transport = links[link], let data = try? wire.encoded(), data.count <= SquadWire.maxBytes else { return false }
        return transport.send(data, on: link)
    }

    // MARK: Link life (called by transports; internal so tests can play the other phone)

    /// A transport opened a link to a phone that shares a group with me: ask it to prove who it is.
    func connected(_ link: String, via transport: SquadTransport? = nil) {
        guard isRunning || transport == nil, links.count < Self.maxLinks || links[link] != nil else {
            transport?.close(link); return
        }
        if let transport { links[link] = transport }
        let nonce = NearbyProof.nonce()
        sentNonce[link] = nonce
        send(SquadWire(kind: .challenge, nonce: nonce), on: link)
    }

    func challenge(for link: String) -> String? { sentNonce[link] }

    /// The transport lost the link.
    func disconnected(_ link: String) {
        links[link] = nil
        sentNonce[link] = nil
        if peerUser.removeValue(forKey: link) != nil { onPeersChanged?() }
    }

    private func drop(_ link: String) {
        let transport = links[link]
        disconnected(link)
        transport?.close(link)
    }

    func received(_ data: Data, on link: String) {
        guard let wire = SquadWire.decode(data) else { return }
        switch wire.kind {
        case .challenge:
            guard let nonce = wire.nonce, (16...64).contains(nonce.count) else { return }
            var hello = SquadWire(kind: .hello, uid: userID, pk: identity.publicKey)
            guard let sig = identity.sign(hello.helloText(nonce: nonce)) else { return }
            hello.sig = sig
            send(hello, on: link)
        case .hello:
            guard let uid = wire.uid?.lowercased(), UUID(uuidString: uid) != nil, uid != userID,
                  let key = wire.pk, let nonce = sentNonce[link],
                  peerUser[link] == nil || peerUser[link] == uid,
                  NearbyProof.verify(wire.helloText(nonce: nonce), signature: wire.sig, publicKey: key),
                  allowPeer?(uid, key) == true else { drop(link); return }
            let isNew = peerUser[link] == nil
            // Already caught up over another link (an iPhone seen over Wi-Fi and Bluetooth)?
            let seenElsewhere = peerUser.contains { $0.key != link && $0.value == uid }
            peerUser[link] = uid
            if isNew {
                onPeersChanged?()
                guard !seenElsewhere else { return }
                // Catch up: tell them what I have in each group we share.
                for group in sharedGroups?(uid) ?? [] {
                    send(SquadWire(kind: .inv, group: group, ids: inventory?(group) ?? []), on: link)
                }
            }
        case .inv:
            guard let uid = peerUser[link], let group = wire.group?.lowercased(),
                  sharedGroups?(uid).contains(group) == true else { return }
            let mine = Set(inventory?(group) ?? [])
            let missing = (wire.ids ?? []).map { $0.lowercased() }.filter { !mine.contains($0) && UUID(uuidString: $0) != nil }
            if !missing.isEmpty { send(SquadWire(kind: .want, group: group, ids: Array(missing.prefix(100))), on: link) }
        case .want:
            guard let uid = peerUser[link], let group = wire.group?.lowercased(),
                  sharedGroups?(uid).contains(group) == true else { return }
            for id in (wire.ids ?? []).prefix(100) {
                if let w = self.wire?(group, id.lowercased()) { send(w, on: link) }
            }
        case .msg:
            guard let uid = peerUser[link], let group = wire.group?.lowercased(),
                  sharedGroups?(uid).contains(group) == true else { return }
            if onMessage?(wire, link) == true { broadcast(wire, except: link) }
        }
    }
}

// MARK: - Multipeer (iPhone to iPhone)

@MainActor
final class SquadMultipeer: NSObject, SquadTransport {
    static let serviceType = "ravers-grp"   // also listed in Info.plist NSBonjourServices
    let rank = 0

    private unowned let mesh: SquadMesh
    private let me = MCPeerID(displayName: "rg-" + String(UUID().uuidString.prefix(8)).lowercased())
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var sessions: [String: MCSession] = [:]
    private var peers: [String: MCPeerID] = [:]
    private var advertisedTags: [String] = []
    private var running = false

    init(mesh: SquadMesh) { self.mesh = mesh }

    private func link(_ peer: MCPeerID) -> String { "mc:" + peer.displayName }

    private func startAdvertiser() {
        advertisedTags = mesh.currentTags()
        let advertiser = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: ["v": "2", "t": advertisedTags.joined(separator: ",")],
                                                   serviceType: Self.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
    }

    func start() {
        guard !running else { return }
        running = true
        startAdvertiser()
        let browser = MCNearbyServiceBrowser(peer: me, serviceType: Self.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
    }

    func stop() {
        running = false
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        advertiser = nil
        browser = nil
        sessions.values.forEach { $0.disconnect() }
        sessions = [:]
        peers = [:]
    }

    /// Re-advertise when my groups change or the hour turns.
    func refresh() {
        guard running, mesh.currentTags() != advertisedTags else { return }
        advertiser?.stopAdvertisingPeer()
        startAdvertiser()
    }

    func send(_ data: Data, on link: String) -> Bool {
        guard let session = sessions[link], let peer = peers[link] else { return false }
        return (try? session.send(data, toPeers: [peer], with: .reliable)) != nil
    }

    func close(_ link: String) {
        sessions.removeValue(forKey: link)?.disconnect()
        peers[link] = nil
    }

    private func makeSession(for peer: MCPeerID) -> MCSession? {
        let link = link(peer)
        if let existing = sessions[link] { return existing }
        guard sessions.count < 30 else { return nil }
        let session = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        sessions[link] = session
        peers[link] = peer
        return session
    }

    fileprivate func stateChanged(_ peer: MCPeerID, _ state: MCSessionState) {
        let link = link(peer)
        switch state {
        case .connected: if running, sessions[link] != nil { mesh.connected(link, via: self) }
        case .notConnected:
            sessions[link] = nil
            peers[link] = nil
            mesh.disconnected(link)
        case .connecting: break
        @unknown default: break
        }
    }
}

// MARK: Multipeer delegates (called off the main thread)

extension SquadMultipeer: MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        nonisolated(unsafe) let handler = invitationHandler
        let tags = context.flatMap { String(data: $0, encoding: .utf8) }
        Task { @MainActor in
            // Only phones that share a group with me (their tags travel in the invitation).
            guard self.running, self.mesh.sharesGroup(tags), let session = self.makeSession(for: peerID) else {
                return handler(false, nil)
            }
            handler(true, session)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {}

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            // One side invites (the smaller code), so two phones never open two sessions to each other.
            guard self.running, self.me.displayName < peerID.displayName, self.sessions[self.link(peerID)] == nil,
                  self.mesh.sharesGroup(info?["t"]), let session = self.makeSession(for: peerID) else { return }
            browser.invitePeer(peerID, to: session, withContext: Data(self.mesh.currentTags().joined(separator: ",").utf8), timeout: 20)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {}

    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in self.stateChanged(peerID, state) }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in
            let link = self.link(peerID)
            guard self.sessions[link] === session else { return }
            self.mesh.received(data, on: link)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
