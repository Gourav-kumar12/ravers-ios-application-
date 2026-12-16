//
//  CrewsView.swift
//  Raverse-ios
//
//  Find My Crew: your groups, open crews for upcoming parties, start a crew, or join one with a code.
//  Also the group chat (crews, rides and ticket chats all use it) and the leaderboard.
//

import SwiftUI
import Supabase
import UIKit

struct CrewsView: View {
    var partyID: String?

    @Environment(\.dismiss) private var dismiss
    @AppStorage("party.city") private var savedCity = ""
    @State private var crews = CommunityList<CrewSummary>()
    @State private var mine = CommunityList<MyGroup>()
    @State private var live = CommunityLive()
    @State private var creating = false
    @State private var joining = false
    @State private var showCityPicker = false
    @State private var openGroup: String?
    @State private var busyID: String?
    @State private var actionError: String?

    private var city: String? { partyID == nil && !savedCity.isEmpty ? savedCity : nil }
    private var myCrews: [MyGroup] {
        mine.items.filter { g in g.kind == "crew" && (partyID == nil || g.partyId == partyID) }
    }
    private var openCrews: [CrewSummary] { crews.items.filter { !$0.joined } }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: RvSpace.m) {
                CommunityHeader("Find My Crew", city: city ?? (partyID == nil ? "All cities" : nil),
                                onCity: partyID == nil ? { showCityPicker = true } : nil, onBack: { dismiss() }) {
                    CircleIconButton("number", label: "Join with a code") { joining = true }
                    CircleIconButton("plus", label: "Start a crew") { creating = true }
                }
                CommunityBanner(eyebrow: "Find my crew", title: "Going with friends?\nMake a group.",
                                message: "Message and find each other at the venue. Share the code with friends, or open it to other ravers.",
                                symbol: "person.3.fill", image: "bg-img")
                if let actionError { RvBanner(message: actionError) }
                if !myCrews.isEmpty {
                    SectionHeader("Your crews").padding(.top, RvSpace.s)
                    VStack(spacing: 0) {
                        ForEach(Array(myCrews.enumerated()), id: \.element.id) { i, g in
                            if i > 0 { RvDivider() }
                            Button { openGroup = g.id } label: { GroupRow(group: g) }.buttonStyle(.plain)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
                }
                SectionHeader("Open crews").padding(.top, RvSpace.s)
                CommunityListState(loaded: crews.loaded, isEmpty: openCrews.isEmpty, error: crews.error,
                                   emptySymbol: "person.3", emptyTitle: "No open crews yet",
                                   emptyMessage: "Start one for a party and let other ravers join.",
                                   actionTitle: "Start a crew", onAction: { creating = true },
                                   onRetry: { Task { await reload() } })
                ForEach(openCrews) { crew in
                    CrewCard(crew: crew, busy: busyID == crew.id) { join(crew) }
                }
            }
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xxxl)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await reload() }
        .task(id: savedCity) {
            await reload()
            live.start("crews", tables: [.init(name: "community_groups"), .init(name: "community_group_messages")]) { await reload() }
        }
        .onDisappear { live.stop() }
        .navigationDestination(item: $openGroup) { GroupChatView(groupID: $0) }
        .sheet(isPresented: $creating) {
            CreateCrewSheet(partyID: partyID, city: city) { id in
                Task { await reload() }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    openGroup = id
                }
            }
        }
        .sheet(isPresented: $joining) {
            JoinCrewSheet { id in
                Task { await reload() }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    openGroup = id
                }
            }
        }
        .fullScreenCover(isPresented: $showCityPicker) {
            CityPickerView(current: city, partyCounts: [:]) { picked in savedCity = picked ?? "" }
        }
    }

    private func reload() async {
        async let open: Void = crews.load { try await CommunityService.crews(party: partyID, city: city) }
        async let my: Void = mine.load { try await CommunityService.myGroups() }
        _ = await (open, my)
    }

    private func join(_ crew: CrewSummary) {
        busyID = crew.id
        actionError = nil
        Task {
            do {
                openGroup = try await CommunityService.join(group: crew.id)
                await reload()
            } catch { actionError = CommunityError.describe(error) }
            busyID = nil
        }
    }
}

