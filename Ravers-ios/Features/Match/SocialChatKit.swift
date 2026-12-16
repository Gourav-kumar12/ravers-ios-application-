import SwiftUI

// Pieces shared by the 1:1 chat, the event group chat and the inbox (Android SocialViews.kt).

/// Flips to true once `date` has passed; changes at most once (Android rememberIsUnlocked).
struct UnlockWatcher: ViewModifier {
    let date: Date?
    @Binding var unlocked: Bool
    func body(content: Content) -> some View {
        content.task(id: date) {
            guard let date else { unlocked = false; return }
            unlocked = date <= .now
            let wait = date.timeIntervalSinceNow
            guard wait > 0 else { return }
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { unlocked = true }
        }
    }
}

/// Mono readout: "CHAT OPENS IN 2:59:41" ticking, or "CHAT OPEN".
struct ChatUnlockLabel: View {
    let date: Date
    var color: Color = Rv.redText

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let total = max(0, Int(date.timeIntervalSince(ctx.date).rounded(.up)))
            let open = total == 0
            HStack(spacing: RvSpace.xs + RvSpace.xxs) {
                Image(systemName: open ? "bubble.left.and.bubble.right" : "lock.fill").font(.system(size: 11, weight: .semibold))
                Text(open ? "CHAT OPEN" : String(format: "CHAT OPENS IN %d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60))
                    .rvStyle(RvType.monoS).lineLimit(1)
            }
            .foregroundStyle(color)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(open ? "Chat open" : "Chat opens in \(total / 3600) hours \((total % 3600) / 60) minutes")
        }
    }
}

enum SocialTime {
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_IN"); f.dateFormat = "h:mm a"; return f
    }()
    static func time(_ d: Date) -> String { formatter.string(from: d).uppercased() }
}

/// Chat bubble: own messages solid red with a tucked bottom-right corner, others surface grey.
struct SocialMessageBubble: View {
    let text: String
    let isMine: Bool
    var sender: String? = nil
    let sentAt: Date
    /// Ours and not confirmed yet: "Sending…", or failed with retry / delete.
    var state: SendState? = nil
    var onRetry: (() -> Void)? = nil
    var onDiscard: (() -> Void)? = nil

    private var footer: String {
        switch state {
        case .sending: "Sending…"
        case .failed: "FAILED — TAP TO RETRY"
        case .waiting: "Waiting for internet…"
        case .nearby: "\(SocialTime.time(sentAt)) · Sent nearby"
        case nil: SocialTime.time(sentAt)
        }
    }

    var body: some View {
        let r = RvRadius.m, tail = RvRadius.xs
        let shape = UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: isMine ? r : tail,
                                           bottomTrailingRadius: isMine ? tail : r, topTrailingRadius: r)
        HStack(spacing: 0) {
            if isMine { Spacer(minLength: RvSpace.xxxl) }
            VStack(alignment: isMine ? .trailing : .leading, spacing: RvSpace.xs) {
                if let sender, !isMine {
                    Text(sender.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.redText).lineLimit(1)
                }
                Text(text).rvStyle(RvType.body).foregroundStyle(isMine ? Rv.onRed : Rv.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    if state == .failed { Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11, weight: .bold)) }
                    Text(footer).rvStyle(RvType.monoS)
                }
                .foregroundStyle(state == .failed ? Rv.text : (isMine ? Rv.onRed.opacity(0.78) : Rv.textDim))
            }
            .padding(.horizontal, RvSpace.m).padding(.vertical, RvSpace.s + RvSpace.xxs)
            .background(shape.fill(state == .failed ? Rv.redDeep : (isMine ? Rv.red : Rv.surface2)))
            .overlay(shape.stroke(state == .failed ? Rv.redText : .clear, lineWidth: 1))
            .opacity(state == .sending ? 0.65 : 1)
            .frame(maxWidth: 340, alignment: isMine ? .trailing : .leading)
            .contentShape(shape)
            .onTapGesture { if state == .failed { onRetry?() } }
            .contextMenu {
                if state == .failed {
                    Button("Retry", systemImage: "arrow.clockwise") { onRetry?() }
                    Button("Delete", systemImage: "trash", role: .destructive) { onDiscard?() }
                }
            }
            if !isMine { Spacer(minLength: RvSpace.xxxl) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(isMine ? "You" : (sender ?? "Them")): \(text), \(footer)")
        .accessibilityHint(state == .failed ? "Double tap to send again" : "")
        .accessibilityAction(named: "Retry") { if state == .failed { onRetry?() } }
    }
}

