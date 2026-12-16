import PhotosUI
import SwiftUI

// The party editor (super admins only; the server refuses everyone else), matching Android
// features/organizer/PartyEditorView.kt: Details, Lineup, Passes, Venue and Review steps, with save / publish /
// unpublish / cancel. Saves with `party_save`; status changes with `party_set_status`.

private enum EditorStep: String, CaseIterable, Identifiable {
    case details = "Details", lineup = "Lineup", passes = "Passes", venue = "Venue", review = "Review"
    var id: String { rawValue }
}

/// The step a draft problem belongs to.
private func stepOf(_ problem: String, in draft: PartyDraft) -> EditorStep {
    if draft.venueProblems.contains(where: { $0.field != "passes.zone_id" && draft.venueProblemLine($0) == problem }) { return .venue }
    if problem.hasPrefix("Pass") || problem.hasPrefix("Add 1–20 passes") { return .passes }
    if problem.hasPrefix("Lineup") { return .lineup }
    return .details
}

private let cancelConfirm = "Refunds every pass as Rave Tokens. This can't be undone."
private let cancelledNote = "This party is cancelled and can't be changed."
/// Bundled posters a party can use (`poster_path` = `bundled:<name>`).
private let stockPosters = ["party-confetti", "party-neon-hands", "party-fairy-lights"]

struct PartyEditorView: View {
    let store: PartyEditorStore
    @State private var isNew: Bool
    @State private var draft: PartyDraft
    @State private var status: String
    @State private var everPublished: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var step: EditorStep = .details
    @State private var message: String?
    @State private var notice: String?
    @State private var idFollowsName: Bool
    @State private var posterItem: PhotosPickerItem?
    @State private var uploading = false
    @State private var confirmCancel = false
    @State private var confirmDelete = false
    /// Super admins may cancel and add a poster before the first save; organizers (party pass) save first.
    let isSuperAdmin: Bool

    init(store: PartyEditorStore, isNew: Bool, draft: PartyDraft, status: String, everPublished: Bool, isSuperAdmin: Bool = true) {
        self.store = store
        self.isSuperAdmin = isSuperAdmin
        _isNew = State(initialValue: isNew)
        _draft = State(initialValue: draft)
        _status = State(initialValue: status)
        _everPublished = State(initialValue: everPublished)
        _idFollowsName = State(initialValue: isNew)
    }