struct CrewCard: View {
    let crew: CrewSummary
    var busy = false
    let onJoin: () -> Void

    var body: some View {
        HStack(spacing: RvSpace.m) {
            CommunityAvatar(person: crew.owner, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(crew.name).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(1)
                Text(crew.partyName).rvStyle(RvType.label).foregroundStyle(Rv.redText).lineLimit(1)
                Text("\(crew.members)/\(crew.maxMembers) · \(CommunityTime.dayAndTime(crew.partyStartsAt))")
                    .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
            }
            Spacer(minLength: 0)
            RvButton(crew.members >= crew.maxMembers ? "FULL" : "JOIN", variant: .secondary,
                     enabled: crew.members < crew.maxMembers, loading: busy, height: 40, action: onJoin)
                .frame(width: 92)
        }
        .padding(RvSpace.l)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
    }
}

struct CreateCrewSheet: View {
    var partyID: String?
    var city: String?
    let onCreated: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var party: Event?
    @State private var name = ""
    @State private var open = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        CommunitySheet(title: "Start a crew", action: "CREATE CREW", busy: busy,
                       canSubmit: party != nil && !name.trimmingCharacters(in: .whitespaces).isEmpty && name.count <= 60,
                       error: error, onClose: { dismiss() }, onSubmit: submit) {
            PartyPickerField(selection: $party, city: city)
            CommunityField(title: "Crew name", text: $name, prompt: "Warehouse gang", limit: 60)
            Toggle(isOn: $open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open to other ravers").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                    Text(open ? "Anyone going can find and join it (up to 12)." : "Only people with your code can join.")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
            }
            .tint(Rv.red)
        }
        .task {
            await UpcomingParties.shared.load()
            if let partyID, party == nil { party = UpcomingParties.shared.events.first { $0.id == partyID } }
        }
    }

    private func submit() {
        guard let party else { return }
        busy = true
        error = nil
        Task {
            do {
                let result = try await CommunityService.createCrew(party: party.id, name: name, open: open)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
                if let id = result.id { onCreated(id) }
            } catch { self.error = CommunityError.describe(error) }
            busy = false
        }
    }
}

struct JoinCrewSheet: View {
    let onJoined: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        CommunitySheet(title: "Join with a code", action: "JOIN CREW", busy: busy,
                       canSubmit: code.filter { $0.isLetter || $0.isNumber }.count == 6,
                       error: error, onClose: { dismiss() }, onSubmit: submit) {
            CommunityField(title: "6-character code", text: $code, prompt: "A1B2C3", limit: 6)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
            Text("Ask whoever started the crew to share its code from the crew's chat.")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
        }
        .presentationDetents([.medium])
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            do {
                let id = try await CommunityService.join(code: code.filter { $0.isLetter || $0.isNumber }.uppercased())
                dismiss()
                onJoined(id)
            } catch { self.error = CommunityError.describe(error) }
            busy = false
        }
    }
}

// MARK: - Group chat

@MainActor
@Observable
final class GroupChatStore {
    let groupID: String
    private(set) var group: GroupDetail?
    private(set) var messages: [GroupMessage] = []
    private(set) var outbox: [OutgoingMessage] = []
    private(set) var loaded = false
    private(set) var error: String?
    private var loading = false

    init(groupID: String) { self.groupID = groupID }

    var lines: [ChatLine] {
        ChatOutbox.merge(messages.map {
            ChatLine(id: $0.id, text: $0.body, isMine: $0.isMine, sender: $0.isMine ? nil : $0.sender.name, sentAt: $0.createdAt)
        }, outbox)
    }

    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false; loaded = true }
        do {
            async let detail = CommunityService.group(groupID)
            async let thread = CommunityService.messages(groupID)
            let (d, t) = try await (detail, thread)
            group = d
            messages = t
            error = nil
        } catch {
            self.error = CommunityError.describe(error)
        }
    }

    func send(_ text: String) -> Bool {
        guard group != nil, let clean = ChatOutbox.clean(text) else { return false }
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
            try await CommunityService.send(groupID, id: uuid, body: item.text)
            await load()
            outbox.removeAll { $0.id == item.id }
        } catch {
            if let i = outbox.firstIndex(where: { $0.id == item.id }) { outbox[i].state = .failed }
        }
    }
}

