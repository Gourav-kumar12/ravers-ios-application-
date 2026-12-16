import SwiftUI

@MainActor
@Observable
final class MatchStore {
    private(set) var candidates: [RaverProfile] = []
    private(set) var records: [PartnerMatch] = []
    private(set) var messages: [String: [ChatMessage]] = [:]
    private(set) var isLoading = false
    private(set) var isUpdating = false
    private(set) var isSending = false
    /// Our messages not yet confirmed by the server, per raver (see ChatOutbox).
    private(set) var outbox: [String: [OutgoingMessage]] = [:]
    private(set) var errorMessage: String?
    var lastMatch: RaverProfile?
    var notice: String?
    private var dismissedDemoIDs: Set<String> = []
    private var hasLoaded = false
    private let service: any SocialServicing
    private let now: () -> Date
    private let defaults: UserDefaults?
    private let cacheKey: String?
    private let usesCloudHistory: Bool
    private var sampleHistoryLoaded: Bool
    private var sampleRevision = 0
    /// Phone-to-phone Partner over Wi-Fi / Bluetooth (no internet). Set by the app after sign-in.
    @ObservationIgnored private(set) weak var nearby: NearbyPartnerService?

    init(userID: UUID? = nil, service: (any SocialServicing)? = nil,
         now: @escaping () -> Date = { Date() }, defaults: UserDefaults? = nil) {
        self.service = service ?? SocialService(userID: userID)
        self.now = now
        usesCloudHistory = userID != nil
        sampleHistoryLoaded = userID == nil
        self.defaults = userID == nil ? nil : (defaults ?? .standard)
        self.cacheKey = userID.map { "raverse.demo-social.\($0.uuidString.lowercased())" }
        if let cacheKey, let data = self.defaults?.data(forKey: cacheKey),
           let history = try? JSONDecoder().decode(SampleSocialHistory.self, from: data) {
            applySampleHistory(history)
        }
        showSamples()
    }

    var matches: [RaverProfile] { records.map(\.raver) }
    var hasCandidates: Bool { !candidates.isEmpty }
    var topCandidate: RaverProfile? { candidates.first }
    var isBusy: Bool { isLoading || isUpdating }
    var showingSamples: Bool { candidates.first?.isDemo == true }
    var samplesSavedToAccount: Bool { usesCloudHistory }

    func match(for raver: RaverProfile) -> PartnerMatch? { records.first { $0.raver.id == raver.id } }
    func chatUnlockDate(for raver: RaverProfile) -> Date? { match(for: raver)?.chatUnlocksAt }
    func canChat(with raver: RaverProfile, at date: Date? = nil) -> Bool {
        guard !raver.isDemo || sampleHistoryLoaded,
              let unlock = chatUnlockDate(for: raver) else { return false }
        return unlock <= (date ?? now())
    }
    func isMatched(_ raver: RaverProfile) -> Bool { match(for: raver) != nil }

    func load() async {
        guard !isBusy, !isSending else { return }
        isLoading = true
        defer { isLoading = false }
        var failures: [String] = []
        // Restore each source independently. A failed discovery request must not
        // prevent saved matches or the original countdown from being restored.
        if usesCloudHistory {
            do {
                if let saved = try await service.sampleHistory() {
                    guard !Task.isCancelled else { return }
                    sampleRevision = saved.revision
                    applySampleHistory(saved.history)
                } else {
                    let local = sampleHistory()
                    if !local.matches.isEmpty || !local.dismissedIDs.isEmpty || !local.messages.isEmpty {
                        // Upload the old per-account cache once, keeping its dates.
                        let saved = try await service.saveSampleHistory(local, revision: 0)
                        guard !Task.isCancelled else { return }
                        sampleRevision = saved.revision
                        applySampleHistory(saved.history)
                    } else {
                        sampleRevision = 0
                        applySampleHistory(SampleSocialHistory())
                    }
                }
                sampleHistoryLoaded = true
                saveDemoHistory()
            } catch {
                guard !Task.isCancelled else { return }
                sampleHistoryLoaded = false
                candidates.removeAll { $0.isDemo }
                failures.append("Couldn't restore your saved sample connections. Retry before swiping.")
            }
        }
        do {
            let live = try await service.matches()
            guard !Task.isCancelled else { return }
            apply(live)
            hasLoaded = true
        } catch {
            guard !Task.isCancelled else { return }
            failures.append("Couldn't refresh your matches. Please retry.")
        }
        do {
            let people = try await service.candidates()
            guard !Task.isCancelled else { return }
            candidates = people.filter { !isMatched($0) }
            if candidates.isEmpty { showSamples() }
        } catch {
            guard !Task.isCancelled else { return }
            failures.append("Live discovery couldn't load. Please retry.")
            if candidates.isEmpty { showSamples() }
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: " ")
    }

