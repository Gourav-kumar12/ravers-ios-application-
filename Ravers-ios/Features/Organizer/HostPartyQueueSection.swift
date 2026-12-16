import SwiftUI

// Organizer requests (super admins): Host a Party requests by status. Approve creates a DRAFT party (not public)
// and offers to open it in the existing party editor, where the super admin adds official images, sets the
// tiers and publishes. Publishing flips the request to `published` and makes the organizer the party's admin.
// The server re-checks super admin on every call (NOT_ADMIN otherwise).

/// The Organizer home's entry: pending count and a link to the full queue.
struct HostPartyRequestsEntry: View {
    @State private var pending: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Organizer requests")
            NavigationLink { HostPartyRequestsView() } label: {
                RvCard {
                    HStack(spacing: RvSpace.m) {
                        Image(systemName: "tray.full.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(Rv.red)
                            .frame(width: 40, height: 40).background(Circle().fill(Rv.redTint))
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Text("Host a Party requests").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                            Text(pending.map { $0 == 0 ? "Nothing waiting" : "\($0) waiting for review" } ?? "Review, approve or reject")
                                .rvStyle(RvType.bodyS).foregroundStyle(pending ?? 0 > 0 ? Rv.warning : Rv.textMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        ProfileChevron()
                    }
                }
            }
            .buttonStyle(RvPressStyle(scale: 0.98))
            NavigationLink { HostPartyEarningsView() } label: {
                RvCard {
                    HStack(spacing: RvSpace.m) {
                        Image(systemName: "indianrupeesign.circle.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(Rv.red)
                            .frame(width: 40, height: 40).background(Circle().fill(Rv.redTint))
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Text("Organizer earnings").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                            Text("Tickets, token money and receivers per organizer").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        ProfileChevron()
                    }
                }
            }
            .buttonStyle(RvPressStyle(scale: 0.98))
        }
        .task { pending = try? await HostPartyService.list(status: .pending).count }
    }
}

/// Full screen: filter chips and the request cards.
struct HostPartyRequestsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var editor = PartyEditorStore()
    @State private var editing: EditTarget?

    struct EditTarget: Identifiable, Hashable { let id: String }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Organizer requests", onBack: { dismiss() })
            HostPartyQueueSection(editor: editor) { partyID in editing = EditTarget(id: partyID) }
        }
        .orgScreen()
        .navigationDestination(item: $editing) { target in
            PartyEditorView(store: editor, isNew: false, draft: editor.draft(for: target.id) ?? PartyDraft(),
                            status: editor.status(for: target.id) ?? "draft",
                            everPublished: editor.status(for: target.id) == "published", isSuperAdmin: true)
                .hidesLivePayBar()
        }
    }
}

struct HostPartyQueueSection: View {
    let editor: PartyEditorStore
    /// Opens the existing party editor for a party id (already loaded into `editor`).
    let openEditor: (String) -> Void

    @State private var filter: HostPartyStatus? = .pending
    @State private var requests: [HostPartyRequest] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var actionError: String?
    @State private var approving: HostPartyRequest?
    @State private var rejecting: HostPartyRequest?
    @State private var approvedPartyID: String?
    @State private var busyID: String?
    @State private var live = CommunityLive()

