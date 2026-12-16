//
//  SquadStore.swift
//  Offline Groups state: my groups and their chats, kept on this phone so they open and work offline.
//
//  Sending: every message is signed on the phone, shown at once, passed to group members in range
//  (SquadMesh: Wi-Fi between iPhones, Bluetooth with iPhones and Android) and sent to the server when
//  there's internet. Messages written offline are uploaded by their
//  author when internet comes back; others' messages arrive from the server or hop in from nearby phones.
//  The chat switches between online and offline by itself (SquadLink).
//

import Foundation
import Network
import Observation
import UIKit

@MainActor
@Observable
final class SquadStore {
    private(set) var squads: [Squad] = []
    private(set) var messages: [String: [SquadMessage]] = [:]
    private(set) var isOnline = true
    private(set) var loaded = false
    private(set) var error: String?
    /// Bumped when phones in range change, so views re-read `link(for:)`.
    private(set) var peersVersion = 0

    let userID: String
    @ObservationIgnored let mesh: SquadMesh
    @ObservationIgnored private let service: SquadServicing
    @ObservationIgnored private let identity: NearbySigning
    @ObservationIgnored private var knownKeys: [String: [String]] = [:]
    @ObservationIgnored private var pinnedKeys: [String: String] = [:]
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var pathOK = true
    @ObservationIgnored private var active = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var keyRegistered = false
    @ObservationIgnored private var delivering: Set<String> = []
    @ObservationIgnored private let stateURL: URL?
    @ObservationIgnored private let mediaDir: URL?

    private static let keepPerGroup = 500

    private struct Saved: Codable {
        var squads: [Squad] = []
        var messages: [String: [SquadMessage]] = [:]
        var knownKeys: [String: [String]] = [:]
        var pinnedKeys: [String: String] = [:]
    }