    private func apply(_ live: [PartnerMatch]) {
        if hasLoaded, let newMatch = live.first(where: { pair in !records.contains { $0.id == pair.id } }) {
            lastMatch = newMatch.raver
        }
        let liveRavers = Set(live.map(\.raver.id))
        records = live + records.filter { $0.raver.isDemo || ($0.id.hasPrefix("nearby-") && !liveRavers.contains($0.raver.id)) }
        let validIDs = Set(records.map { $0.raver.id })
        messages = messages.filter { validIDs.contains($0.key) }
    }
    func pass(_ raver: RaverProfile) async { await swipe(raver, liked: false) }
    func like(_ raver: RaverProfile) async { await swipe(raver, liked: true) }

    private func swipe(_ raver: RaverProfile, liked: Bool) async {
        guard !isBusy, !isSending, candidates.contains(where: { $0.id == raver.id }) else { return }
        isUpdating = true
        defer { isUpdating = false }
        errorMessage = nil
        if raver.isDemo {
            guard sampleHistoryLoaded else { return }
            var history = sampleHistory()
            history.dismissedIDs.insert(raver.id)
            if liked, !isMatched(raver) {
                let date = now()
                history.matches.insert(PartnerMatch(id: "demo-\(raver.id)", matchedAt: date,
                    chatUnlocksAt: date.addingTimeInterval(3 * 3600), raver: raver), at: 0)
            }
            do {
                try await persistSampleHistory(history)
                candidates.removeAll { $0.id == raver.id }
                if liked { lastMatch = raver }
            } catch { errorMessage = "Couldn't save your connection. Refresh and try again." }
            return
        }
        do {
            try await service.swipe(raver.id, action: liked ? "like" : "pass")
            candidates.removeAll { $0.id == raver.id }
            notice = liked ? "Like sent. You'll match when they like you back." : nil
            do {
                let live = try await service.matches()
                let previousIDs = Set(records.map(\.id))
                apply(live)
                if let pair = live.first(where: { !previousIDs.contains($0.id) }) {
                    lastMatch = pair.raver
                    notice = nil
                }
            } catch { errorMessage = "Your swipe was saved. Refresh to check for new matches." }
        } catch { errorMessage = "Couldn't save your swipe. Please try again." }
    }

