//
//  NearbyPartnerService.swift
//  Partner without internet: finds other Ravers phones close by over Wi-Fi and Bluetooth
//  (Apple MultipeerConnectivity, which needs no internet or router), swaps a small profile card,
//  passes likes, and carries chat messages phone to phone.
//
//  Privacy and safety
//    * Identity is proven, not claimed (NearbyIdentity.swift): on connect each phone sends a random
//      challenge; the other answers with a hello card signed by its account's nearby key, and every like and
//      message is signed too. A key must match the one the server has for that account (or, for someone
//      never seen online, the first key seen for them). Anything unsigned or mis-signed is dropped.
//    * Chat with an online match only goes over nearby once their key is confirmed by the server, so a
//      stranger can't pose as a match to read or write that chat.
//    * Off until the person turns on "Visible nearby". Only signed-in adults reach Partner (age gate).
//    * The Bonjour name is a random code made fresh each launch, never the person's name or id.
//    * Sessions are encrypted (MCEncryptionPreference.required).
//    * Only name, city, music taste, a short bio and a small photo are shared. No email, phone or location.
//    * Anyone blocked here or through Report & block is ignored and disconnected.
//    * Name, photo and taste on a nearby card are what the other phone says about itself; for someone
//      not yet confirmed online the card shows "Not verified yet".
//
//  Likes and messages made offline are kept on this phone (a small JSON file per account) and
//  synced to the server by MatchStore when internet comes back.
//

import Foundation
@preconcurrency import MultipeerConnectivity
import Network
import Observation
import UIKit

/// A raver found close by.
struct NearbyRaver: Identifiable, Hashable {
    var profile: RaverProfile
    var connected: Bool
    var lastSeen: Date
    /// Their key matches one the server has for their account.
    var verified: Bool = false
    var id: String { profile.id }
}

/// What travels between phones. One JSON object per send.
nonisolated struct NearbyEnvelope: Codable {
    enum Kind: String, Codable { case challenge, hello, like, message }
    var kind: Kind
    // challenge
    var nonce: String? = nil
    // hello (uid is also the sender on like and message)
    var uid: String? = nil
    var name: String? = nil
    var city: String? = nil
    var bio: String? = nil
    var genres: [String]? = nil
    var artists: [String]? = nil
    var photo: Data? = nil
    // message
    var id: String? = nil
    var text: String? = nil
    var at: Date? = nil
    // like and message: who it is for
    var to: String? = nil
    // hello: the sender's nearby public key; all signed kinds: the signature
    var pk: String? = nil
    var sig: String? = nil

    static let maxBytes = 120_000

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(self)
    }

    /// What the sender signs (see NearbyIdentity.swift for the format).
    func helloText(nonce: String) -> String {
        NearbyProof.text(["hello", uid ?? "", pk ?? "", nonce, name ?? "", city ?? "", bio ?? "",
                          NearbyProof.list(genres ?? []), NearbyProof.list(artists ?? []), NearbyProof.photoDigest(photo)])
    }
    func likeText() -> String { NearbyProof.text(["like", uid ?? "", to ?? ""]) }
    func messageText() -> String {
        NearbyProof.text(["message", uid ?? "", to ?? "", (id ?? "").lowercased(),
                          String(Int64((at ?? .distantPast).timeIntervalSince1970.rounded(.down))), text ?? ""])
    }

    static func decode(_ data: Data) -> NearbyEnvelope? {
        guard data.count <= maxBytes else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(NearbyEnvelope.self, from: data)
    }
}

