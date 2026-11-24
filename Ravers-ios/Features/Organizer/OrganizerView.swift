import SwiftUI

// Organizer (admins and super admins), matching Android features/organizer/OrganizerView.kt: super admins see
// the party pages (Create / Edit) and every party's total first, then the parties with their takings. An admin
// with exactly one party opens straight into it. Polls every 5 s while on screen, plus pull to refresh.

/// How often the overview refreshes while an Organizer screen is visible.
private let organizerPollSeconds: Double = 5

/// "SAT, 28 NOV · 9:00 PM" from a server timestamp.
func organizerPartyDate(_ startsAt: String?) -> String? { startsAt.flatMap(PartyRow.date).map(Fmt.dateBadge) }

/// The editor's chip for a party status: "Draft", "Live", "Cancelled".
func partyStatusLabel(_ status: String) -> String {
    switch status { case "published": "Live"; case "cancelled": "Cancelled"; default: "Draft" }
}

private func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

/// Top bar, pull to refresh and the shared loading / error states around an Organizer list.
private struct OrganizerScaffold<Content: View>: View {
    let title: String
    let store: OrganizerStore
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar(title, onBack: { dismiss() })
            if store.overview == nil, let error = store.error {
                RvErrorState(message: error, title: "Couldn't load") { Task { await store.refresh() } }
                Spacer(minLength: 0)
            } else if store.overview == nil {
                Spacer(minLength: 0)
                RvLoader(barWidth: 4, height: 28)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                        // A failed poll keeps the last totals on screen, marked as stale.
                        if let error = store.error {
                            RvBanner(message: "Couldn't refresh. Showing the last totals. \(error)", actionTitle: "RETRY") {
                                Task { await store.refresh() }
                            }
                        }
                        content()
                    }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxxl)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                .refreshable { await store.refresh() }
            }
        }
        .orgScreen()
        .task {
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(organizerPollSeconds))
            }
        }
    }
}

/// Organizer home: the party list, or straight into an admin's only party.
struct OrganizerView: View {
    @Environment(OrganizerStore.self) private var store
    @State private var editor = PartyEditorStore()
    @State private var editing: EditTarget?

    struct EditTarget: Identifiable, Hashable { let id: String; let isNew: Bool }

    private var singleParty: Int? {
        guard store.overview != nil, store.role != .superAdmin, store.parties.count == 1 else { return nil }
        return store.parties[0].eid
    }

    var body: some View {
        Group {
            if let eid = singleParty {
                OrganizerPartyView(eid: eid)
            } else {
                OrganizerScaffold(title: "Organizer", store: store) { rows }
            }
        }
        .navigationDestination(item: $editing) { target in
            PartyEditorView(store: editor, isNew: target.isNew,
                            draft: target.isNew ? PartyDraft() : (editor.draft(for: target.id) ?? PartyDraft()),
                            status: target.isNew ? "draft" : (editor.status(for: target.id) ?? "draft"),
                            everPublished: !target.isNew && store.parties.contains { $0.eventRef == target.id })
        }
        .onAppear { Task { await loadPages() } }
        .onChange(of: store.role) { _, _ in Task { await loadPages() } }
    }

    private func loadPages() async {
        if store.role == .superAdmin { await editor.loadPages() }
    }

    @ViewBuilder private var rows: some View {
        if store.role == .superAdmin {
            partyPages
            grandTotal
        }
        if store.parties.isEmpty {
            RvEmptyState(symbol: "party.popper", title: "No parties yet",
                         message: "Your parties show here once RAVERS.IN makes you an admin of one.")
        } else {
            SectionHeader("Parties")
            ForEach(store.parties) { party in
                NavigationLink { OrganizerPartyView(eid: party.eid) } label: { PartyCard(party: party) }
                    .buttonStyle(RvPressStyle(scale: 0.98))
            }
        }
    }