    func unmatch(_ raver: RaverProfile) async -> Bool {
        guard !isBusy, !isSending, let pair = match(for: raver) else { return false }
        isUpdating = true
        defer { isUpdating = false }
        do {
            if raver.isDemo {
                guard sampleHistoryLoaded else { return false }
                var history = sampleHistory()
                history.matches.removeAll { $0.raver.id == raver.id }
                history.messages[raver.id] = nil
                try await persistSampleHistory(history)
            } else if pair.id.hasPrefix("nearby-") {
                // Matched offline and never reached the server: forget it here and stop syncing the like.
                nearby?.block(raver.id)
                records.removeAll { $0.raver.id == raver.id }
                messages[raver.id] = nil
            } else {
                try await service.unmatch(pair.id)
                records.removeAll { $0.raver.id == raver.id }
                messages[raver.id] = nil
                nearby?.forget(raver.id)
            }
            if lastMatch?.id == raver.id { lastMatch = nil }
            return true
        } catch {
            errorMessage = "Couldn't remove this match. Please try again."
            return false
        }
    }
    /// Sends the report to the server (`report_partner`: saved for review, blocks both ways and ends
    /// the match), then hides the person here. False if the report didn't reach the server.
    func reportAndBlock(_ raver: RaverProfile, reason: String, details: String?) async -> Bool {
        guard !isBusy else { return false }
        candidates.removeAll { $0.id == raver.id }
        if raver.isDemo { return await unmatch(raver) }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let trimmed = details?.trimmingCharacters(in: .whitespacesAndNewlines)
            try await service.report(raver.id, reason: reason, details: trimmed?.isEmpty == false ? String(trimmed!.prefix(1000)) : nil)
            records.removeAll { $0.raver.id == raver.id }
            messages[raver.id] = nil
            nearby?.block(raver.id)
            if lastMatch?.id == raver.id { lastMatch = nil }
            return true
        } catch {
            // Without internet the report can't be sent, but stop them reaching this phone nearby at once.
            nearby?.block(raver.id)
            errorMessage = "Couldn't send your report. Check your connection and try again."
            return false
        }
    }
    func thread(for raver: RaverProfile) -> [ChatMessage] {
        let server = messages[raver.id] ?? []
        guard let carried = nearby?.ledger.messages[raver.id], !carried.isEmpty else { return server }
        let known = Set(server.map { $0.id.lowercased() })
        return (server + carried.filter { !known.contains($0.id.lowercased()) }).sorted { $0.sentAt < $1.sentAt }
    }

    /// The thread with our pending and failed messages merged in.
    func lines(for raver: RaverProfile) -> [ChatLine] {
        let unsynced = nearby?.ledger.unsyncedMine ?? []
        return ChatOutbox.merge(thread(for: raver).map {
            ChatLine(id: $0.id, text: $0.text, isMine: $0.isMine, sender: nil, sentAt: $0.sentAt,
                     state: $0.isMine && unsynced.contains($0.id.lowercased()) ? .nearby : nil)
        }, outbox[raver.id] ?? [])
    }

    /// Optimistic send: shows the message at once and delivers it in the background. False only when it
    /// can't be sent at all (empty, too long, chat locked).
    func sendQueued(_ text: String, to raver: RaverProfile) -> Bool {
        guard !raver.isDemo, let clean = ChatOutbox.clean(text), canChat(with: raver), match(for: raver) != nil else { return false }
        let item = OutgoingMessage(id: UUID().uuidString.lowercased(), text: clean, sentAt: now(), state: .sending)
        // Close by: hand it straight to their phone, then copy it to the server when there is internet.
        if nearby?.send(clean, id: item.id, to: raver.id, at: item.sentAt) == true {
            Task { await syncNearby() }
            return true
        }
        outbox[raver.id, default: []].append(item)
        Task { await deliver(item, to: raver) }
        return true
    }

    /// Re-sends a failed message with the same id (the server ignores a duplicate).
    func retry(_ id: String, to raver: RaverProfile) {
        guard let i = outbox[raver.id]?.firstIndex(where: { $0.id == id && $0.state == .failed }) else { return }
        outbox[raver.id]?[i].state = .sending
        let item = outbox[raver.id]![i]
        Task { await deliver(item, to: raver) }
    }

    /// Drops a failed message that will not be retried.
    func discard(_ id: String, for raver: RaverProfile) {
        outbox[raver.id]?.removeAll { $0.id == id }
    }

    private func deliver(_ item: OutgoingMessage, to raver: RaverProfile) async {
        guard let pair = match(for: raver), let uuid = UUID(uuidString: item.id) else { return mark(item, raver, .failed) }
        // A match made offline isn't on the server yet; wait for the like to sync.
        if pair.id.hasPrefix("nearby-") || nearby?.isOnline == false { return mark(item, raver, .waiting) }
        do {
            let message = try await service.send(item.text, id: uuid, match: pair)
            outbox[raver.id]?.removeAll { $0.id == item.id }
            if match(for: raver)?.id == pair.id, !thread(for: raver).contains(where: { $0.id.lowercased() == message.id.lowercased() }) {
                messages[raver.id, default: []].append(message)
            }
            errorMessage = nil
        } catch {
            mark(item, raver, nearby?.isOnline == false ? .waiting : .failed)
        }
    }

    // MARK: - Nearby (Wi-Fi / Bluetooth)

    func attach(_ nearby: NearbyPartnerService) {
        self.nearby = nearby
        nearby.canChat = { [weak self] uid, verified in
            guard let self, let pair = self.records.first(where: { $0.raver.id == uid }) else { return false }
            // A match made online only chats nearby with a phone whose key the server confirms.
            if !pair.id.hasPrefix("nearby-") && !verified { return false }
            return self.canChat(with: pair.raver)
        }
        nearby.onImpostor = { [weak self] uid in
            guard let self else { return }
            self.records.removeAll { $0.id == "nearby-\(uid)" }
            self.messages[uid] = nil
            self.notice = "A nearby match couldn't prove who they are, so it was removed."
        }
        nearby.onNeedKeys = { [weak self] in Task { await self?.refreshNearbyKeys() } }
        nearby.onMatch = { [weak self] raver in self?.addNearbyMatch(raver, at: nearby.ledger.matchedAt[raver.id] ?? .now) }
        nearby.onOnline = { [weak self] in Task { await self?.syncNearby() } }
        // Matches made offline in an earlier session.
        for (uid, date) in nearby.ledger.matchedAt {
            if let raver = nearby.ledger.profiles[uid] { addNearbyMatch(raver, at: date, announce: false) }
        }
    }

    /// Like someone found nearby. Goes to their phone at once and to the server when online.
    func likeNearby(_ raver: RaverProfile) async {
        guard let nearby else { return }
        nearby.like(raver.id)
        candidates.removeAll { $0.id == raver.id }
        if nearby.isOnline { await syncNearby() }
        if !isMatched(raver) { notice = "Like sent to \(raver.name). You'll match when they like you back." }
    }

    private func addNearbyMatch(_ raver: RaverProfile, at date: Date, announce: Bool = true) {
        guard !isMatched(raver), nearby?.ledger.blocked.contains(raver.id) != true else { return }
        records.insert(PartnerMatch(id: "nearby-\(raver.id)", matchedAt: date,
                                    chatUnlocksAt: date.addingTimeInterval(3 * 3600), raver: raver), at: 0)
        if announce { lastMatch = raver; notice = nil }
    }

    /// Sends offline likes and nearby messages to the server, and retries messages that waited for internet.
    func syncNearby() async {
        guard let nearby, nearby.isOnline else { return }
        var likedAny = false
        for uid in nearby.ledger.unsyncedLikes {
            do { try await service.swipe(uid, action: "like"); nearby.markLikeSynced(uid); likedAny = true } catch {}
        }
        if likedAny || records.contains(where: { $0.id.hasPrefix("nearby-") }),
           let live = try? await service.matches() {
            apply(live)
        }
        for (uid, thread) in nearby.ledger.messages {
            guard let pair = records.first(where: { $0.raver.id == uid }), !pair.id.hasPrefix("nearby-") else { continue }
            for message in thread where message.isMine && nearby.ledger.unsyncedMine.contains(message.id.lowercased()) {
                guard let id = UUID(uuidString: message.id) else { nearby.markSynced(message.id); continue }
                if (try? await service.send(message.text, id: id, match: pair)) != nil { nearby.markSynced(message.id) }
            }
        }
        await refreshNearbyKeys()
        for (raverID, items) in outbox {
            guard let raver = records.first(where: { $0.raver.id == raverID })?.raver else { continue }
            for item in items where item.state == .waiting || item.state == .failed {
                mark(item, raver, .sending)
                await deliver(item, to: raver)
            }
        }
    }

    @ObservationIgnored private var nearbyKeyRegistered = false
    @ObservationIgnored private var lastKeyRefresh = Date.distantPast

    /// Registers this phone's nearby key once per launch and downloads the keys of everyone met nearby or
    /// matched, so phones can prove who they are without internet later.
    func refreshNearbyKeys() async {
        guard let nearby, nearby.isOnline, now().timeIntervalSince(lastKeyRefresh) > 5 else { return }
        lastKeyRefresh = now()
        if !nearbyKeyRegistered {
            nearbyKeyRegistered = (try? await service.registerNearbyKey(nearby.publicKey)) != nil
        }
        let ids = nearby.keyLookupIDs(extra: records.filter { !$0.raver.isDemo }.map(\.raver.id))
        guard !ids.isEmpty, let keys = try? await service.nearbyKeys(ids) else { return }
        nearby.updateKnownKeys(keys, for: ids)
    }

    /// How this chat reaches the other person right now (shown in the chat header).
    func link(for raver: RaverProfile) -> ChatLink {
        let online = nearby?.isOnline ?? true
        let close = nearby?.isConnected(raver.id) ?? false
        switch (online, close) {
        case (true, true): return .both
        case (true, false): return .online
        case (false, true): return .nearby
        case (false, false): return .offline
        }
    }

    private func mark(_ item: OutgoingMessage, _ raver: RaverProfile, _ state: SendState) {
        if let i = outbox[raver.id]?.firstIndex(where: { $0.id == item.id }) { outbox[raver.id]?[i].state = state }
    }
    func loadMessages(for raver: RaverProfile) async {
        guard let pair = match(for: raver), !raver.isDemo, !isSending else { return }
        let knownIDs = Set(thread(for: raver).map(\.id))
        do {
            let thread = try await service.messages(pair)
            guard !Task.isCancelled, isMatched(raver) else { return }
            let receivedIDs = Set(thread.map(\.id))
            let justSent = self.thread(for: raver).filter {
                $0.isMine && !knownIDs.contains($0.id) && !receivedIDs.contains($0.id)
            }
            messages[raver.id] = (thread + justSent).sorted { $0.sentAt < $1.sentAt }
            errorMessage = nil
        } catch { errorMessage = "Couldn't refresh messages. Please try again." }
    }
    @discardableResult
    func send(_ text: String, to raver: RaverProfile, id: UUID = UUID()) async -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 2000, !isSending, !isBusy,
              canChat(with: raver), let pair = match(for: raver) else { return false }
        isSending = true
        defer { isSending = false }
        do {
            if raver.isDemo {
                var history = sampleHistory()
                if history.messages[raver.id, default: []].contains(where: { $0.id == id.uuidString }) { return true }
                history.messages[raver.id, default: []].append(ChatMessage(id: id.uuidString,
                    raverID: raver.id, text: clean, isMine: true, sentAt: now()))
                try await persistSampleHistory(history)
            } else {
                let message = try await service.send(clean, id: id, match: pair)
                guard match(for: raver)?.id == pair.id else { return false }
                if !thread(for: raver).contains(where: { $0.id == message.id }) {
                    messages[raver.id, default: []].append(message)
                }
            }
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Couldn't send your message. Keep it here and try again."
            return false
        }
    }

    func loadIfNeeded() { if candidates.isEmpty { showSamples() } }
    private func showSamples() {
        guard sampleHistoryLoaded else { return }
        candidates = Self.sampleRavers.filter { !dismissedDemoIDs.contains($0.id) && !isMatched($0) }
    }
    func resetSamplePasses() {
        Task {
            guard !isBusy, !isSending, sampleHistoryLoaded else { return }
            isUpdating = true
            defer { isUpdating = false }
            var history = sampleHistory()
            history.dismissedIDs = Set(history.matches.map { $0.raver.id })
            do {
                try await persistSampleHistory(history)
                showSamples()
                errorMessage = nil
            } catch { errorMessage = "Couldn't reset sample passes. Refresh and try again." }
        }
    }
    private func sampleHistory() -> SampleSocialHistory {
        SampleSocialHistory(matches: records.filter { $0.raver.isDemo },
            messages: messages.filter { UUID(uuidString: $0.key) == nil }, dismissedIDs: dismissedDemoIDs)
    }
    private func applySampleHistory(_ history: SampleSocialHistory) {
        let allowed = Set(Self.sampleRavers.map(\.id))
        let samples = history.matches.filter { allowed.contains($0.raver.id) }
        records = records.filter { !$0.raver.isDemo } + samples
        messages = messages.filter { UUID(uuidString: $0.key) != nil }
        let matchedIDs = Set(samples.map { $0.raver.id })
        for (id, thread) in history.messages where matchedIDs.contains(id) { messages[id] = thread }
        dismissedDemoIDs = history.dismissedIDs.intersection(allowed).union(matchedIDs)
    }
    private func persistSampleHistory(_ history: SampleSocialHistory) async throws {
        if usesCloudHistory {
            guard sampleHistoryLoaded else { throw SocialError.unavailable }
            let saved = try await service.saveSampleHistory(history, revision: sampleRevision)
            guard !Task.isCancelled else { throw CancellationError() }
            sampleRevision = saved.revision
            applySampleHistory(saved.history)
        } else {
            applySampleHistory(history)
        }
        saveDemoHistory()
    }
    private func saveDemoHistory() {
        guard let cacheKey, let data = try? JSONEncoder().encode(sampleHistory()) else { return }
        defaults?.set(data, forKey: cacheKey)
    }

    /// No made-up profiles: Partner shows only real ravers (debug builds too).
    static var sampleRavers: [RaverProfile] { [] }

    static let debugSampleRavers: [RaverProfile] = [
        RaverProfile(id: "zoya", name: "Zoya", age: 26, distanceKm: 3.1, imageName: "raver-zoya",
            genres: ["Drum & Bass", "Techno"], artists: ["Sub Focus", "Nolsie"],
            anthem: "Hooked to Bassment 004",
            bio: "I fly to Mumbai for 170 BPM and stand exactly one row off the rail. If the ceiling is low and the sub is loud, I'm home."),
        RaverProfile(id: "arjun", name: "Arjun", age: 29, distanceKm: 5.4, imageName: "raver-arjun",
            genres: ["Melodic Techno", "Progressive"], artists: ["Tale Of Us", "Colyn"],
            anthem: "Front-left at Void Frequency",
            bio: "Sunrise sets over drops. I'll trade you a warehouse coordinate for a good coffee the morning after."),
        RaverProfile(id: "meher", name: "Meher", age: 24, distanceKm: 1.8, imageName: "raver-meher",
            genres: ["House", "Deep House"], artists: ["Peggy Gou", "ARKA"], anthem: "Rooftop regular",
            bio: "Groove over speed. Find me by the booth asking the DJ what that edit was.")
    ]
}