/// Everything nearby that must survive a restart while offline.
nonisolated struct NearbyLedger: Codable, Equatable {
    var likesSent: Set<String> = []
    var likesReceived: Set<String> = []
    /// Likes made without internet, still to be sent to the server.
    var unsyncedLikes: Set<String> = []
    /// People matched nearby (both liked each other), and when.
    var matchedAt: [String: Date] = [:]
    /// Cards of nearby matches, so the match and chat still show after a restart.
    var profiles: [String: RaverProfile] = [:]
    /// Messages carried phone to phone, per person.
    var messages: [String: [ChatMessage]] = [:]
    /// Ids of my own messages sent nearby that the server doesn't have yet.
    var unsyncedMine: Set<String> = []
    var blocked: Set<String> = []
    /// Nearby public keys the server has for each account (downloaded while online).
    var knownKeys: [String: [String]] = [:]
    /// For people the server hasn't confirmed yet: the first key seen for them nearby.
    var pinnedKeys: [String: String] = [:]

    init() {}

    // Every field is optional on read, so a ledger saved by an older build still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        likesSent = try c.decodeIfPresent(Set<String>.self, forKey: .likesSent) ?? []
        likesReceived = try c.decodeIfPresent(Set<String>.self, forKey: .likesReceived) ?? []
        unsyncedLikes = try c.decodeIfPresent(Set<String>.self, forKey: .unsyncedLikes) ?? []
        matchedAt = try c.decodeIfPresent([String: Date].self, forKey: .matchedAt) ?? [:]
        profiles = try c.decodeIfPresent([String: RaverProfile].self, forKey: .profiles) ?? [:]
        messages = try c.decodeIfPresent([String: [ChatMessage]].self, forKey: .messages) ?? [:]
        unsyncedMine = try c.decodeIfPresent(Set<String>.self, forKey: .unsyncedMine) ?? []
        blocked = try c.decodeIfPresent(Set<String>.self, forKey: .blocked) ?? []
        knownKeys = try c.decodeIfPresent([String: [String]].self, forKey: .knownKeys) ?? [:]
        pinnedKeys = try c.decodeIfPresent([String: String].self, forKey: .pinnedKeys) ?? [:]
    }
}

/// How a chat can reach the other person right now.
enum ChatLink: Equatable {
    case online, nearby, both, offline

    var label: String {
        switch self {
        case .online: "Online"
        case .nearby: "Offline · chatting nearby over Wi-Fi / Bluetooth"
        case .both: "Online · also nearby"
        case .offline: "Offline · messages send when you reconnect"
        }
    }
}

@MainActor
@Observable
final class NearbyPartnerService: NSObject {
    static let serviceType = "ravers-near"   // also listed in Info.plist NSBonjourServices
    private static let maxSessions = 40

    private(set) var ravers: [NearbyRaver] = []
    private(set) var isOnline = true
    private(set) var isRunning = false
    private(set) var problem: String?
    private(set) var ledger = NearbyLedger()

    /// Persisted per account. Turning it on starts advertising and browsing.
    var isVisible: Bool {
        didSet {
            guard isVisible != oldValue else { return }
            UserDefaults.standard.set(isVisible, forKey: visibleKey)
            isVisible ? start() : stop()
        }
    }

    // Set by MatchStore.
    @ObservationIgnored var onMatch: ((RaverProfile) -> Void)?
    @ObservationIgnored var onOnline: (() -> Void)?
    /// May this person chat with me? The Bool says whether their key is confirmed by the server.
    @ObservationIgnored var canChat: ((String, Bool) -> Bool)?
    /// Someone met nearby turned out not to own the account they claimed (server keys differ).
    @ObservationIgnored var onImpostor: ((String) -> Void)?
    /// A phone said hello whose key the server hasn't confirmed; fetch keys when online.
    @ObservationIgnored var onNeedKeys: (() -> Void)?

    /// This phone's nearby public key, registered on the server by MatchStore.
    var publicKey: String { identity.publicKey }
    /// The same key, shared with Offline Groups so both prove the same identity.
    var signer: NearbySigning { identity }

    @ObservationIgnored private let userID: String
    @ObservationIgnored private let visibleKey: String
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let me = MCPeerID(displayName: "rv-" + String(UUID().uuidString.prefix(8)).lowercased())
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?
    @ObservationIgnored private var sessions: [MCPeerID: MCSession] = [:]
    @ObservationIgnored private var peerUser: [MCPeerID: String] = [:]
    @ObservationIgnored private var card = NearbyEnvelope(kind: .hello)
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let identity: NearbySigning
    /// The challenge I sent each phone, the one each phone sent me, and each phone's proven key.
    @ObservationIgnored private var sentNonce: [MCPeerID: String] = [:]
    @ObservationIgnored private var theirNonce: [MCPeerID: String] = [:]
    @ObservationIgnored private var peerKey: [MCPeerID: String] = [:]

