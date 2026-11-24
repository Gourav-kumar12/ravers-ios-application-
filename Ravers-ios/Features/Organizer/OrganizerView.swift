import PhotosUI
import SwiftUI

/// Organizer home (admins and super admins), matching Android: every party's total, the parties with their
/// team, and, for super admins, the party pages with Create / Edit.
struct OrganizerView: View {
    @Environment(OrganizerStore.self) private var store
    @State private var editor = PartyEditorStore()
    @State private var editing: EditTarget?

    struct EditTarget: Identifiable, Hashable { let id: String; let isNew: Bool }

    var body: some View {
        List {
            if let error = store.error, store.overview == nil {
                Section {
                    ContentUnavailableView {
                        Label("Couldn't load", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("Try again") { Task { await store.refresh() } }
                    }
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ALL PARTIES").font(.brand(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Color.rvTextMuted)
                        Text("\(store.parties.reduce(0) { $0 + $1.total }.formatted()) tokens")
                            .font(.brand(size: 30, weight: .black)).foregroundStyle(Color.rvText)
                        Text("Collected by your team").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                    }
                    .padding(.vertical, 6)
                }
                Section("Parties") {
                    if store.parties.isEmpty && !store.isLoading {
                        Text("Your parties show here once RAVERS.IN makes you an admin of one.")
                            .foregroundStyle(Color.rvTextMuted)
                    }
                    ForEach(store.parties) { party in
                        NavigationLink { OrganizerPartyView(eid: party.eid) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(party.name).font(.brand(.headline))
                                    Spacer()
                                    Text("\(party.total.formatted())").font(.brand(.headline).monospacedDigit())
                                }
                                Text("\(party.admins.filter(\.isPartyAdmin).count) admins · \(party.status.capitalized)")
                                    .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                            }
                        }
                    }
                }
                if store.role == .superAdmin {
                    Section("Party pages") {
                        Button {
                            editing = EditTarget(id: UUID().uuidString, isNew: true)
                        } label: {
                            Label("Create party", systemImage: "plus.circle.fill").font(.brand(.headline))
                        }
                        if let error = editor.listError { Text(error).foregroundStyle(Color.rvRed).font(.brand(.footnote)) }
                        ForEach(editor.pages) { page in
                            Button { editing = EditTarget(id: page.id, isNew: false) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(page.name).font(.brand(.headline)).foregroundStyle(Color.rvText)
                                        Text("\(page.venue), \(page.city)").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(page.statusLabel)
                                        .font(.brand(size: 12, weight: .bold))
                                        .foregroundStyle(page.status == "published" ? Color.green : (page.status == "cancelled" ? Color.rvRed : Color.rvTextMuted))
                                        .padding(.horizontal, 10).padding(.vertical, 4)
                                        .glassEffect(.regular, in: Capsule())
                                    Image(systemName: "chevron.right").foregroundStyle(Color.rvTextMuted)
                                }
                            }
                            .accessibilityHint("Edit this party")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.rvBackground)
        .navigationTitle("Organizer")
        .refreshable { await reload() }
        .task { await reload() }
        .sheet(item: $editing) { target in
            PartyEditorView(store: editor, isNew: target.isNew,
                            draft: target.isNew ? PartyDraft() : (editor.draft(for: target.id) ?? PartyDraft()),
                            status: target.isNew ? nil : editor.status(for: target.id))
        }
    }

    private func reload() async {
        await store.refresh()
        if store.role == .superAdmin { await editor.loadPages() }
    }
}

/// One party: its total and team; super admins can add and remove party admins.
struct OrganizerPartyView: View {
    let eid: Int
    @Environment(OrganizerStore.self) private var store
    @Environment(WalletStore.self) private var wallet
    @State private var takingPayment = false
    @State private var email = ""
    @State private var message: String?
    @State private var working = false
    @State private var removing: AdminTotal?

    private var party: PartyTotals? { store.parties.first { $0.eid == eid } }

