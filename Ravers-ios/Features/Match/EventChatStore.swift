import SwiftUI

@MainActor
@Observable
final class EventChatStore {
    private(set) var room: EventChatRoom?
    private(set) var messages: [EventChatMessage] = []
    private(set) var isLoading = false
    private(set) var isSending = false
    private(set) var errorMessage: String?
    /// Our messages not yet confirmed by the server (see ChatOutbox).
    private(set) var outbox: [OutgoingMessage] = []

    /// The group thread with our pending and failed messages merged in.
    var lines: [ChatLine] {
        ChatOutbox.merge(messages.map {
            ChatLine(id: $0.id, text: $0.text, isMine: $0.isMine, sender: $0.isMine ? nil : $0.senderName, sentAt: $0.sentAt)
        }, outbox)
    }

    /// Optimistic send (Android EventChatStore.send). False only when it can't be sent at all.
    func sendQueued(_ text: String) -> Bool {
        guard room != nil, let clean = ChatOutbox.clean(text) else { return false }
        let item = OutgoingMessage(id: UUID().uuidString.lowercased(), text: clean, sentAt: .now, state: .sending)
        outbox.append(item)
        Task { await deliver(item) }
        return true
    }

    func retry(_ id: String) {
        guard let i = outbox.firstIndex(where: { $0.id == id && $0.state == .failed }) else { return }
        outbox[i].state = .sending
        let item = outbox[i]
        Task { await deliver(item) }
    }

    func discard(_ id: String) { outbox.removeAll { $0.id == id } }

    private func deliver(_ item: OutgoingMessage) async {
        guard let uuid = UUID(uuidString: item.id) else { return }
        do {
            try await service.sendEvent(item.text, id: uuid, eventID: eventID)
            await load()
            outbox.removeAll { $0.id == item.id }
        } catch {
            if let i = outbox.firstIndex(where: { $0.id == item.id }) { outbox[i].state = .failed }
        }
    }
    private let eventID: String
    private let service: any SocialServicing

    init(eventID: String, service: (any SocialServicing)? = nil) {
        self.eventID = eventID
        self.service = service ?? SocialService()
    }
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let joined = try await service.eventRoom(eventID)
            let thread = try await service.eventMessages(eventID)
            guard !Task.isCancelled else { return }
            room = joined
            messages = thread
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            // A refund or cancellation removes membership; do not keep showing stale chat.
            room = nil
            messages = []
            errorMessage = "Couldn't open this group. A paid ticket for this event is required. If you already have one, retry when connected."
        }
    }
    func send(_ text: String, id: UUID) async -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard room != nil, !isSending, !clean.isEmpty, clean.count <= 2000 else { return false }
        isSending = true
        defer { isSending = false }
        do {
            try await service.sendEvent(clean, id: id, eventID: eventID)
            await load()
            return true
        } catch {
            errorMessage = "Couldn't send your message. Retry, or refresh to check your ticket access."
            return false
        }
    }
}