    init(userID: UUID, identity: NearbySigning, service: SquadServicing? = nil, root: URL? = nil, watchNetwork: Bool = true,
         radios: Bool = true) {
        let uid = userID.uuidString.lowercased()
        self.userID = uid
        self.identity = identity
        self.service = service ?? SquadService()
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        stateURL = base?.appendingPathComponent("squads-\(uid).json")
        mediaDir = base?.appendingPathComponent("squad-media-\(uid)", isDirectory: true)
        mesh = SquadMesh(userID: uid, identity: identity, radios: radios)
        if let mediaDir { try? FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true) }
        restore()
        wireMesh()
        if watchNetwork {
            monitor.pathUpdateHandler = { [weak self] path in
                let ok = path.status == .satisfied
                guard let self else { return }
                Task { @MainActor in self.setPath(ok) }
            }
            monitor.start(queue: DispatchQueue(label: "ravers.squads.path"))
        }
    }

    // MARK: - Reading

    func squad(_ id: String) -> Squad? { squads.first { $0.id == id } }
    func thread(_ id: String) -> [SquadMessage] { messages[id] ?? [] }
    func isMine(_ m: SquadMessage) -> Bool { m.senderID == userID }

    func link(for group: String) -> SquadLink {
        _ = peersVersion
        let n = mesh.membersInRange(group).count
        if isOnline { return .online(nearby: n) }
        return n > 0 ? .offlineNearby(n) : .offlineAlone
    }

    /// Latest shared location per member of a group.
    func latestLocations(_ group: String) -> [SquadMessage] {
        var seen: [String: SquadMessage] = [:]
        for m in thread(group) where m.kind == .location {
            if let old = seen[m.senderID], old.sentAt >= m.sentAt { continue }
            seen[m.senderID] = m
        }
        return seen.values.sorted { $0.sentAt > $1.sentAt }
    }

    // MARK: - Lifecycle

    /// Foreground: look for members nearby and keep in sync. Background: iOS pauses nearby links anyway.
    func setActive(_ on: Bool) {
        active = on
        updateMesh()
        if on { Task { await refresh() } }
    }

    private func updateMesh() {
        if active && !squads.isEmpty { mesh.start(); mesh.refreshTags() } else if mesh.isRunning { mesh.stop() }
    }

    /// Keeps refreshing while the app is open (call from a .task).
    func run() async {
        while !Task.isCancelled {
            await refresh()
            updateMesh()   // the hour may have turned: new tags
            do { try await Task.sleep(for: .seconds(isOnline ? 20 : 10)) } catch { return }
        }
    }

    private func setPath(_ ok: Bool) {
        let cameBack = ok && !pathOK
        pathOK = ok
        if !ok { isOnline = false }
        if cameBack { Task { await refresh() } }
    }

    private func serverWorked() { if pathOK { isOnline = true } }
    private func serverFailed(_ error: Error) {
        if error is SquadError { return }   // the server answered: still online
        isOnline = false
    }

    // MARK: - Server sync

    func refresh() async {
        guard pathOK, !refreshing else { loaded = true; return }
        refreshing = true
        defer { refreshing = false; loaded = true }
        do {
            let fresh = try await service.mySquads()
            serverWorked()
            let ids = Set(fresh.map(\.id))
            for gone in squads.map(\.id) where !ids.contains(gone) { messages[gone] = nil }
            squads = fresh
            error = nil
            for s in squads.prefix(12) {
                if let list = try? await service.messages(s.id, me: userID) { merge(list, into: s.id) }
            }
            updateMesh()
            await syncKeys()
            await deliverWaiting()
            await cachePhotos()
            save()
        } catch {
            serverFailed(error)
            if squads.isEmpty { self.error = (error as? SquadError)?.errorDescription }
        }
    }

    /// Re-read one group's messages (realtime nudge from the chat screen).
    func refresh(group: String) async {
        guard pathOK else { return }
        do {
            let list = try await service.messages(group, me: userID)
            serverWorked()
            merge(list, into: group)
            save()
        } catch { serverFailed(error) }
    }

    private func merge(_ server: [SquadMessage], into group: String) {
        var byID = Dictionary((messages[group] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for var m in server {
            if let local = byID[m.id] {
                m.pk = m.pk ?? local.pk
                m.sig = m.sig ?? local.sig
            }
            m.delivery = .server
            byID[m.id] = m
        }
        messages[group] = Array(byID.values.sorted { $0.sentAt < $1.sentAt }.suffix(Self.keepPerGroup))
    }

    private func syncKeys() async {
        if !keyRegistered { keyRegistered = (try? await service.registerKey(identity.publicKey)) != nil }
        let ids = Array(Set(squads.flatMap { $0.members.map(\.id) }).subtracting([userID]).sorted().prefix(100))
        guard !ids.isEmpty, let keys = try? await service.keys(ids) else { return }
        for uid in ids {
            let real = keys[uid] ?? []
            knownKeys[uid] = real.isEmpty ? nil : real
            if !real.isEmpty, let pinned = pinnedKeys[uid], !real.contains(pinned) { pinnedKeys[uid] = nil }
            else if !real.isEmpty { pinnedKeys[uid] = nil }
        }
    }

    /// Download recent photos so they show offline and can be passed on to members who missed them.
    private func cachePhotos() async {
        for (_, list) in messages {
            for m in list.suffix(40) where m.kind == .image && photoData(m.id) == nil {
                guard let path = m.mediaPath, let data = try? await service.download(path: path),
                      data.count <= SquadPhoto.maxBytes else { continue }
                storePhoto(data, id: m.id)
            }
        }
    }

    // MARK: - Groups

    func create(name: String) async throws -> String {
        guard let clean = SquadText.clean(name, max: 40) else { throw SquadError.server("Give the group a name.") }
        let id = try await service.create(name: clean)
        await refresh()
        return id
    }

    func join(code: String) async throws -> String {
        let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard (4...12).contains(clean.count) else { throw SquadError.server("Enter the code you were sent.") }
        let id = try await service.join(code: clean)
        await refresh()
        return id
    }

    func leave(_ id: String) async throws {
        try await service.leave(id)
        squads.removeAll { $0.id == id }
        messages[id] = nil
        updateMesh()
        save()
    }

    // MARK: - Sending

    enum Draft {
        case text(String)
        case sticker(String)
        case photo(Data, caption: String)
        case location(lat: Double, lng: Double, label: String)
    }

    /// Shows the message at once and sends it every way it can. False when there's nothing to send.
    @discardableResult
    func send(_ draft: Draft, to group: String) -> Bool {
        guard let squad = squad(group) else { return false }
        let id = UUID().uuidString.lowercased()
        let now = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        let name = squad.member(userID)?.name ?? "Me"
        var photo: Data?
        var m: SquadMessage
        func make(_ kind: SquadMessageKind, body: String) -> SquadMessage {
            SquadMessage(id: id, groupID: group, senderID: userID, senderName: name, kind: kind, body: body,
                         sentAt: now, delivery: .waiting)
        }
        switch draft {
        case .text(let text):
            guard let body = SquadText.clean(text, max: 2000) else { return false }
            m = make(.text, body: body)
        case .sticker(let sticker):
            guard SquadSticker.find(sticker) != nil else { return false }
            m = make(.sticker, body: "")
            m.sticker = sticker
        case .photo(let data, let caption):
            guard let jpeg = SquadPhoto.prepare(data) else { return false }
            photo = jpeg
            m = make(.image, body: SquadText.clean(caption, max: 500) ?? "")
            m.mediaPath = "\(group)/\(id).jpg"
            storePhoto(jpeg, id: id)
        case .location(let lat, let lng, let label):
            guard (-90...90).contains(lat), (-180...180).contains(lng) else { return false }
            m = make(.location, body: SquadText.clean(label, max: 120) ?? "")
            m.lat = (lat * 1e6).rounded() / 1e6
            m.lng = (lng * 1e6).rounded() / 1e6
        }
        // Signed so nearby phones can check it; if the key can't sign, it still goes online (unsigned).
        if let sig = identity.sign(m.proofText(photo: photo)) { m.pk = identity.publicKey; m.sig = sig }
        if let wire = SquadWire(m, photo: photo), mesh.broadcast(wire) > 0 { m.delivery = .nearby }
        messages[group, default: []].append(m)
        save()
        Task { await deliver(m.id, group: group) }
        return true
    }

    /// Sends one of my messages to the server (uploading its photo first).
    private func deliver(_ id: String, group: String) async {
        guard pathOK, !delivering.contains(id),
              let m = messages[group]?.first(where: { $0.id == id }), m.delivery != .server, isMine(m) else { return }
        delivering.insert(id)
        defer { delivering.remove(id) }
        do {
            if m.kind == .image {
                guard let path = m.mediaPath, let data = photoData(id) else { return }
                try await service.upload(photo: data, path: path)
            }
            try await service.send(m)
            serverWorked()
            setDelivery(.server, id: id, group: group)
        } catch {
            serverFailed(error)
        }
    }

    private func deliverWaiting() async {
        for (group, list) in messages {
            for m in list where isMine(m) && m.delivery != .server { await deliver(m.id, group: group) }
        }
    }

    private func setDelivery(_ d: SquadDelivery, id: String, group: String) {
        guard let i = messages[group]?.firstIndex(where: { $0.id == id }) else { return }
        messages[group]?[i].delivery = d
        save()
    }

    // MARK: - Nearby (mesh)

    private func wireMesh() {
        mesh.groupIDs = { [weak self] in self?.squads.map(\.id) ?? [] }
        mesh.sharedGroups = { [weak self] uid in
            self?.squads.filter { $0.isMember(uid) }.map(\.id) ?? []
        }
        mesh.allowPeer = { [weak self] uid, key in
            guard let self, self.squads.contains(where: { $0.isMember(uid) }) else { return false }
            return self.trust(uid, key: key)
        }
        mesh.inventory = { [weak self] group in
            guard let self else { return [] }
            return self.thread(group).reversed().filter { $0.sig != nil && ($0.kind != .image || self.photoData($0.id) != nil) }
                .prefix(300).map(\.id)
        }
        mesh.wire = { [weak self] group, id in
            guard let self, let m = self.thread(group).first(where: { $0.id == id }) else { return nil }
            return SquadWire(m, photo: m.kind == .image ? self.photoData(id) : nil)
        }
        mesh.onMessage = { [weak self] wire, _ in self?.accept(wire) ?? false }
        mesh.onPeersChanged = { [weak self] in
            guard let self else { return }
            self.peersVersion &+= 1
            // A member came into range: anything of mine still waiting goes to them now.
            for (_, list) in self.messages {
                for m in list where self.isMine(m) && m.delivery == .waiting {
                    let photo = m.kind == .image ? self.photoData(m.id) : nil
                    if let w = SquadWire(m, photo: photo), self.mesh.broadcast(w) > 0 {
                        self.setDelivery(.nearby, id: m.id, group: m.groupID)
                    }
                }
            }
        }
    }

    /// A key is trusted for an account when the server has it, or (never seen online) it's the first one seen.
    private func trust(_ uid: String, key: String) -> Bool {
        if let real = knownKeys[uid], !real.isEmpty { return real.contains(key) }
        if let pinned = pinnedKeys[uid] { return pinned == key }
        pinnedKeys[uid] = key
        save()
        return true
    }

    /// Checks a message that came from a nearby phone. True when it's new and valid (it's then passed on).
    func accept(_ wire: SquadWire) -> Bool {
        guard var m = wire.message, UUID(uuidString: m.id) != nil, let squad = squad(m.groupID),
              squad.isMember(m.senderID), !(messages[m.groupID] ?? []).contains(where: { $0.id == m.id }),
              let key = m.pk, trust(m.senderID, key: key),
              NearbyProof.verify(m.proofText(photo: wire.photo), signature: m.sig, publicKey: key) else { return false }
        // The content must be what the server would accept, and the time believable.
        guard m.sentAt <= .now.addingTimeInterval(300), m.sentAt >= .now.addingTimeInterval(-7 * 86_400) else { return false }
        switch m.kind {
        case .text: guard SquadText.clean(m.body, max: 2000) == m.body else { return false }
        case .image:
            guard let photo = wire.photo, photo.count <= SquadPhoto.maxBytes, UIImage(data: photo) != nil,
                  m.body.isEmpty || SquadText.clean(m.body, max: 500) == m.body else { return false }
            storePhoto(photo, id: m.id)
            m.mediaPath = "\(m.groupID)/\(m.id).jpg"
        case .sticker: guard m.body.isEmpty, let s = m.sticker, s.range(of: "^[a-z0-9_]{1,32}$", options: .regularExpression) != nil else { return false }
        case .location:
            guard let lat = m.lat, let lng = m.lng, (-90...90).contains(lat), (-180...180).contains(lng),
                  m.body.isEmpty || SquadText.clean(m.body, max: 120) == m.body else { return false }
        }
        m.senderName = squad.member(m.senderID)?.name ?? "Raver"
        m.delivery = .nearby
        messages[m.groupID, default: []].append(m)
        messages[m.groupID]?.sort { $0.sentAt < $1.sentAt }
        save()
        return true
    }

    // MARK: - Photos

    private func photoURL(_ id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return mediaDir?.appendingPathComponent("\(id.lowercased()).jpg")
    }

    func photoData(_ id: String) -> Data? { photoURL(id).flatMap { try? Data(contentsOf: $0) } }

    private func storePhoto(_ data: Data, id: String) {
        guard let url = photoURL(id) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The photo for a message: from this phone, or downloaded when online.
    func photo(for m: SquadMessage) async -> UIImage? {
        if let data = photoData(m.id) { return UIImage(data: data) }
        guard pathOK, let path = m.mediaPath, let data = try? await service.download(path: path) else { return nil }
        storePhoto(data, id: m.id)
        return UIImage(data: data)
    }

    // MARK: - Saving

    private func restore() {
        guard let stateURL, let data = try? Data(contentsOf: stateURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        squads = saved.squads
        messages = saved.messages
        knownKeys = saved.knownKeys
        pinnedKeys = saved.pinnedKeys
        loaded = !squads.isEmpty
    }

    private func save() {
        guard let stateURL else { return }
        let saved = Saved(squads: squads, messages: messages, knownKeys: knownKeys, pinnedKeys: pinnedKeys)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