    /// Super admins: "Create party" and every party page (drafts included) with its status and Edit.
    @ViewBuilder private var partyPages: some View {
        SectionHeader("Party pages")
        RvButton("CREATE PARTY", symbol: "plus", height: 48) { editing = EditTarget(id: UUID().uuidString, isNew: true) }
        if let error = editor.listError { RvBanner(message: "Couldn't load the party pages. \(error)") }
        if editor.pages.isEmpty && editor.listError == nil && !editor.loadedOnce {
            RvLoader(barWidth: 3, height: 20).frame(maxWidth: .infinity).padding(RvSpace.l)
        }
        ForEach(editor.pages) { page in
            Button { editing = EditTarget(id: page.id, isNew: false) } label: { PageCard(page: page) }
                .buttonStyle(RvPressStyle(scale: 0.98))
                .accessibilityHint("Edit this party")
        }
    }

    private var grandTotal: some View {
        RvCard {
            Eyebrow("All parties")
            RaveTokenAmount(amount: store.parties.reduce(0) { $0 + $1.total }, numberStyle: RvType.displayL)
                .padding(.top, RvSpace.s)
            Text(plural(store.parties.count, "party", "parties")).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                .padding(.top, RvSpace.xs)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PageCard: View {
    let page: PartyPage
    var body: some View {
        RvCard {
            HStack(spacing: RvSpace.m) {
                VStack(alignment: .leading, spacing: RvSpace.xs) {
                    if let d = page.startsAt { Eyebrow(Fmt.dateBadge(d)) }
                    Text(page.name).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(2).multilineTextAlignment(.leading)
                    Text([page.venue, page.city].filter { !$0.isEmpty }.joined(separator: ", "))
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: RvSpace.s) {
                    RvChip(partyStatusLabel(page.status),
                           background: page.status == "published" ? Rv.red.opacity(0.18) : .white.opacity(0.10),
                           color: page.status == "cancelled" ? Rv.textMuted : Rv.text)
                    Text("Edit").rvStyle(RvType.label).foregroundStyle(Rv.redText)
                        .frame(minHeight: 32).padding(.horizontal, RvSpace.xs)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PartyCard: View {
    let party: PartyTotals
    var body: some View {
        RvCard {
            HStack(spacing: RvSpace.m) {
                VStack(alignment: .leading, spacing: RvSpace.xs) {
                    if let d = organizerPartyDate(party.startsAt) { Eyebrow(d) }
                    Text(party.name).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(2).multilineTextAlignment(.leading)
                    Text(plural(party.admins.count, "admin", "admins")).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: RvSpace.xs) {
                    RaveTokenAmount(amount: party.total)
                    if party.status != "open" { RvChip(party.status) }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - One party

/// One party: header, TAKE PAYMENT, party total, the team ranked by takings, and super admin controls.
struct OrganizerPartyView: View {
    let eid: Int
    @Environment(OrganizerStore.self) private var store
    @Environment(WalletStore.self) private var wallet
    @State private var email = ""
    @State private var message: String?
    @State private var messageIsError = false
    @State private var busy = false
    @State private var removing: AdminTotal?
    @State private var takingPayment = false

    private var party: PartyTotals? { store.parties.first { $0.eid == eid } }

    var body: some View {
        OrganizerScaffold(title: party?.name ?? "Party", store: store) {
            if let party { content(party) } else {
                RvEmptyState(symbol: "party.popper", title: "Party not found", message: OrganizerMessages.forCode("NOT_FOUND"))
            }
        }
        .navigationDestination(isPresented: $takingPayment) {
            OrganizerTakePaymentView(eid: eid, partyName: party?.name)
        }
        .orgConfirmDialog(removing != nil, title: "Remove admin?",
                          message: removing.map { "\($0.label) will no longer be able to take payments at \(party?.name ?? "this party")." },
                          confirmTitle: "REMOVE", loading: busy,
                          onConfirm: {
                              guard let address = removing?.email, !address.isEmpty else { removing = nil; return }
                              setAdmin(address, add: false) { removing = nil }
                          },
                          onDismiss: { if !busy { removing = nil } })
    }

    @ViewBuilder private func content(_ party: PartyTotals) -> some View {
        VStack(alignment: .leading, spacing: RvSpace.xs) {
            if let d = organizerPartyDate(party.startsAt) { Eyebrow(d) }
            Text(party.name).rvStyle(RvType.displayM).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
            if party.status != "open" { RvChip(party.status).padding(.top, RvSpace.xs) }
        }
        if wallet.isEnabled {
            VStack(alignment: .leading, spacing: RvSpace.s) {
                RvButton("TAKE PAYMENT", enabled: party.status == "open", symbol: "qrcode") { takingPayment = true }
                if party.status != "open" {
                    Text("This party isn't taking payments.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
            }
        }
        RvCard {
            Eyebrow("Party total")
            RaveTokenAmount(amount: party.total, numberStyle: RvType.displayL).padding(.top, RvSpace.s)
        }
        .accessibilityElement(children: .combine)
        SectionHeader("Team")
        if party.admins.isEmpty {
            Text("No admins yet.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
        } else {
            RvCard(padding: 0) {
                ForEach(Array(party.admins.enumerated()), id: \.element.id) { i, admin in
                    if i > 0 { RvDivider() }
                    AdminRow(rank: i + 1, admin: admin, you: admin.userId.lowercased() == store.userID,
                             onRemove: store.canManageAdmins && admin.isPartyAdmin && admin.email?.isEmpty == false
                                 ? { removing = admin } : nil)
                }
                .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.xs)
            }
        }
        if store.canManageAdmins {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                SectionHeader("Add admin")
                OrgField(label: "Email", text: $email, placeholder: "name@example.com", keyboard: .emailAddress,
                         enabled: !busy, hint: "They need a RAVERS account with this email.")
                    .onChange(of: email) { _, _ in message = nil }
                RvButton("ADD ADMIN", enabled: !email.trimmingCharacters(in: .whitespaces).isEmpty,
                         loading: busy && removing == nil, symbol: "person.badge.plus", height: 48) {
                    setAdmin(email, add: true)
                }
            }
        }
        if let message {
            Text(message).rvStyle(RvType.bodyS).foregroundStyle(messageIsError ? Rv.redText : Rv.success)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private func setAdmin(_ address: String, add: Bool, onDone: @escaping () -> Void = {}) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            let problem = await store.setAdmin(eid: eid, email: address, add: add)
            busy = false
            messageIsError = problem != nil
            let trimmed = address.trimmingCharacters(in: .whitespaces)
            message = problem ?? (add ? "Added \(trimmed)." : "Removed \(trimmed).")
            if problem == nil && add { email = "" }
            onDone()
        }
    }
}

private struct AdminRow: View {
    let rank: Int
    let admin: AdminTotal
    let you: Bool
    let onRemove: (() -> Void)?

    private var former: Bool { !admin.isPartyAdmin && !you }
    private var last: String? {
        admin.lastAt.flatMap(PartyRow.date).map { "last " + $0.formatted(date: .omitted, time: .shortened) }
    }
    private var payments: String { plural(admin.receipts, "payment", "payments") }

    var body: some View {
        HStack(spacing: RvSpace.m) {
            HStack(spacing: RvSpace.m) {
                Text(String(format: "%02d", rank)).rvStyle(RvType.mono).foregroundStyle(Rv.textDim)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    HStack(spacing: RvSpace.s) {
                        Text(admin.label).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                        if you { RvChip("You", background: Rv.red.opacity(0.18)) }
                        if former { RvChip("Former", color: Rv.textMuted) }
                    }
                    Text([payments, last].compactMap { $0 }.joined(separator: " · "))
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                RaveTokenAmount(amount: admin.total)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([ "Number \(rank)", admin.label, you ? "you" : nil, former ? "former admin" : nil,
                                  OrgTokens.label(admin.total), payments, last ].compactMap { $0 }.joined(separator: ", "))
            if let onRemove {
                CircleIconButton("trash", label: "Remove \(admin.label)", size: 32, iconSize: 16, action: onRemove)
            }
        }
        .padding(.vertical, RvSpace.m)
    }
}