    var body: some View {
        List {
            if let party {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("PARTY TOTAL").font(.brand(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Color.rvTextMuted)
                        Text("\(party.total.formatted()) tokens").font(.brand(size: 30, weight: .black))
                    }
                    .padding(.vertical, 6)
                }
                if wallet.isEnabled {
                    Section {
                        Button { takingPayment = true } label: {
                            Label("Take payment", systemImage: "qrcode.viewfinder").font(.brand(.headline))
                        }
                        .disabled(party.status != "open")
                        if party.status != "open" {
                            Text("This party isn't taking payments.").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                        }
                    }
                }
                Section("Team") {
                    if party.admins.isEmpty { Text("No admins yet.").foregroundStyle(Color.rvTextMuted) }
                    ForEach(Array(party.admins.enumerated()), id: \.element.id) { i, admin in
                        let you = admin.userId.lowercased() == store.userID
                        HStack(spacing: 12) {
                            Text(String(format: "%02d", i + 1)).font(.brand(.body).monospacedDigit()).foregroundStyle(Color.rvTextMuted)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(admin.label).font(.brand(.headline)).lineLimit(1)
                                    if you { tag("You", .rvRed) }
                                    if !admin.isPartyAdmin && !you { tag("Former", .rvTextMuted) }
                                }
                                Text("\(admin.receipts) payments").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                            }
                            Spacer()
                            Text(admin.total.formatted()).font(.brand(.headline).monospacedDigit())
                        }
                        .swipeActions {
                            if store.canManageAdmins && admin.isPartyAdmin && admin.email?.isEmpty == false {
                                Button("Remove", role: .destructive) { removing = admin }
                            }
                        }
                    }
                }
                if store.canManageAdmins {
                    Section {
                        TextField("Email", text: $email)
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button(working ? "Adding…" : "Add admin") {
                            Task {
                                working = true
                                message = await store.setAdmin(eid: eid, email: email, add: true)
                                if message == nil { email = "" }
                                working = false
                            }
                        }
                        .disabled(working || email.trimmingCharacters(in: .whitespaces).isEmpty)
                        if let message { Text(message).foregroundStyle(Color.rvRed).font(.brand(.footnote)) }
                    } header: { Text("Add admin") } footer: { Text("They need a RAVERS account with this email.") }
                }
            } else {
                ContentUnavailableView("Party not found", systemImage: "party.popper",
                                       description: Text(OrganizerMessages.forCode("NOT_FOUND")))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.rvBackground)
        .navigationTitle(party?.name ?? "Party")
        .refreshable { await store.refresh() }
        .sheet(isPresented: $takingPayment, onDismiss: { Task { await store.refresh() } }) {
            TakePaymentView(eid: eid, partyName: party?.name ?? "Party")
        }
        .confirmationDialog("Remove admin?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { admin in
            Button("Remove \(admin.label)", role: .destructive) {
                Task { message = await store.setAdmin(eid: eid, email: admin.email ?? "", add: false) }
            }
        } message: { _ in Text("They'll stop being able to take payments at this party. Their past totals stay.") }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.brand(size: 11, weight: .bold)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// Create or edit a party page (super admins). Saves with `party_save`; Publish / Unpublish / Cancel with
/// `party_set_status`.
struct PartyEditorView: View {
    let store: PartyEditorStore
    let isNew: Bool
    @State var draft: PartyDraft
    let status: String?
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var idFollowsName: Bool
    @State private var posterItem: PhotosPickerItem?
    @State private var uploading = false
    @State private var confirmCancel = false