    private let filters: [HostPartyStatus?] = [.pending, .approved, .published, .rejected, nil]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: RvSpace.s) {
                    ForEach(filters, id: \.self) { f in
                        OrgSelectChip(f?.label ?? "All", selected: filter == f) { filter = f }
                    }
                }
                .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xs)
            }
            .scrollIndicators(.hidden)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    content
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxxl)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .refreshable { await load() }
        }
        // Runs again when coming back from the party editor, so a publish shows at once.
        .task {
            await load()
            live.start("host-queue", tables: [.init(name: "host_party_requests")]) { await load() }
            await editor.loadPages()
        }
        .onChange(of: filter) { _, _ in
            loaded = false
            requests = []
            Task { await load() }
        }
        .onDisappear { live.stop() }
        .orgConfirmDialog(approving != nil, title: "Approve \(approving?.partyName ?? "this party")?",
                          message: "Creates a draft party page from these details. It stays hidden until you add the official images, check the tickets and publish it in the party editor.",
                          confirmTitle: "APPROVE", destructive: false, loading: busyID != nil,
                          onConfirm: { if let r = approving { approve(r) } },
                          onDismiss: { if busyID == nil { approving = nil } })
        .orgConfirmDialog(approvedPartyID != nil, title: "Approved",
                          message: "The draft party is ready. Open it in the party editor to add official images, edit tiers and publish.",
                          confirmTitle: "OPEN IN PARTY EDITOR", dismissTitle: "Later", destructive: false,
                          onConfirm: { if let id = approvedPartyID { approvedPartyID = nil; open(id) } },
                          onDismiss: { approvedPartyID = nil })
        .sheet(item: $rejecting) { request in
            RejectSheet(request: request) { note in try await reject(request, note: note) }
                .presentationDetents([.medium, .large])
                .presentationBackground(Rv.surface)
        }
        .profileAlert("Couldn't update the request", message: $actionError)
    }

    @ViewBuilder private var content: some View {
        if let error, requests.isEmpty {
            RvErrorState(message: error, title: "Couldn't load") { Task { await load() } }
        } else if !loaded {
            RvLoader(barWidth: 3, height: 20).frame(maxWidth: .infinity).padding(RvSpace.xl)
        } else if requests.isEmpty {
            RvEmptyState(symbol: "tray", title: filter == .pending ? "Nothing to review" : "No requests",
                         message: filter == .pending ? "New Host a Party requests show here as they arrive."
                                                     : "No \(filter?.label.lowercased() ?? "") requests yet.")
        } else {
            if let error { RvBanner(message: "Couldn't refresh. \(error)", actionTitle: "RETRY") { Task { await load() } } }
            Text("\(requests.count) \(requests.count == 1 ? "request" : "requests") · updates live")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            ForEach(requests) { request in
                RequestCard(request: request, busy: busyID == request.id,
                            onApprove: { approving = request },
                            onReject: { rejecting = request },
                            onOpenParty: { id in open(id) })
            }
        }
    }

    private func load() async {
        let asked = filter
        do {
            let list = try await HostPartyService.list(status: asked)
            guard asked == filter else { return }   // the filter changed while loading
            requests = list
            error = nil
        } catch {
            guard asked == filter else { return }
            self.error = HostPartyError.from(error).errorDescription
        }
        loaded = true
    }

    private func approve(_ request: HostPartyRequest) {
        busyID = request.id
        Task {
            defer { busyID = nil; approving = nil }
            do {
                let partyID = try await HostPartyService.review(id: request.id, approve: true, note: nil)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                await load()
                if let partyID, !partyID.isEmpty { approvedPartyID = partyID }
            } catch {
                actionError = HostPartyError.from(error).errorDescription
                await load()
            }
        }
    }

    private func reject(_ request: HostPartyRequest, note: String) async throws {
        busyID = request.id
        defer { busyID = nil }
        do {
            _ = try await HostPartyService.review(id: request.id, approve: false, note: note)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await load()
        } catch {
            await load()
            throw error
        }
    }

    /// Loads the party pages (a super admin's include drafts) and opens the editor for `partyID`.
    private func open(_ partyID: String) {
        Task {
            if editor.rows[partyID] == nil { await editor.loadPages() }
            if editor.rows[partyID] != nil {
                openEditor(partyID)
            } else {
                actionError = "The party page \(partyID) isn't visible yet. Pull to refresh and try again."
            }
        }
    }
}

// MARK: - Card

private struct RequestCard: View {
    let request: HostPartyRequest
    let busy: Bool
    let onApprove: () -> Void
    let onReject: () -> Void
    let onOpenParty: (String) -> Void
    @State private var expanded = false

    var body: some View {
        RvCard {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                header
                organizer
                VStack(alignment: .leading, spacing: RvSpace.xs) {
                    if let when = hostPartyWhen(request.startsAt, request.endsAt) { HostInfoLine(symbol: "calendar", text: when, color: Rv.text) }
                    HostInfoLine(symbol: "mappin", text: [request.venue, request.city].filter { !$0.isEmpty }.joined(separator: ", "), color: Rv.text)
                    if !request.address.isEmpty { HostInfoLine(symbol: "map", text: request.address) }
                }
                if !request.imagePaths.isEmpty { HostPhotoStrip(paths: request.imagePaths) }
                if !request.description.isEmpty {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow("Description")
                        Text(request.description).rvStyle(RvType.bodyS).foregroundStyle(Rv.text)
                            .lineLimit(expanded ? nil : 4).fixedSize(horizontal: false, vertical: true)
                        if request.description.count > 220 {
                            TextAction(expanded ? "Show less" : "Show more", color: Rv.textMuted) { expanded.toggle() }
                        }
                    }
                }
                if !request.tiers.isEmpty {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow("Tickets · \(Fmt.number(request.ticketCount)) total")
                        HostTierTable(tiers: request.tiers)
                    }
                }
                if !request.extraInfo.isEmpty {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow("Additional info")
                        Text(request.extraInfo).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let note = request.reviewNote {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow(request.status == .rejected ? "Reason given" : "Review note", color: request.status == .rejected ? Rv.redText : Rv.textMuted)
                        Text(note).rvStyle(RvType.bodyS).foregroundStyle(Rv.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(RvSpace.m).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(request.status == .rejected ? Rv.redTint : Rv.overlay))
                }
                actions
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: RvSpace.m) {
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                if !request.category.isEmpty { Eyebrow(request.category, color: Rv.redText) }
                Text(request.partyName).rvStyle(RvType.titleL).foregroundStyle(Rv.text).lineLimit(3)
                if let sent = request.createdAt {
                    Text("Sent \(sent.formatted(date: .abbreviated, time: .shortened))").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HostStatusPill(status: request.status)
        }
    }

