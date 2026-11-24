import SwiftUI

/// Your matches (Android SocialViews.kt MatchesInboxView): pull to refresh, skeletons on first load.
struct MatchesInboxView: View {
    @Environment(MatchStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false

    var body: some View {
        ZStack(alignment: .top) {
            Rv.background.ignoresSafeArea()
            VStack(spacing: 0) {
                RvTopBar("Your matches", onBack: { dismiss() })
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RvSpace.s) {
                        if let error = store.errorMessage {
                            RvBanner(message: error, actionTitle: "Retry") { Task { await store.load() } }
                        }
                        if store.records.isEmpty && !loaded {
                            ForEach(0..<3, id: \.self) { _ in InboxRowSkeleton() }
                        } else if store.records.isEmpty {
                            RvEmptyState(symbol: "person.2", title: "Your next connection is out there",
                                         message: "Swipe right in discovery. When you both like each other, your match appears here.",
                                         actionTitle: "Start swiping", onAction: { dismiss() })
                        } else {
                            Eyebrow("\(store.records.count) \(store.records.count == 1 ? "connection" : "connections")")
                                .padding(.vertical, RvSpace.xs)
                            ForEach(store.records) { pair in
                                NavigationLink { ChatView(raver: pair.raver) } label: {
                                    InboxRow(raver: pair.raver, last: store.thread(for: pair.raver).last, unlocksAt: pair.chatUnlocksAt)
                                }
                                .buttonStyle(RvPressStyle(scale: 0.985))
                                .accessibilityHint("Opens chat with \(pair.raver.name)")
                            }
                        }
                    }
                    .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.m)
                }
                .refreshable { await store.load() }
            }
            .frame(maxWidth: 480)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await store.load()
            loaded = true
        }
    }
}

private struct InboxRow: View {
    let raver: RaverProfile
    let last: ChatMessage?
    let unlocksAt: Date

    var body: some View {
        HStack(spacing: RvSpace.m) {
            RaverPortrait(raver: raver).frame(width: 56, height: 56).clipShape(Circle())
                .overlay(Circle().stroke(Rv.border))
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                HStack(spacing: RvSpace.s) {
                    Text(raver.name).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(1)
                    if raver.isDemo { Text("SAMPLE").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim) }
                }
                Text(last.map { ($0.isMine ? "You: " : "") + $0.text } ?? "New match. Say hi when chat opens.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                ChatUnlockLabel(date: unlocksAt, color: Rv.textDim)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Rv.textDim)
        }
        .padding(RvSpace.m)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
        .contentShape(RoundedRectangle(cornerRadius: RvRadius.m))
        .accessibilityElement(children: .combine)
    }
}

private struct InboxRowSkeleton: View {
    var body: some View {
        HStack(spacing: RvSpace.m) {
            RvSkeleton(radius: 28).frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                RvSkeleton().frame(width: 120, height: 16)
                RvSkeleton().frame(maxWidth: .infinity).frame(height: 12)
                RvSkeleton().frame(width: 140, height: 10)
            }
        }
        .padding(RvSpace.m)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface))
    }
}

#Preview { NavigationStack { MatchesInboxView() }.environment(MatchStore()) }
