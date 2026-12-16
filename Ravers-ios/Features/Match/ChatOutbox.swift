import Foundation

/// Optimistic sending, as on Android (MatchStore.send / EventChatStore.send): a message shows at once as
/// "Sending…", then either lands (replaced by the server's copy) or turns "Failed — tap to retry". Retrying
/// re-sends with the same id, which the server de-duplicates, so a lost reply never posts twice.
/// sending: on its way. failed: tap to retry. waiting: no internet, sends by itself when back online.
/// nearby: delivered phone to phone, copied to the server when back online.
enum SendState: Hashable { case sending, failed, waiting, nearby }

struct OutgoingMessage: Identifiable, Hashable {
    let id: String
    let text: String
    let sentAt: Date
    var state: SendState
}

/// One row in a chat thread: a delivered message, or one of ours still in the outbox.
struct ChatLine: Identifiable, Hashable {
    let id: String
    let text: String
    let isMine: Bool
    let sender: String?
    let sentAt: Date
    var state: SendState? = nil
}

enum ChatOutbox {
    /// Delivered messages plus outbox items the server doesn't have yet, oldest first.
    static func merge(_ delivered: [ChatLine], _ outbox: [OutgoingMessage]) -> [ChatLine] {
        let known = Set(delivered.map { $0.id.lowercased() })
        let pending = outbox.filter { !known.contains($0.id.lowercased()) }.map {
            ChatLine(id: $0.id, text: $0.text, isMine: true, sender: nil, sentAt: $0.sentAt, state: $0.state)
        }
        return (delivered + pending).sorted { $0.sentAt < $1.sentAt }
    }

    static func clean(_ text: String) -> String? {
        let c = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return c.isEmpty || c.count > 2000 ? nil : c
    }
}