/// Frosted composer bar. Sending never blocks typing; only a locked chat does.
struct SocialChatComposer: View {
    @Binding var draft: String
    let enabled: Bool
    let isSending: Bool
    var lockedHint = "Chat is locked"
    let onSend: () -> Void

    private var tooLong: Bool { draft.count > 2000 }
    private var canSend: Bool {
        enabled && !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !tooLong
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.xs) {
            if tooLong {
                Text("\(Fmt.number(draft.count)) / 2,000 · Messages can contain up to 2,000 characters.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
            }
            HStack(alignment: .bottom, spacing: RvSpace.s) {
                TextField("", text: $draft,
                          prompt: Text(enabled ? "Write a message…" : lockedHint).font(RvType.body.font).foregroundStyle(Rv.textDim),
                          axis: .vertical)
                    .lineLimit(1...5)
                    .font(RvType.body.font).foregroundStyle(Rv.text).tint(Rv.red)
                    .textInputAutocapitalization(.sentences)
                    .disabled(!enabled)
                    .padding(RvSpace.m)
                    .frame(minHeight: RvSpace.touch)
                    .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
                    .accessibilityLabel("Message")
                Button(action: onSend) {
                    ZStack {
                        if isSending {
                            RvLoader(color: Rv.onRed, barWidth: 2.5, height: 16)
                        } else {
                            Image(systemName: "paperplane.fill").font(.system(size: 18))
                                .foregroundStyle(canSend ? Rv.onRed : Rv.textDim)
                        }
                    }
                    .frame(width: RvSpace.touch, height: RvSpace.touch)
                    .glassEffect(canSend ? RvGlass.primary : RvGlass.standard, in: Circle())
                }
                .buttonStyle(RvGlassPressStyle())
                .disabled(!canSend)
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, RvSpace.gutter - RvSpace.xs).padding(.vertical, RvSpace.s)
        .background(Rv.glass)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(Rv.border).frame(height: 1) }
        .environment(\.colorScheme, .dark)
    }
}

/// Newest-at-bottom message list; follows new messages.
struct SocialChatThread<Item: Identifiable, Row: View, Empty: View>: View where Item.ID: Hashable {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row
    @ViewBuilder let empty: () -> Empty

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: RvSpace.s) {
                    if items.isEmpty { empty() }
                    ForEach(items) { row($0).id($0.id) }
                }
                .padding(.horizontal, RvSpace.gutter)
                .padding(.top, RvSpace.l).padding(.bottom, RvSpace.m)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: items.last?.id) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
    }
}

// MARK: - Dialog (Android RvDialog)

/// Centered surface card over a scrim: uppercase title, message, then content and buttons.
struct SocialDialog<Content: View>: View {
    let title: String
    var message: String? = nil
    let onDismiss: () -> Void
    @ViewBuilder var content: Content
    @State private var shown = false

    var body: some View {
        ZStack {
            Rv.scrim.ignoresSafeArea().onTapGesture(perform: onDismiss)
                .accessibilityAddTraits(.isButton).accessibilityLabel("Dismiss")
            VStack(alignment: .leading, spacing: RvSpace.m) {
                Text(title.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text)
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message).rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: RvSpace.s) { content }.padding(.top, RvSpace.s)
            }
            .padding(RvSpace.xl)
            .background(RoundedRectangle(cornerRadius: RvRadius.l).fill(Rv.surface))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.l).stroke(Rv.border))
            .frame(maxWidth: 420)
            .padding(.horizontal, RvSpace.xl)
            .scaleEffect(shown ? 1 : 0.92).opacity(shown ? 1 : 0)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { shown = true } }
    }
}