    private var readOnly: Bool { status == "cancelled" }
    private var enabled: Bool { !readOnly }
    private var idEditable: Bool { isNew && draft.posterPath.isEmpty && !uploading && !readOnly }
    private var canCancel: Bool { isSuperAdmin && !readOnly && !isNew && (status == "published" || everPublished) }
    /// An organizer's poster folder exists only once the party does (the storage policy checks it).
    private var posterNeedsSave: Bool { isNew && !isSuperAdmin }
    private var problems: [String] { draft.problems }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar(isNew ? "New party" : (draft.name.isEmpty ? "Party" : draft.name), onBack: { dismiss() }) {
                RvChip(partyStatusLabel(status), background: status == "published" ? Rv.red.opacity(0.18) : Rv.overlay)
                    .padding(.trailing, RvSpace.s)
            }
            ScrollView(.horizontal) {
                HStack(spacing: RvSpace.s) {
                    ForEach(EditorStep.allCases) { s in
                        let count = problems.filter { stepOf($0, in: draft) == s }.count
                        OrgSelectChip(count > 0 ? "\(s.rawValue) · \(count)" : s.rawValue, selected: step == s) { step = s }
                    }
                }
                .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.s)
            }
            .scrollIndicators(.hidden)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    if readOnly { RvBanner(message: cancelledNote, symbol: "lock.fill") }
                    if let message { RvBanner(message: message) }
                    if let notice { Text(notice).rvStyle(RvType.bodyS).foregroundStyle(Rv.success) }
                    switch step {
                    case .details: details
                    case .lineup: lineup
                    case .passes: passes
                    case .venue: venue
                    case .review: review
                    }
                    if step != .review {
                        RvButton("NEXT", variant: .secondary, height: 48) {
                            let all = EditorStep.allCases
                            step = all[(all.firstIndex(of: step) ?? 0) + 1]
                        }
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxxl)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .orgScreen()
        .onChange(of: posterItem) { _, item in
            guard let item else { return }
            Task { await upload(item) }
        }
        .orgConfirmDialog(confirmCancel, title: "Cancel \(draft.name.isEmpty ? "this party" : draft.name)?", message: cancelConfirm,
                          confirmTitle: "CANCEL PARTY", dismissTitle: "Keep party", loading: store.busy,
                          onConfirm: {
                              Task {
                                  if await change("cancelled") { notice = "Party cancelled. Pass holders get Rave Tokens back." }
                                  confirmCancel = false
                              }
                          },
                          onDismiss: { confirmCancel = false })
        .orgConfirmDialog(confirmDelete, title: "Delete \(draft.name.isEmpty ? "this party" : draft.name)?",
                          message: "Removes the party page from the app for everyone. Takings stay in the records. This can't be undone.",
                          confirmTitle: "DELETE PARTY", dismissTitle: "Keep party", loading: store.busy,
                          onConfirm: {
                              Task {
                                  let problem = await store.delete(draft.id)
                                  confirmDelete = false
                                  if let problem { message = problem } else { dismiss() }
                              }
                          },
                          onDismiss: { confirmDelete = false })
    }

    private func fieldError(_ prefix: String) -> String? { problems.first { $0.hasPrefix(prefix) } }

    // MARK: Details

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            SectionHeader("Poster")
            HStack(spacing: RvSpace.l) {
                PosterPreview(path: draft.posterPath)
                    .frame(width: 120, height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: RvRadius.s))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.hairline))
                VStack(alignment: .leading, spacing: RvSpace.s) {
                    Text("4:5, cropped to the centre. Up to 1600 px.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    PhotosPicker(selection: $posterItem, matching: .images) {
                        posterButtonLabel
                    }
                    .buttonStyle(RvPressStyle())
                    .disabled(!enabled || uploading || draft.id.count < 3 || posterNeedsSave)
                    .accessibilityLabel(draft.posterPath.isEmpty ? "Choose poster" : "Change poster")
                    if posterNeedsSave {
                        Text("Save the party first, then add the poster.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    } else if draft.id.count < 3 && draft.posterPath.isEmpty {
                        Text("Add a name first.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    }
                    if !draft.posterPath.isEmpty && enabled && !uploading {
                        TextAction("Remove poster") { draft.posterPath = "" }
                    }
                }
            }
            if enabled {
                Eyebrow("Or use a stock image", color: Rv.textDim).padding(.top, RvSpace.xs)
                HStack(spacing: RvSpace.s) {
                    ForEach(stockPosters, id: \.self) { name in
                        let selected = draft.posterPath == "bundled:\(name)"
                        Button { draft.posterPath = "bundled:\(name)" } label: {
                            Image(name).resizable().scaledToFill()
                                .frame(maxWidth: .infinity).frame(height: 64).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: RvRadius.s))
                                .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(selected ? Rv.red : Rv.hairline, lineWidth: selected ? 2 : 1))
                        }
                        .buttonStyle(RvPressStyle(scale: 0.97))
                        .disabled(uploading)
                        .accessibilityLabel("Stock poster \(name.replacingOccurrences(of: "party-", with: "").replacingOccurrences(of: "-", with: " "))")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        OrgField(label: "Name", text: $draft.name, placeholder: "VOID FREQUENCY", capitalization: .words,
                 enabled: enabled && !uploading, error: fieldError("Name:"))
            .onChange(of: draft.name) { _, v in if idFollowsName && idEditable { draft.id = PartyDraft.slug(v) } }
        OrgField(label: "Party ID", text: $draft.id, placeholder: "void-frequency", enabled: idEditable,
                 hint: isNew ? (draft.posterPath.isEmpty ? "Used in the link. Can't change after saving." : "Remove the poster to change the ID.")
                             : "Can't change after saving.",
                 error: fieldError("Page id:"))
            .onChange(of: draft.id) { _, v in if v != PartyDraft.slug(draft.name) { idFollowsName = false } }
        OrgField(label: "Venue", text: $draft.venue, placeholder: "The Warehouse", capitalization: .words, enabled: enabled, error: fieldError("Venue:"))
        OrgField(label: "City", text: $draft.city, placeholder: "Pune", capitalization: .words, enabled: enabled, error: fieldError("City:"))
        OrgField(label: "Address", text: $draft.address, placeholder: "Street, area", capitalization: .sentences, enabled: enabled,
                 error: fieldError("Address:"))
        OrgDateField(label: "Starts", date: $draft.startsAt, enabled: enabled)
        OrgDateField(label: "Ends", date: $draft.endsAt, enabled: enabled, hint: fieldError("Ends") ?? "India time")
        OrgField(label: "Genres", text: $draft.genres, placeholder: "Techno, Hard Groove", capitalization: .words,
                 enabled: enabled, hint: "Separate with commas")
        OrgField(label: "About heading", text: $draft.aboutTitle, placeholder: "THE ROOM", capitalization: .characters, enabled: enabled)
        OrgField(label: "About", text: $draft.about, placeholder: "What the night is about", capitalization: .sentences,
                 multiline: true, enabled: enabled)
    }

    private var posterButtonLabel: some View {
        HStack(spacing: RvSpace.s) {
            if uploading { RvLoader(color: Rv.text, barWidth: 3, height: 16) } else {
                Image(systemName: "photo").font(.system(size: 16, weight: .semibold))
                Text(draft.posterPath.isEmpty ? "CHOOSE POSTER" : "CHANGE").rvStyle(RvType.button).lineLimit(1)
            }
        }
        .foregroundStyle(Rv.text)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface2))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
        .opacity(enabled && draft.id.count >= 3 ? 1 : 0.4)
    }

    // MARK: Lineup

    @ViewBuilder private var lineup: some View {
        SectionHeader("Lineup")
        if draft.lineup.isEmpty {
            Text("No slots yet. A lineup is optional.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
        }
        ForEach(Array(draft.lineup.enumerated()), id: \.element.id) { i, slot in
            RvCard {
                VStack(alignment: .leading, spacing: RvSpace.m) {
                    HStack(alignment: .top, spacing: RvSpace.m) {
                        OrgField(label: "Time", text: $draft.lineup[i].time, placeholder: "23:00", keyboard: .numbersAndPunctuation, enabled: enabled)
                            .frame(maxWidth: 110)
                        OrgField(label: "Artist", text: $draft.lineup[i].artist, placeholder: "ARKA", capitalization: .words, enabled: enabled)
                    }
                    HStack(spacing: RvSpace.s) {
                        OrgSelectChip("Headline", selected: slot.isHeadline) { if enabled { draft.lineup[i].isHeadline.toggle() } }
                        Spacer(minLength: 0)
                        CircleIconButton("chevron.up", label: "Move up", size: 32, iconSize: 16) { move(i, by: -1) }
                            .disabled(!enabled || i == 0).opacity(enabled && i > 0 ? 1 : 0.4)
                        CircleIconButton("chevron.down", label: "Move down", size: 32, iconSize: 16) { move(i, by: 1) }
                            .disabled(!enabled || i == draft.lineup.count - 1).opacity(enabled && i < draft.lineup.count - 1 ? 1 : 0.4)
                        CircleIconButton("trash", label: "Remove \(slot.artist.isEmpty ? "slot" : slot.artist)", size: 32, iconSize: 16) {
                            draft.lineup.remove(at: i)
                        }
                        .disabled(!enabled)
                    }
                    if let e = problems.first(where: { $0.hasPrefix("Lineup slot \(i + 1):") }) {
                        Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
                    }
                }
            }
        }
        if enabled {
            RvButton("ADD SLOT", variant: .ghost, symbol: "plus", height: 48) { draft.lineup.append(.init()) }
        }
    }

    private func move(_ i: Int, by d: Int) {
        let j = i + d
        guard draft.lineup.indices.contains(i), draft.lineup.indices.contains(j) else { return }
        draft.lineup.swapAt(i, j)
    }

    // MARK: Passes

    @ViewBuilder private var passes: some View {
        SectionHeader("Passes")
        if let e = problems.first(where: { $0.hasPrefix("Add 1–20 passes") }) {
            Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
        }
        ForEach(Array(draft.passes.enumerated()), id: \.element.id) { i, pass in
            RvCard {
                VStack(alignment: .leading, spacing: RvSpace.m) {
                    HStack(spacing: RvSpace.s) {
                        Eyebrow("ID \(pass.passID)")
                        Spacer(minLength: 0)
                        if enabled && draft.passes.count > 1 {
                            CircleIconButton("trash", label: "Remove \(pass.name.isEmpty ? "pass" : pass.name)", size: 32, iconSize: 16) {
                                draft.passes.remove(at: i)
                            }
                        }
                    }
                    OrgField(label: "Name", text: $draft.passes[i].name, placeholder: "Main Floor · Phase 1", capitalization: .words, enabled: enabled)
                    HStack(alignment: .top, spacing: RvSpace.m) {
                        OrgField(label: "Price (₹)", text: digits($draft.passes[i].price, max: 7), placeholder: "799", keyboard: .numberPad, enabled: enabled)
                        OrgField(label: "Capacity", text: digits($draft.passes[i].capacity, max: 6), placeholder: "100", keyboard: .numberPad, enabled: enabled)
                    }
                    OrgField(label: "Perks", text: $draft.passes[i].perks, placeholder: "Entry before 11 PM, Free locker",
                             capitalization: .sentences, enabled: enabled, hint: "Separate with commas")
                    let zones = draft.venuePlan?.zones ?? []
                    if !zones.isEmpty || pass.zoneID != nil {
                        Eyebrow("Zone")
                        ScrollView(.horizontal) {
                            HStack(spacing: RvSpace.s) {
                                OrgSelectChip("None", selected: pass.zoneID == nil) { if enabled { draft.passes[i].zoneID = nil } }
                                ForEach(zones) { z in
                                    OrgSelectChip(z.name, selected: pass.zoneID == z.id) { if enabled { draft.passes[i].zoneID = z.id } }
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                    ForEach(problems.filter { $0.hasPrefix("Pass \(i + 1):") }, id: \.self) { e in
                        Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
                    }
                }
            }
        }
        Text("A pass with sales can't be removed or repriced.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
        if enabled && draft.passes.count < 20 {
            RvButton("ADD PASS", variant: .ghost, symbol: "plus", height: 48) {
                var n = draft.passes.count + 1
                while draft.passes.contains(where: { $0.passID == "p\(n)" }) { n += 1 }
                draft.passes.append(.init(passID: "p\(n)"))
            }
        }
    }

    private func digits(_ b: Binding<String>, max: Int) -> Binding<String> {
        Binding(get: { b.wrappedValue }, set: { b.wrappedValue = String($0.filter(\.isNumber).prefix(max)) })
    }

    // MARK: Venue

    @ViewBuilder private var venue: some View {
        VenueStep(draft: $draft, enabled: enabled)
    }

    // MARK: Review

    @ViewBuilder private var review: some View {
        RvCard {
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                Eyebrow(Fmt.dateBadge(draft.startsAt))
                Text(draft.name.isEmpty ? "Untitled party" : draft.name).rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                let place = [draft.venue, draft.city].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: ", ")
                Text(place.isEmpty ? "No venue yet" : place).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                Text(summary).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            }
        }
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: RvSpace.s) {
                SectionHeader("To fix")
                ForEach(problems, id: \.self) { p in
                    HStack(spacing: RvSpace.m) {
                        Text("\(stepOf(p, in: draft).rawValue): \(p)").rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        TextAction("Go") { step = stepOf(p, in: draft) }
                    }
                }
            }
        }
        if !readOnly {
            VStack(spacing: RvSpace.m) {
                if status == "published" {
                    RvButton("SAVE CHANGES", loading: store.busy) { save(publish: false) }
                    RvButton("UNPUBLISH", variant: .secondary, enabled: !store.busy, height: 48) {
                        Task { if await change("draft") { notice = "Unpublished. It's a draft again." } }
                    }
                } else {
                    RvButton("PUBLISH", loading: store.busy) { save(publish: true) }
                    RvButton(isNew ? "SAVE AS DRAFT" : "SAVE DRAFT", variant: .secondary, enabled: !store.busy, height: 48) {
                        save(publish: false)
                    }
                }
                if canCancel {
                    RvButton("CANCEL PARTY", variant: .destructive, enabled: !store.busy, height: 48) { confirmCancel = true }
                    Text(cancelConfirm).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        if isSuperAdmin && !isNew {
            VStack(spacing: RvSpace.s) {
                RvButton("DELETE PARTY", variant: .destructive, enabled: !store.busy, symbol: "trash", height: 48) { confirmDelete = true }
                Text(readOnly ? "This party is cancelled and everyone was refunded. Deleting removes its page for everyone."
                              : "Removes the page for everyone. Parties with paid passes must be cancelled first.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var summary: String {
        var s = "\(draft.passes.count) \(draft.passes.count == 1 ? "pass" : "passes") · \(draft.lineup.count) lineup \(draft.lineup.count == 1 ? "slot" : "slots")"
        if let min = draft.passes.compactMap({ Int($0.price) }).filter({ $0 > 0 }).min() { s += " · from \(Fmt.rupees(min))" }
        return s
    }

    // MARK: Actions

    private func save(publish: Bool) {
        notice = nil
        Task {
            if let problem = await store.save(draft, isNew: isNew) {
                message = problem
                if let first = problems.first { step = stepOf(first, in: draft) }
                return
            }
            isNew = false
            idFollowsName = false
            message = nil
            if publish && status != "published" {
                if await change("published") { notice = "Published." }
            } else {
                notice = "Saved."
            }
        }
    }

    /// `party_set_status`. True when done.
    @discardableResult
    private func change(_ next: String) async -> Bool {
        if let problem = await store.setStatus(draft.id, next) {
            message = problem
            return false
        }
        message = nil
        status = next
        if next == "published" { everPublished = true }
        return true
    }

    private func upload(_ item: PhotosPickerItem) async {
        uploading = true
        idFollowsName = false
        defer { uploading = false; posterItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            message = "Couldn't read that image. Try another."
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
            message = nil
        } catch {
            message = "Couldn't upload the poster. Check your connection and try again."
        }
    }
}

/// The poster: a bundled image, the uploaded file, or an empty placeholder.
private struct PosterPreview: View {
    let path: String

    private var url: URL? {
        let base = (Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty, !path.hasPrefix("bundled:"), !base.isEmpty else { return nil }
        return URL(string: "\(base)/storage/v1/object/public/party-posters/\(path)")
    }

    var body: some View {
        ZStack {
            Rv.surface2
            if path.hasPrefix("bundled:") {
                Image(String(path.dropFirst("bundled:".count))).resizable().scaledToFill()
            } else if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { RvSkeleton(radius: 0) }
                }
            } else {
                Image(systemName: "photo").font(.system(size: 24)).foregroundStyle(Rv.textDim)
            }
        }
        .accessibilityLabel("Poster")
    }
}