    init(userID: UUID, identity: NearbySigning? = nil) {
        self.userID = userID.uuidString.lowercased()
        self.identity = identity ?? NearbyDeviceKey.load(userID: userID.uuidString.lowercased())
        card.uid = self.userID
        visibleKey = "nearby.visible.\(self.userID)"
        isVisible = UserDefaults.standard.bool(forKey: visibleKey)
        fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("nearby-\(self.userID).json")
        super.init()
        loadLedger()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            guard let self else { return }
            Task { @MainActor in self.setOnline(online) }
        }
        monitor.start(queue: DispatchQueue(label: "ravers.nearby.path"))
        if isVisible { start() }
    }

    // MARK: - My card

    /// The card other phones see. Call when the profile loads or changes.
    func updateCard(from profile: UserProfile?) {
        guard let profile else { return }
        card = NearbyEnvelope(kind: .hello, uid: userID,
                              name: String(profile.displayName.prefix(40)),
                              city: String(profile.city.prefix(40)),
                              bio: String(profile.personality.prefix(120)),
                              genres: Array(profile.genres.prefix(6)),
                              artists: Array(profile.favoriteArtists.prefix(6)),
                              photo: profile.primaryPhoto.flatMap(Self.thumbnail))
        for (peer, nonce) in theirNonce { sendHello(answering: nonce, to: peer) }
    }

    private func sendHello(answering nonce: String, to peer: MCPeerID) {
        var hello = card
        hello.pk = identity.publicKey
        guard let sig = identity.sign(hello.helloText(nonce: nonce)) else { return }
        hello.sig = sig
        send(hello, to: peer)
    }

    private func sendLike(to uid: String, via peer: MCPeerID) {
        var like = NearbyEnvelope(kind: .like, uid: userID, to: uid)
        guard let sig = identity.sign(like.likeText()) else { return }
        like.sig = sig
        send(like, to: peer)
    }

    private static func thumbnail(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let side: CGFloat = 220
        let scale = min(1, side / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return small.jpegData(compressionQuality: 0.6).flatMap { $0.count <= 60_000 ? $0 : nil }
    }

    // MARK: - Start and stop

    func start() {
        #if targetEnvironment(simulator)
        problem = "Nearby works between two real iPhones. The Simulator can't use Bluetooth."
        #endif
        guard !isRunning else { return }
        let advertiser = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: ["v": "1"], serviceType: Self.serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        let browser = MCNearbyServiceBrowser(peer: me, serviceType: Self.serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.advertiser = advertiser
        self.browser = browser
        isRunning = true
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        advertiser = nil
        browser = nil
        sessions.values.forEach { $0.disconnect() }
        sessions = [:]
        peerUser = [:]
        sentNonce = [:]
        theirNonce = [:]
        peerKey = [:]
        ravers = []
        isRunning = false
    }

    /// Pause while the app is in the background (iOS stops Multipeer there anyway), resume after.
    func setActive(_ active: Bool) {
        if active, isVisible { start() } else if !active { stop() }
    }

    // MARK: - Actions

    /// True when a chat with this person can go phone to phone right now (proven and allowed).
    func isConnected(_ uid: String) -> Bool {
        peer(for: uid) != nil && canChat?(uid, isVerified(uid)) == true
    }

    func isVerified(_ uid: String) -> Bool { ravers.first { $0.id == uid }?.verified ?? false }

    func like(_ uid: String) {
        guard !ledger.blocked.contains(uid) else { return }
        ledger.likesSent.insert(uid)
        ledger.unsyncedLikes.insert(uid)
        if let peer = peer(for: uid) { sendLike(to: uid, via: peer) }
        if let raver = ravers.first(where: { $0.id == uid }) { ledger.profiles[uid] = raver.profile }
        checkMatch(uid)
        saveLedger()
    }

    func markLikeSynced(_ uid: String) {
        ledger.unsyncedLikes.remove(uid)
        saveLedger()
    }

    /// Sends a chat message phone to phone. True when it went out over the nearby link.
    func send(_ text: String, id: String, to uid: String, at date: Date) -> Bool {
        guard let peer = peer(for: uid), canChat?(uid, isVerified(uid)) == true else { return false }
        // Whole seconds, so both phones sign and check the same time.
        let at = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        var message = NearbyEnvelope(kind: .message, uid: userID, id: id.lowercased(), text: text, at: at, to: uid)
        guard let sig = identity.sign(message.messageText()) else { return false }
        message.sig = sig
        guard send(message, to: peer) else { return false }
        append(ChatMessage(id: id, raverID: uid, text: text, isMine: true, sentAt: date), for: uid)
        ledger.unsyncedMine.insert(id.lowercased())
        saveLedger()
        return true
    }

    func markSynced(_ id: String) {
        guard ledger.unsyncedMine.remove(id.lowercased()) != nil else { return }
        saveLedger()
    }

    func block(_ uid: String) {
        ledger.blocked.insert(uid)
        ledger.matchedAt[uid] = nil
        ledger.messages[uid] = nil
        ledger.likesSent.remove(uid)
        ledger.unsyncedLikes.remove(uid)
        if let peer = peer(for: uid) { sessions[peer]?.disconnect() }
        ravers.removeAll { $0.id == uid }
        saveLedger()
    }

    func forget(_ uid: String) {
        ledger.matchedAt[uid] = nil
        ledger.messages[uid] = nil
        saveLedger()
    }

    /// Everyone whose keys are worth asking the server for (up to 100).
    func keyLookupIDs(extra: [String] = []) -> [String] {
        var ids = Set(ravers.map(\.id)).union(ledger.matchedAt.keys).union(ledger.pinnedKeys.keys)
        ids.formUnion(extra.map { $0.lowercased() }.filter { UUID(uuidString: $0) != nil })
        ids.remove(userID)
        ids.subtract(ledger.blocked)
        return Array(ids.sorted().prefix(100))
    }

    /// Server keys for `uids` (an id missing from `keys` has none). Confirms people met nearby and drops
    /// anyone whose key doesn't belong to the account they claimed.
    func updateKnownKeys(_ keys: [String: [String]], for uids: [String]) {
        for uid in uids.map({ $0.lowercased() }) {
            let real = keys[uid] ?? []
            ledger.knownKeys[uid] = real.isEmpty ? nil : real
            guard !real.isEmpty else { continue }
            if let pinned = ledger.pinnedKeys.removeValue(forKey: uid), !real.contains(pinned) {
                // The phone we met nearby wasn't really them: undo what it did here.
                ledger.likesReceived.remove(uid)
                ledger.profiles[uid] = nil
                if ledger.matchedAt[uid] != nil {
                    forget(uid)
                    onImpostor?(uid)
                }
            }
            for (peer, who) in peerUser where who == uid {
                guard let key = peerKey[peer] else { continue }
                if real.contains(key) {
                    if let i = ravers.firstIndex(where: { $0.id == uid }) { ravers[i].verified = true }
                } else {
                    sessions[peer]?.disconnect()
                    ravers.removeAll { $0.id == uid }
                }
            }
        }
        saveLedger()
    }

    private enum Trust { case verified, unverified, rejected }

    private func trust(_ uid: String, key: String) -> Trust {
        if let real = ledger.knownKeys[uid], !real.isEmpty { return real.contains(key) ? .verified : .rejected }
        if let pinned = ledger.pinnedKeys[uid] { return pinned == key ? .unverified : .rejected }
        ledger.pinnedKeys[uid] = key
        return .unverified
    }

    // MARK: - Internals

    private func setOnline(_ online: Bool) {
        let cameBack = online && !isOnline
        isOnline = online
        if cameBack { onOnline?() }
    }

    private func peer(for uid: String) -> MCPeerID? {
        peerUser.first { $0.value == uid && peerKey[$0.key] != nil
            && sessions[$0.key]?.connectedPeers.contains($0.key) == true }?.key
    }

    @discardableResult
    private func send(_ envelope: NearbyEnvelope, to peer: MCPeerID) -> Bool {
        guard let session = sessions[peer], let data = try? envelope.encoded() else { return false }
        do { try session.send(data, toPeers: [peer], with: .reliable); return true } catch { return false }
    }

    private func checkMatch(_ uid: String) {
        guard ledger.likesSent.contains(uid), ledger.likesReceived.contains(uid), ledger.matchedAt[uid] == nil,
              let profile = ledger.profiles[uid] ?? ravers.first(where: { $0.id == uid })?.profile else { return }
        ledger.matchedAt[uid] = .now
        ledger.profiles[uid] = profile
        saveLedger()
        onMatch?(profile)
    }

    private func append(_ message: ChatMessage, for uid: String) {
        var thread = ledger.messages[uid, default: []]
        guard !thread.contains(where: { $0.id.lowercased() == message.id.lowercased() }) else { return }
        thread.append(message)
        thread.sort { $0.sentAt < $1.sentAt }
        ledger.messages[uid] = Array(thread.suffix(500))
    }

    private func makeSession(for peer: MCPeerID) -> MCSession? {
        if let existing = sessions[peer] { return existing }
        guard sessions.count < Self.maxSessions else { return nil }
        let session = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        sessions[peer] = session
        return session
    }

    /// A phone joined: challenge it to prove who it is. Internal (not private) so tests can play the other phone.
    func connected(_ peer: MCPeerID) {
        let nonce = NearbyProof.nonce()
        sentNonce[peer] = nonce
        send(NearbyEnvelope(kind: .challenge, nonce: nonce), to: peer)
    }

    /// The challenge sent to a phone (tests sign against it).
    func challenge(for peer: MCPeerID) -> String? { sentNonce[peer] }

    fileprivate func disconnected(_ peer: MCPeerID) {
        sessions[peer] = nil
        sentNonce[peer] = nil
        theirNonce[peer] = nil
        peerKey[peer] = nil
        if let uid = peerUser.removeValue(forKey: peer), let i = ravers.firstIndex(where: { $0.id == uid }) {
            ravers[i].connected = false
            ravers[i].lastSeen = .now
            // Keep people briefly so the list doesn't flicker when a link drops and comes back.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(45))
                self?.ravers.removeAll { $0.id == uid && !$0.connected && $0.lastSeen < .now.addingTimeInterval(-40) }
            }
        }
    }

    /// Internal (not private) so tests can play the other phone.
    func received(_ data: Data, from peer: MCPeerID) {
        guard let envelope = NearbyEnvelope.decode(data) else { return }
        switch envelope.kind {
        case .challenge:
            guard let nonce = envelope.nonce, (16...64).contains(nonce.count) else { return }
            theirNonce[peer] = nonce
            sendHello(answering: nonce, to: peer)
        case .hello:
            // Must be signed over the challenge I sent this phone, by a key that belongs to the claimed account.
            guard let uid = envelope.uid?.lowercased(), UUID(uuidString: uid) != nil, uid != userID,
                  !ledger.blocked.contains(uid), let key = envelope.pk, let nonce = sentNonce[peer],
                  peerUser[peer] == nil || peerUser[peer] == uid,
                  NearbyProof.verify(envelope.helloText(nonce: nonce), signature: envelope.sig, publicKey: key) else {
                sessions[peer]?.disconnect(); return
            }
            let trust = trust(uid, key: key)
            guard trust != .rejected else { sessions[peer]?.disconnect(); return }
            // The challenge stays valid for this connection only (a profile change re-sends the hello).
            peerUser[peer] = uid
            peerKey[peer] = key
            if trust == .unverified { saveLedger(); if isOnline { onNeedKeys?() } }
            let profile = RaverProfile(id: uid, name: clean(envelope.name, 40) ?? "Raver", age: 0, distanceKm: 0,
                                       imageName: savePhoto(envelope.photo, uid: uid) ?? "",
                                       genres: (envelope.genres ?? []).prefix(6).compactMap { clean($0, 30) },
                                       artists: (envelope.artists ?? []).prefix(6).compactMap { clean($0, 40) },
                                       anthem: "", bio: clean(envelope.bio, 120) ?? "", city: clean(envelope.city, 40))
            let found = NearbyRaver(profile: profile, connected: true, lastSeen: .now, verified: trust == .verified)
            if let i = ravers.firstIndex(where: { $0.id == uid }) { ravers[i] = found } else { ravers.append(found) }
            ravers.sort { $0.profile.name < $1.profile.name }
            if ledger.matchedAt[uid] != nil { ledger.profiles[uid] = profile; saveLedger() }
            // Tell them again in case they missed our like while apart.
            if ledger.likesSent.contains(uid) { sendLike(to: uid, via: peer) }
        case .like:
            guard let uid = peerUser[peer], let key = peerKey[peer], !ledger.blocked.contains(uid),
                  envelope.uid?.lowercased() == uid, envelope.to?.lowercased() == userID,
                  NearbyProof.verify(envelope.likeText(), signature: envelope.sig, publicKey: key) else { return }
            ledger.likesReceived.insert(uid)
            checkMatch(uid)
            saveLedger()
        case .message:
            guard let uid = peerUser[peer], let key = peerKey[peer], !ledger.blocked.contains(uid),
                  envelope.uid?.lowercased() == uid, envelope.to?.lowercased() == userID,
                  NearbyProof.verify(envelope.messageText(), signature: envelope.sig, publicKey: key),
                  canChat?(uid, isVerified(uid)) == true,
                  let id = envelope.id, UUID(uuidString: id) != nil,
                  let text = ChatOutbox.clean(envelope.text ?? "") else { return }
            let sentAt = min(envelope.at ?? .now, .now)
            append(ChatMessage(id: id.lowercased(), raverID: uid, text: text, isMine: false, sentAt: sentAt), for: uid)
            saveLedger()
        }
    }

    private func clean(_ text: String?, _ max: Int) -> String? {
        let t = (text ?? "").components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(max))
    }

    /// Stores a nearby photo as a small file; RaverPortrait shows file URLs.
    private func savePhoto(_ data: Data?, uid: String) -> String? {
        guard let data, data.count <= 60_000, UIImage(data: data) != nil,
              let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("nearby-photos", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(uid).jpg")
        do { try data.write(to: url, options: .atomic); return url.absoluteString } catch { return nil }
    }

    private func loadLedger() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode(NearbyLedger.self, from: data) else { return }
        ledger = saved
    }

    private func saveLedger() {
        guard let fileURL, let data = try? JSONEncoder().encode(ledger) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

// MARK: - Multipeer delegates (called off the main thread)

extension NearbyPartnerService: MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        nonisolated(unsafe) let handler = invitationHandler
        Task { @MainActor in
            guard self.isVisible, let session = self.makeSession(for: peerID) else { return handler(false, nil) }
            handler(true, session)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in self.problem = "Couldn't turn on nearby. Allow Local Network and Bluetooth for Ravers in Settings." }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            // One side invites (the smaller code), so two phones never open two sessions to each other.
            guard self.isVisible, self.me.displayName < peerID.displayName, self.sessions[peerID] == nil,
                  let session = self.makeSession(for: peerID) else { return }
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 20)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in self.problem = "Couldn't look for people nearby. Allow Local Network and Bluetooth for Ravers in Settings." }
    }

    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            switch state {
            case .connected: self.connected(peerID)
            case .notConnected: self.disconnected(peerID)
            case .connecting: break
            @unknown default: break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.received(data, from: peerID) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
