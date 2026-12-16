//
//  SquadsHomeView.swift
//  Offline Groups home (from Partner): make or join a group before the night, see your groups, and how
//  chat keeps working when the signal drops.
//

import SwiftUI

/// The card on Partner that opens Offline Groups.
struct SquadsEntryCard: View {
    @Environment(SquadStore.self) private var store
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: RvSpace.m) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Rv.redCTA)
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Rv.onRed)
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Offline Groups").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                        Text("NEW").rvStyle(RvType.monoS).foregroundStyle(Rv.redText)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .overlay(Capsule().stroke(Rv.red.opacity(0.5)))
                    }
                    Text(subtitle).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold)).foregroundStyle(Rv.textDim)
            }
            .padding(RvSpace.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Rv.border))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(RvPressStyle())
        .accessibilityLabel("Offline Groups. \(subtitle)")
    }

    private var subtitle: String {
        let n = store.squads.count
        return n == 0 ? "Group chat with your crew, with or without signal."
                      : "\(n) \(n == 1 ? "group" : "groups") · works with or without signal"
    }
}

struct SquadsHomeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SquadStore.self) private var store
    @State private var showCreate = false
    @State private var showJoin = false
    @State private var open: String?
    /// Opened once the create / join sheet has finished closing.
    @State private var pending: String?

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: RvSpace.xl) {
                RvTopBar("Offline Groups", onBack: { dismiss() }) {
                    Text("BETA").rvStyle(RvType.monoS).foregroundStyle(Rv.redText)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .overlay(Capsule().stroke(Rv.red.opacity(0.5)))
                }
                .padding(.horizontal, -RvSpace.gutter + RvSpace.xs + 4)
                hero
                VStack(spacing: RvSpace.s) {
                    RvButton("Create a group", symbol: "plus") { showCreate = true }
                    RvButton("Join with a code", variant: .secondary, symbol: "number", height: 48) { showJoin = true }
                }
                groups
                howItWorks
                venueTips
            }
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xxxl)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await store.refresh() }
        .task { await store.refresh() }
        .navigationDestination(item: $open) { SquadChatView(groupID: $0) }
        .sheet(isPresented: $showCreate, onDismiss: openPending) {
            SquadNameSheet(title: "Create a group", field: "Group name", placeholder: "e.g. Front left speaker",
                           button: "Create group", maxLength: 40) { name in
                pending = try await store.create(name: name)
            }
        }
        .sheet(isPresented: $showJoin, onDismiss: openPending) {
            SquadNameSheet(title: "Join a group", field: "Invite code", placeholder: "6-letter code", button: "Join",
                           maxLength: 12, code: true) { code in
                pending = try await store.join(code: code)
            }
        }
    }

    private func openPending() {
        if let id = pending, !id.isEmpty { open = id }
        pending = nil
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.frame(height: 250).frame(maxWidth: .infinity)
                .overlay { Image("party-2").resizable().scaledToFill() }
                .clipped().grayscale(1).overlay(Color.black.opacity(0.6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Text("NO SIGNAL? NO PROBLEM").rvStyle(RvType.eyebrow).tracking(3).foregroundStyle(Color(hex: 0xFF6B72))
                Text("Your crew,\neven offline").rvStyle(RvType.displayL).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 0) {
                    chip("Bluetooth", "dot.radiowaves.left.and.right")
                    Divider().frame(height: 18).overlay(Color.white.opacity(0.3))
                    chip("Wi-Fi", "wifi")
                    Divider().frame(height: 18).overlay(Color.white.opacity(0.3))
                    chip("No internet", "icloud.slash")
                }
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.black.opacity(0.35)))
                .overlay(Capsule().stroke(Color.white.opacity(0.25)))
                .padding(.top, RvSpace.xs)
            }
            .padding(RvSpace.l)
        }
        .frame(height: 250)
        .clipShape(RoundedRectangle(cornerRadius: RvRadius.l, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func chip(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var groups: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Your groups")
            if store.squads.isEmpty {
                VStack(spacing: RvSpace.s) {
                    if !store.loaded {
                        RvLoader()
                    } else {
                        Image(systemName: "person.3").font(.system(size: 22, weight: .semibold)).foregroundStyle(Rv.red)
                        Text(store.error ?? "No groups yet. Make one and share the code with your crew before you go.")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity).padding(RvSpace.xl)
                .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.squads.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { RvDivider() }
                        Button { open = s.id } label: { row(s) }.buttonStyle(.plain)
                    }
                }
                .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            }
        }
    }

    private func row(_ s: Squad) -> some View {
        let last = store.thread(s.id).last
        let near = store.link(for: s.id)
        return HStack(spacing: RvSpace.m) {
            Image(systemName: "person.3.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(Rv.red)
                .frame(width: 44, height: 44).background(Circle().fill(Rv.redTint))
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                Text(last.map { "\(store.isMine($0) ? "You" : $0.senderName): \($0.preview)" }
                     ?? "\(s.members.count) \(s.members.count == 1 ? "person" : "people")\(s.partyName.map { " · \($0)" } ?? "")")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if case .offlineNearby(let n) = near {
                Label("\(n)", systemImage: "dot.radiowaves.left.and.right").rvStyle(RvType.monoS).foregroundStyle(Rv.success)
                    .accessibilityLabel("\(n) nearby")
            } else if let last {
                Text(CommunityTime.ago(last.sentAt)).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
            }
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Rv.textDim)
        }
        .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var howItWorks: some View {
        RvCard(glass: false) {
            Text("How it works").rvStyle(RvType.titleS).foregroundStyle(Rv.textMuted)
            VStack(alignment: .leading, spacing: RvSpace.m) {
                step(1, "Make a group and share its code with your crew while you still have signal. Friends on iPhone or Android can join.")
                step(2, "Chat, send photos, stickers and your location. Online or off, it's the same chat.")
                step(3, "No signal? Messages hop phone to phone between members nearby (Wi-Fi and Bluetooth between iPhones, Bluetooth with Android), and go online the moment someone gets internet.")
            }
            .padding(.top, RvSpace.m)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: RvSpace.m) {
            Text("\(n)").rvStyle(RvType.mono).foregroundStyle(Rv.text)
                .frame(width: 28, height: 28).overlay(Circle().stroke(Rv.border))
            Text(text).rvStyle(RvType.body).foregroundStyle(Rv.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var venueTips: some View {
        RvCard(glass: false) {
            Text("At the venue").rvStyle(RvType.titleS).foregroundStyle(Rv.textMuted)
            VStack(alignment: .leading, spacing: RvSpace.m) {
                tip("iphone", "Keep Ravers open. iPhone pauses nearby chat while the app is closed or in the background.")
                tip("antenna.radiowaves.left.and.right", "Leave Bluetooth and Wi-Fi switched on. You don't need a network, just the radios.")
                tip("lock.shield", "Allow Local Network for Ravers when asked. Every message is signed, so no one can fake a member.")
                tip("battery.50percent", "Nearby chat uses a little battery. Low Power Mode is fine.")
            }
            .padding(.top, RvSpace.m)
        }
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: RvSpace.m) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Rv.text).frame(width: 28)
            Text(text).rvStyle(RvType.body).foregroundStyle(Rv.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A one-field sheet (group name, or invite code).
struct SquadNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let field: String
    let placeholder: String
    let button: String
    let maxLength: Int
    var code = false
    let submit: (String) async throws -> Void
    @State private var text = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.l) {
            Text(title).rvStyle(RvType.displayS).foregroundStyle(Rv.text).padding(.top, RvSpace.xl)
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                Text(field.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Rv.textDim))
                    .font(code ? .system(size: 22, weight: .bold, design: .monospaced) : RvType.body.font)
                    .textInputAutocapitalization(code ? .characters : .words)
                    .autocorrectionDisabled(code)
                    .foregroundStyle(Rv.text).tint(Rv.red)
                    .focused($focused)
                    .padding(RvSpace.m).frame(minHeight: RvSpace.touch)
                    .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
                    .onChange(of: text) { _, v in if v.count > maxLength { text = String(v.prefix(maxLength)) } }
                    .submitLabel(.go)
                    .onSubmit(go)
            }
            if let error { Text(error).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
            RvButton(button, enabled: !text.trimmingCharacters(in: .whitespaces).isEmpty, loading: working, action: go)
            Spacer()
        }
        .padding(.horizontal, RvSpace.gutter)
        .background(Rv.background.ignoresSafeArea())
        .presentationDetents([.height(300)])
        .onAppear { focused = true }
    }

    private func go() {
        guard !working, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        working = true
        error = nil
        Task {
            do { try await submit(text); dismiss() } catch {
                self.error = (error as? SquadError)?.errorDescription ?? "No connection. Creating or joining a group needs internet once."
            }
            working = false
        }
    }
}