struct GroupChatView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store: GroupChatStore
    @State private var live = CommunityLive()
    @State private var draft = ""
    @State private var showMembers = false
    @State private var confirmLeave = false

    init(groupID: String) { _store = State(initialValue: GroupChatStore(groupID: groupID)) }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar(store.group?.name ?? "Group", onBack: { dismiss() }) {
                if store.group != nil {
                    CircleIconButton("person.2", label: "Members and settings") { showMembers = true }
                }
            }
            if let g = store.group {
                HStack(spacing: RvSpace.s) {
                    Image(systemName: g.kind == "ride" ? "car.fill" : g.kind == "ticket" ? "ticket.fill" : "person.3.fill")
                        .font(.system(size: 12)).foregroundStyle(Rv.red)
                    Text("\(g.partyName?.uppercased() ?? "GROUP") · \(g.members.count) \(g.members.count == 1 ? "MEMBER" : "MEMBERS")")
                        .rvStyle(RvType.monoS).foregroundStyle(Rv.redText).lineLimit(1)
                    Spacer(minLength: 0)
                    if let code = g.inviteCode {
                        ShareLink(item: "Join my crew for \(g.partyName ?? "the party") on RAVERS.IN — Community › Find My Crew › code \(code)") {
                            Label(code, systemImage: "square.and.arrow.up").rvStyle(RvType.monoS).foregroundStyle(Rv.text)
                                .padding(.horizontal, 10).frame(minHeight: 30).overlay(Capsule().stroke(Rv.border))
                        }
                        .accessibilityLabel("Share invite code \(code)")
                    }
                }
                .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
                if g.kind == "ticket" {
                    RvBanner(message: "Check the ticket before you pay. Never pay a stranger in advance.", symbol: "shield.lefthalf.filled")
                        .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.s)
                }
            }
            content.frame(maxHeight: .infinity)
        }
        .frame(maxWidth: 560).frame(maxWidth: .infinity)
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task {
            await store.load()
            live.start("group", tables: [.init(name: "community_group_messages", filter: .eq("group_id", value: store.groupID))],
                       poll: .seconds(20)) { await store.load() }
        }
        .onDisappear { live.stop() }
        .sheet(isPresented: $showMembers) { members }
        .confirmationDialog("Leave this group?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) {
                Task { try? await CommunityService.leave(store.groupID); dismiss() }
            }
        } message: {
            Text("You'll stop getting its messages. You can rejoin a crew with its code.")
        }
    }

    @ViewBuilder private var content: some View {
        if !store.loaded {
            RvLoader().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.group == nil {
            RvEmptyState(symbol: "lock", title: "Can't open this group", message: store.error ?? "You're not in this group any more.",
                         actionTitle: "Try again", onAction: { Task { await store.load() } })
                .frame(maxHeight: .infinity)
        } else {
            SocialChatThread(items: store.lines) { m in
                SocialMessageBubble(text: m.text, isMine: m.isMine, sender: m.sender, sentAt: m.sentAt, state: m.state,
                                    onRetry: { store.retry(m.id) }, onDiscard: { store.discard(m.id) })
            } empty: {
                RvEmptyState(symbol: "bubble.left.and.bubble.right", title: "Say hi",
                             message: "Plan where to meet. When the network drops at the venue, agree a spot now.")
            }
            .refreshable { await store.load() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SocialChatComposer(draft: $draft, enabled: true, isSending: false) {
                    if store.send(draft) { draft = "" }
                }
            }
        }
    }

    private var members: some View {
        NavigationStack {
            List {
                if let g = store.group {
                    Section("\(g.members.count) of \(g.maxMembers)") {
                        ForEach(g.members) { m in
                            HStack(spacing: RvSpace.m) {
                                CommunityAvatar(person: m.person, size: 34)
                                Text(m.name).foregroundStyle(Rv.text)
                                Spacer()
                                if m.role == "owner" { Text("Started it").font(.footnote).foregroundStyle(Rv.textDim) }
                            }
                            .swipeActions {
                                Button("Report", role: .destructive) {
                                    Task { try? await CommunityService.report(m.id, reason: "harassment"); await store.load() }
                                }
                            }
                            .listRowBackground(Rv.surface)
                        }
                    }
                    Section {
                        Button("Leave group", role: .destructive) { showMembers = false; confirmLeave = true }
                            .listRowBackground(Rv.surface)
                    } footer: {
                        Text("Swipe left on someone to report and block them.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Rv.background)
            .navigationTitle(store.group?.name ?? "Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showMembers = false } } }
        }
        .environment(\.colorScheme, .dark)
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Leaderboard

struct LeaderboardView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("party.city") private var savedCity = ""
    @State private var rows = CommunityList<LeaderRow>()
    @State private var live = CommunityLive()
    @State private var showCityPicker = false
    @State private var showInfo = false

    private var city: String? { savedCity.isEmpty ? nil : savedCity }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: RvSpace.m) {
                CommunityHeader("Leaderboard", city: city ?? "All cities", onCity: { showCityPicker = true }, onBack: { dismiss() }) {
                    CircleIconButton("info.circle", label: "How points work") { showInfo = true }
                }
                Text("THE LAST 30 DAYS").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                if rows.items.count >= 3 { podium }
                CommunityListState(loaded: rows.loaded, isEmpty: rows.items.isEmpty, error: rows.error,
                                   emptySymbol: "trophy", emptyTitle: "No points yet",
                                   emptyMessage: "Post, offer rides and start crews to climb the board.",
                                   onRetry: { Task { await reload() } })
                ForEach(Array(rows.items.enumerated()).filter { $0.offset >= (rows.items.count >= 3 ? 3 : 0) }, id: \.element.id) { i, row in
                    HStack(spacing: RvSpace.m) {
                        Text("\(i + 1)").rvStyle(RvType.readoutM).foregroundStyle(Rv.textDim).frame(width: 34)
                        CommunityAvatar(person: row.person, size: 38)
                        Text(row.isMe ? "You" : row.person.name).rvStyle(RvType.titleS).foregroundStyle(row.isMe ? Rv.redText : Rv.text)
                        Spacer()
                        Text("\(row.points) pts").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
                    }
                    .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
                    .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(row.isMe ? Rv.redTint : Rv.surface0))
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xxxl)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await reload() }
        .task(id: savedCity) {
            await reload()
            live.start("board", tables: [.init(name: "community_posts"), .init(name: "community_rides")], poll: .seconds(60)) { await reload() }
        }
        .onDisappear { live.stop() }
        .fullScreenCover(isPresented: $showCityPicker) {
            CityPickerView(current: city, partyCounts: [:]) { picked in savedCity = picked ?? "" }
        }
        .alert("How points work", isPresented: $showInfo) {
            Button("Got it", role: .cancel) {}
        } message: {
            Text("Offer a ride: 5 · Start a crew: 3 · Post: 2 · Give someone a seat: 2 · Each like on your posts: 1. Counted over the last 30 days.")
        }
    }

    private var podium: some View {
        HStack(alignment: .bottom, spacing: RvSpace.m) {
            place(rows.items[1], rank: 2, height: 96)
            place(rows.items[0], rank: 1, height: 128)
            place(rows.items[2], rank: 3, height: 76)
        }
        .padding(.vertical, RvSpace.l)
    }

    private func place(_ row: LeaderRow, rank: Int, height: CGFloat) -> some View {
        VStack(spacing: RvSpace.s) {
            CommunityAvatar(person: row.person, size: rank == 1 ? 64 : 52)
                .overlay(alignment: .top) {
                    if rank == 1 { Image(systemName: "crown.fill").foregroundStyle(Rv.warning).offset(y: -18) }
                }
            Text(row.isMe ? "You" : row.person.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
            Text("\(row.points) pts").rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
            RoundedRectangle(cornerRadius: RvRadius.s)
                .fill(rank == 1 ? AnyShapeStyle(Rv.redCTA) : AnyShapeStyle(Rv.surface2))
                .frame(height: height)
                .overlay(Text("\(rank)").rvStyle(RvType.displayM).foregroundStyle(Rv.text))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Rank \(rank), \(row.person.name), \(row.points) points")
    }

    private func reload() async { await rows.load { try await CommunityService.leaderboard(city: city) } }
}