    private var organizer: some View {
        VStack(alignment: .leading, spacing: RvSpace.xs) {
            Eyebrow("Organizer")
            Text(request.organizerLabel).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
            if !request.hostName.isEmpty, request.hostName != request.organizerLabel {
                HostInfoLine(symbol: "person", text: "Contact: \(request.hostName)")
            }
            HStack(spacing: RvSpace.l) {
                if let mail = URL(string: "mailto:\(request.email)"), !request.email.isEmpty {
                    Link(destination: mail) { HostInfoLine(symbol: "envelope", text: request.email, color: Rv.redText) }
                }
            }
            if !request.phone.isEmpty {
                let digits = request.phone.filter { $0.isNumber || $0 == "+" }
                if let tel = URL(string: "tel:\(digits)") {
                    Link(destination: tel) { HostInfoLine(symbol: "phone", text: request.phone, color: Rv.redText) }
                } else {
                    HostInfoLine(symbol: "phone", text: request.phone)
                }
            }
        }
        .padding(RvSpace.m).frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(RvGlass.standard, in: RoundedRectangle(cornerRadius: RvRadius.s, style: .continuous))
    }

    @ViewBuilder private var actions: some View {
        switch request.status {
        case .pending:
            HStack(spacing: RvSpace.s) {
                RvButton("REJECT", variant: .destructive, enabled: !busy, height: 48, action: onReject)
                RvButton("APPROVE", enabled: !busy, loading: busy, symbol: "checkmark", height: 48, action: onApprove)
            }
        case .approved, .published:
            if let partyID = request.partyID {
                VStack(alignment: .leading, spacing: RvSpace.s) {
                    HStack(spacing: RvSpace.s) {
                        Eyebrow("Linked party")
                        Spacer(minLength: 0)
                        if let s = request.partyStatus {
                            RvChip(partyStatusLabel(s), background: s == "published" ? Rv.red.opacity(0.18) : .white.opacity(0.10),
                                   color: s == "cancelled" ? Rv.textMuted : Rv.text)
                        }
                    }
                    Text(partyID).rvStyle(RvType.mono).foregroundStyle(Rv.text).textSelection(.enabled)
                    if request.status == .approved {
                        Text("Draft: add official images, check tiers and publish. Publishing makes the organizer its admin.")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    }
                    RvButton("OPEN IN PARTY EDITOR", variant: request.status == .approved ? .primary : .secondary,
                             symbol: "pencil", height: 48) { onOpenParty(partyID) }
                }
            }
        case .rejected:
            EmptyView()
        }
    }
}

// MARK: - Reject

private struct RejectSheet: View {
    let request: HostPartyRequest
    let onReject: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var sending = false
    @State private var error: String?

    private var trimmed: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { (3...HostPartyLimits.reviewNoteMax).contains(trimmed.count) }

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.l) {
            Text("Reject \(request.partyName)?").rvStyle(RvType.titleL).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
            Text("\(request.organizerLabel) will see this reason with the request.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            OrgField(label: "Reason", text: $reason, placeholder: "e.g. The venue isn't licensed for events after 11 PM",
                     capitalization: .sentences, multiline: true, enabled: !sending,
                     hint: "\(trimmed.count) / 1,000", error: error)
            RvButton("REJECT REQUEST", variant: .destructive, enabled: valid && !sending, loading: sending, height: 52) { send() }
            RvButton("Cancel", variant: .ghost, enabled: !sending, height: 44) { dismiss() }
            Spacer(minLength: 0)
        }
        .padding(RvSpace.xl)
    }

    private func send() {
        sending = true
        error = nil
        Task {
            defer { sending = false }
            do {
                try await onReject(trimmed)
                dismiss()
            } catch {
                self.error = HostPartyError.from(error).errorDescription
            }
        }
    }
}