    init(store: PartyEditorStore, isNew: Bool, draft: PartyDraft, status: String?) {
        self.store = store
        self.isNew = isNew
        self.status = status
        _draft = State(initialValue: draft)
        _idFollowsName = State(initialValue: isNew)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Basics") {
                    TextField("Name", text: $draft.name)
                        .onChange(of: draft.name) { _, v in if idFollowsName { draft.id = PartyDraft.slug(v) } }
                    TextField("Page id", text: $draft.id)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(!isNew)
                        .onChange(of: draft.id) { _, v in if v != PartyDraft.slug(draft.name) { idFollowsName = false } }
                    TextField("Venue", text: $draft.venue)
                    TextField("City", text: $draft.city)
                    TextField("Address (optional)", text: $draft.address)
                    TextField("Genres, comma separated", text: $draft.genres)
                }
                Section("Time") {
                    DatePicker("Doors", selection: $draft.startsAt)
                    DatePicker("Ends", selection: $draft.endsAt)
                }
                Section("Poster") {
                    PhotosPicker(selection: $posterItem, matching: .images) {
                        Label(uploading ? "Uploading…" : (draft.posterPath.isEmpty ? "Choose poster" : "Replace poster"),
                              systemImage: "photo")
                    }
                    .disabled(uploading || draft.id.count < 3)
                    if !draft.posterPath.isEmpty {
                        Text(draft.posterPath).font(.brand(.caption).monospacedDigit()).foregroundStyle(Color.rvTextMuted)
                    }
                }
                Section("About") {
                    TextField("Section title (THE ROOM)", text: $draft.aboutTitle)
                    TextField("About the night", text: $draft.about, axis: .vertical).lineLimit(3...8)
                }
                Section {
                    ForEach($draft.passes) { $tier in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                TextField("Id (p1)", text: $tier.passID).textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .frame(width: 80)
                                TextField("Name", text: $tier.name)
                            }
                            HStack {
                                TextField("Price ₹", text: $tier.price).keyboardType(.numberPad)
                                TextField("Capacity", text: $tier.capacity).keyboardType(.numberPad)
                            }
                            TextField("Perks, comma separated", text: $tier.perks)
                        }
                    }
                    .onDelete { draft.passes.remove(atOffsets: $0) }
                    Button("Add pass", systemImage: "plus") {
                        draft.passes.append(.init(passID: "p\(draft.passes.count + 1)"))
                    }
                } header: { Text("Passes") } footer: { Text("A pass with sales can't be removed or repriced.") }
                Section("Lineup") {
                    ForEach($draft.lineup) { $slot in
                        HStack {
                            TextField("21:00", text: $slot.time).frame(width: 64)
                            TextField("Artist", text: $slot.artist)
                            Toggle("Headline", isOn: $slot.isHeadline).labelsHidden()
                                .accessibilityLabel("Headline set")
                        }
                    }
                    .onDelete { draft.lineup.remove(atOffsets: $0) }
                    Button("Add set", systemImage: "plus") { draft.lineup.append(.init()) }
                }
                if let status, !isNew {
                    Section("Status: \(status == "published" ? "Live" : status.capitalized)") {
                        if status == "draft" {
                            Button("Publish") { change("published") }
                        } else if status == "published" {
                            Button("Unpublish (back to draft)") { change("draft") }
                            Button("Cancel party", role: .destructive) { confirmCancel = true }
                        }
                    }
                }
                if let message {
                    Section { Text(message).foregroundStyle(Color.rvRed) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.rvBackground)
            .navigationTitle(isNew ? "New party" : "Edit party")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(store.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if store.busy { ProgressView() } else {
                        Button(isNew ? "Save draft" : "Save") {
                            Task {
                                message = await store.save(draft, isNew: isNew)
                                if message == nil { dismiss() }
                            }
                        }
                    }
                }
            }
            .interactiveDismissDisabled(store.busy || uploading)
            .onChange(of: posterItem) { _, item in
                guard let item else { return }
                Task { await upload(item) }
            }
            .confirmationDialog("Cancel this party?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("Cancel party", role: .destructive) { change("cancelled") }
            } message: {
                Text("It disappears from the feed and can't be booked any more. This can't be undone.")
            }
        }
    }

    private func change(_ next: String) {
        Task {
            message = await store.setStatus(draft.id, next)
            if message == nil { dismiss() }
        }
    }

    private func upload(_ item: PhotosPickerItem) async {
        uploading = true
        defer { uploading = false; posterItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            message = "Couldn't read that image."
            return
        }
        // Long side ≤ 1600 px, JPEG.
        let scale = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.82), jpeg.count <= 3_000_000 else {
            message = "That poster is too big. Pick a smaller image."
            return
        }
        do {
            draft.posterPath = try await store.uploadPoster(partyID: draft.id, jpeg: jpeg)
            idFollowsName = false
            message = nil
        } catch {
            message = "Couldn't upload the poster. Check your connection and try again."
        }
    }
}
