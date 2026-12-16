import SwiftUI

/// 1:1 chat with a match (Android SocialViews.kt ChatView).
struct ChatView: View {
    let raver: RaverProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(MatchStore.self) private var store
    @State private var draft = ""
    @State private var requestID = UUID()
    @State private var threadLoaded = false
    @State private var unlocked = false
    @State private var confirmUnmatch = false
    @State private var confirmReport = false
    @State private var working = false
    @State private var actionError: String?

    var body: some View {
        let unlock = store.chatUnlockDate(for: raver)
        let canChat = unlocked && unlock != nil && store.canChat(with: raver, at: unlock)
        ZStack {
            Rv.background.ignoresSafeArea()
            VStack(spacing: 0) {
                RvTopBar(raver.name, onBack: { dismiss() }) { optionsMenu }
                header(unlock: unlock)
                if let error = store.errorMessage {
                    RvBanner(message: error, symbol: "wifi.slash")
                        .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
                }
                SocialChatThread(items: store.lines(for: raver)) { m in
                    SocialMessageBubble(text: m.text, isMine: m.isMine, sentAt: m.sentAt, state: m.state,
                                        onRetry: { store.retry(m.id, to: raver) },
                                        onDiscard: { store.discard(m.id, for: raver) })
                } empty: {
                    if !threadLoaded {
                        RvLoader().frame(maxWidth: .infinity).padding(.vertical, RvSpace.xxl)
                    } else {
                        RvEmptyState(symbol: unlocked ? "bubble.left.and.bubble.right" : "hourglass",
                                     title: unlocked ? "Say hi" : "A new connection",
                                     message: unlocked ? "Open with the set you can't stop replaying."
                                                       : "Chat opens soon. Plan the meet point when it does.")
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    SocialChatComposer(draft: $draft, enabled: canChat, isSending: store.isSending,
                                       lockedHint: unlock == nil ? "Chat unavailable" : "Chat is locked") {
                        Task { await send() }
                    }
                }
            }
            .frame(maxWidth: 480)

            if confirmUnmatch {
                SocialDialog(title: "Unmatch \(raver.name)?",
                             message: "You'll lose this connection and your messages. This can't be undone.",
                             onDismiss: { if !working { confirmUnmatch = false } }) {
                    RvButton("Unmatch", variant: .destructive, loading: working, height: 48) { Task { await unmatch() } }
                    RvButton("Cancel", variant: .ghost, enabled: !working, height: 48) { confirmUnmatch = false }
                }
            }
            if confirmReport {
                ReportSheet(name: raver.name, working: working,
                            onDismiss: { if !working { confirmReport = false } }) { reason, details in
                    Task { await report(reason: reason, details: details) }
                }
            }
            if let actionError {
                SocialDialog(title: "Something went wrong", message: actionError, onDismiss: { self.actionError = nil }) {
                    RvButton("OK", variant: .secondary, height: 48) { self.actionError = nil }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .modifier(UnlockWatcher(date: unlock, unlocked: $unlocked))
        .onAppear { threadLoaded = threadLoaded || raver.isDemo || !store.thread(for: raver).isEmpty }
        .onChange(of: draft) { _, _ in if !store.isSending { requestID = UUID() } }
        .task {
            // Only the first fetch shows loading UI; later polls are silent.
            while !Task.isCancelled {
                await store.loadMessages(for: raver)
                threadLoaded = true
                await store.load()
                do { try await Task.sleep(for: .seconds(4)) } catch { break }
            }
        }
    }

    private func header(unlock: Date?) -> some View {
        HStack(spacing: RvSpace.m) {
            RaverPortrait(raver: raver).frame(width: 40, height: 40).clipShape(Circle())
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                if let unlock {
                    ChatUnlockLabel(date: unlock)
                } else {
                    Text("This match is no longer available.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
                if !raver.isDemo {
                    ChatLinkBadge(link: store.link(for: raver))
                }
                if raver.isDemo {
                    Text(store.samplesSavedToAccount ? "Sample connection · saved to your account" : "Sample connection · stays on this device")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
    }

    private var optionsMenu: some View {
        Menu {
            Button("Unmatch", systemImage: "person.fill.xmark", role: .destructive) { confirmUnmatch = true }
                .disabled(!store.isMatched(raver))
            Button("Report & block", systemImage: "hand.raised", role: .destructive) { confirmReport = true }
                .disabled(!store.isMatched(raver))
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(Rv.text)
                .frame(width: RvSpace.touch, height: RvSpace.touch).contentShape(Rectangle())
        }
        .accessibilityLabel("Options for \(raver.name)")
    }

    private func send() async {
        if raver.isDemo {
            if await store.send(draft, to: raver, id: requestID) {
                draft = ""
                requestID = UUID()
            }
        } else if store.sendQueued(draft, to: raver) {
            // The message shows at once; typing the next one never waits for the network.
            draft = ""
        }
    }

    private func unmatch() async {
        working = true
        let ok = await store.unmatch(raver)
        working = false
        confirmUnmatch = false
        if ok { dismiss() } else { actionError = "Couldn't remove this match. Please try again." }
    }

    private func report(reason: String, details: String?) async {
        working = true
        let ok = await store.reportAndBlock(raver, reason: reason, details: details)
        working = false
        confirmReport = false
        if ok { dismiss() } else {
            actionError = "Couldn't send your report. They're blocked on this device; check your connection and try again."
        }
    }
}

#Preview { NavigationStack { ChatView(raver: MatchStore.debugSampleRavers[0]) }.environment(MatchStore()) }
