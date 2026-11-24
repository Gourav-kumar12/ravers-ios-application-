import SwiftUI

/// Event group chat for ticket holders (Android SocialViews.kt EventChatView).
struct EventChatView: View {
    let event: Event
    @Environment(\.dismiss) private var dismiss
    @State private var store: EventChatStore
    @State private var draft = ""
    @State private var requestID = UUID()
    @State private var loaded = false

    init(event: Event) {
        self.event = event
        _store = State(initialValue: EventChatStore(eventID: event.id))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Rv.background.ignoresSafeArea()
            VStack(spacing: 0) {
                RvTopBar(event.name, onBack: { dismiss() })
                HStack(spacing: RvSpace.s) {
                    Image(systemName: "ticket.fill").font(.system(size: 13)).foregroundStyle(Rv.red)
                    Text(store.room.map { "EVENT GROUP · \($0.memberCount) TICKET HOLDERS" } ?? "EVENT GROUP · TICKET HOLDERS ONLY")
                        .rvStyle(RvType.monoS).foregroundStyle(store.room != nil ? Rv.redText : Rv.textDim)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
                .accessibilityElement(children: .combine)

                if store.room != nil, let error = store.errorMessage {
                    RvBanner(message: error, symbol: "wifi.slash", actionTitle: "Retry") { Task { await store.load() } }
                        .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
                }
                content.frame(maxHeight: .infinity)
            }
            .frame(maxWidth: 480)
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onChange(of: draft) { _, _ in if !store.isSending { requestID = UUID() } }
        .task {
            while !Task.isCancelled {
                await store.load()
                loaded = true
                do { try await Task.sleep(for: .seconds(4)) } catch { break }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if store.room == nil && !loaded {
            RvLoader().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.room == nil {
            RvEmptyState(symbol: "ticket", title: "Ticket holders only",
                         message: store.errorMessage ?? "Only ticket holders for this event can join.",
                         actionTitle: "Retry group access", onAction: { Task { await store.load() } })
                .frame(maxHeight: .infinity)
        } else {
            SocialChatThread(items: store.lines) { m in
                SocialMessageBubble(text: m.text, isMine: m.isMine, sender: m.sender, sentAt: m.sentAt, state: m.state,
                                    onRetry: { store.retry(m.id) }, onDiscard: { store.discard(m.id) })
            } empty: {
                RvEmptyState(symbol: "bubble.left.and.bubble.right", title: "Start the conversation",
                             message: "Meet the people heading to \(event.name).")
            }
            .refreshable { await store.load() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SocialChatComposer(draft: $draft, enabled: true, isSending: false) {
                    if store.sendQueued(draft) { draft = "" }
                }
            }
        }
    }
}
