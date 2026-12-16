import PhotosUI
import Supabase
import SwiftUI

// Host a Party (every signed-in user, from Profile and Organizer): send a party for review, and follow your
// requests live. The RAVERS.IN team approves it into a draft party page, finishes it in the party editor and
// publishes it; the organizer then manages it from Organizer. Replaces the old profile-only "Host a rave" listing.

/// A photo picked for the request: compressed JPEG, a preview, and its storage path once uploaded.
private struct PickedPhoto: Identifiable {
    let id = UUID()
    let jpeg: Data
    let preview: UIImage
    var uploadedPath: String?
}

struct HostPartyView: View {
    private enum Tab: Hashable { case new, mine }

    @Environment(ProfileViewModel.self) private var profile
    @Environment(OrganizerStore.self) private var organizer
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .new
    @State private var draft = HostPartyDraft()
    @State private var photos: [PickedPhoto] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var processingPhotos = false
    @State private var sending = false
    @State private var sendError: String?
    @State private var sentName: String?
    @State private var showProblems = false
    @State private var requests: [HostPartyRequest] = []
    @State private var requestsLoaded = false
    @State private var requestsError: String?
    @State private var live = CommunityLive()
    @State private var prefilled = false
    /// A published request's party, opened in Organizer (team, takings, payment receivers).
    @State private var managing: ManageTarget?

    private struct ManageTarget: Identifiable, Hashable { let id: Int }

    private var problems: [String] { draft.problems(imageCount: photos.count) }
    private var busy: Bool { sending || processingPhotos }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Host a Party", onBack: { dismiss() })
            HStack(spacing: RvSpace.s) {
                OrgSelectChip("New request", selected: tab == .new) { tab = .new }
                OrgSelectChip(requests.isEmpty ? "My requests" : "My requests · \(requests.count)", selected: tab == .mine) { tab = .mine }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xs)
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.xl) {
                    switch tab {
                    case .new:
                        if let sentName { confirmation(sentName) } else { form }
                    case .mine:
                        myRequests
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxxl)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await loadRequests() }
        }
        .orgScreen()
        .task { await start() }
        .navigationDestination(item: $managing) { target in OrganizerPartyView(eid: target.id) }
        .onDisappear {
            live.stop()
            // Photos uploaded for a send that failed: remove them, and upload again on the next send.
            let orphans = photos.compactMap(\.uploadedPath)
            for i in photos.indices { photos[i].uploadedPath = nil }
            Task { await HostPartyService.removeImages(orphans) }
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await addPhotos(items) }
        }
        .profileAlert("Couldn't send your request", message: $sendError)
    }

    // MARK: Form

    @ViewBuilder private var form: some View {
        ProfileIntroCard(eyebrow: "Host a Party", title: "Bring your party to RAVERS",
                         message: "Send your party's details. The RAVERS.IN team reviews every request, sets up the page and tickets, then publishes it. You'll run it from Organizer.")

        section("The party") {
            ProfileField(label: "Party name", text: $draft.partyName, placeholder: "e.g. Midnight Frequency", capitalization: .words,
                         enabled: !busy, error: fieldError("Party name"))
            ProfileField(label: "Description", text: $draft.description, placeholder: "The music, the vibe, the dress code",
                         capitalization: .sentences, multiline: true, enabled: !busy,
                         hint: "\(Fmt.number(draft.description.count)) / 2,000", error: fieldError("Description"))
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow("Category", color: Rv.textMuted)
                ProfileFlowLayout {
                    ForEach(HostPartyLimits.categories, id: \.self) { c in
                        ProfileSelectChip(text: c, selected: draft.category == c, enabled: !busy) { draft.category = c }
                    }
                }
                if let e = fieldError("Pick a category") { Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
            }
        }

        section("Where") {
            ProfileField(label: "City", text: $draft.city, placeholder: "Pune", symbol: "building.2", capitalization: .words,
                         enabled: !busy, error: fieldError("City"))
            ProfileField(label: "Venue name", text: $draft.venue, placeholder: "The Warehouse", symbol: "mappin",
                         capitalization: .words, enabled: !busy, error: fieldError("Venue name"))
            ProfileField(label: "Full venue address", text: $draft.address, placeholder: "Building, street, area, PIN code",
                         capitalization: .sentences, multiline: true, enabled: !busy,
                         error: fieldError("Add the full venue address") ?? fieldError("Address"))
        }

        section("When") {
            HostPickerField(label: "Date", date: $draft.day, components: .date, range: Calendar.current.startOfDay(for: .now)...,
                            enabled: !busy)
            HStack(alignment: .top, spacing: RvSpace.m) {
                HostPickerField(label: "Starts", date: $draft.startTime, components: .hourAndMinute, enabled: !busy)
                HostPickerField(label: "Ends", date: $draft.endTime, components: .hourAndMinute, enabled: !busy)
            }
            Text(draft.endsNextDay ? "Ends the next day, \(hostPartyWhen(draft.startsAt(), draft.endsAt()) ?? "")."
                                   : (hostPartyWhen(draft.startsAt(), draft.endsAt()) ?? ""))
                .rvStyle(RvType.bodyS).foregroundStyle(fieldError("Pick a date") != nil ? Rv.redText : Rv.textDim)
            if let e = fieldError("Pick a date") { Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
        }

        section("Photos") {
            Text("Up to 6 photos of the venue, past nights or your poster. The team picks the official images.")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            photoGrid
        }

        section("Tickets") {
            Text("1–6 ticket categories. The team confirms final prices before publishing.")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            ForEach(Array(draft.tiers.enumerated()), id: \.element.id) { i, tier in tierRow(i, tier) }
            if draft.tiers.count < HostPartyLimits.tierCount.upperBound {
                RvButton("ADD TICKET CATEGORY", variant: .ghost, enabled: !busy, symbol: "plus", height: 48) {
                    draft.tiers.append(.init())
                }
            }
        }

        section("Contact") {
            ProfileField(label: "Your name", text: $draft.hostName, placeholder: "Name the team can ask for", symbol: "person",
                         capitalization: .words, enabled: !busy, error: fieldError("Your name"))
            ProfileField(label: "Contact email", text: $draft.email, placeholder: "you@example.com", symbol: "envelope",
                         keyboard: .emailAddress, enabled: !busy, error: fieldError("Enter a valid contact email"))
            ProfileField(label: "Contact number", text: $draft.phone, placeholder: "+91 98765 43210", symbol: "phone",
                         keyboard: .phonePad, enabled: !busy, error: fieldError("Contact number"))
        }

        section("Anything else") {
            ProfileField(label: "Additional info", text: $draft.extraInfo, placeholder: "Lineup ideas, age limit, sponsors, questions",
                         capitalization: .sentences, multiline: true, enabled: !busy,
                         hint: "Optional", error: fieldError("Additional info"))
        }

        VStack(spacing: RvSpace.m) {
            RvButton(sending ? "SENDING" : "SEND FOR REVIEW", enabled: !busy, loading: sending, symbol: "paperplane") { submit() }
            if showProblems { ProfileProblemList(title: "To send", problems: problems) }
            Text("Nothing is public until the RAVERS.IN team publishes it.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Errors show once the person has tried to send, so an empty form isn't covered in red.
    private func fieldError(_ prefix: String) -> String? {
        showProblems ? problems.first { $0.hasPrefix(prefix) } : nil
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader(title)
            content()
        }
    }

    private func tierRow(_ i: Int, _ tier: HostPartyDraft.Tier) -> some View {
        RvCard(padding: RvSpace.m) {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                HStack {
                    Eyebrow("Ticket \(i + 1)")
                    Spacer(minLength: 0)
                    if draft.tiers.count > 1 {
                        CircleIconButton("trash", label: "Remove ticket \(i + 1)", size: 32, iconSize: 14) {
                            draft.tiers.removeAll { $0.id == tier.id }
                        }
                        .disabled(busy)
                    }
                }
                ProfileField(label: "Name", text: binding(tier.id, \.name), placeholder: "Early bird, Phase 1, VIP",
                             capitalization: .words, enabled: !busy)
                HStack(alignment: .top, spacing: RvSpace.m) {
                    ProfileField(label: "Price (₹)", text: digits(binding(tier.id, \.price), max: 6), placeholder: "499",
                                 keyboard: .numberPad, enabled: !busy, hint: "0 = free")
                    ProfileField(label: "Quantity", text: digits(binding(tier.id, \.quantity), max: 5), placeholder: "100",
                                 keyboard: .numberPad, enabled: !busy)
                }
                if showProblems {
                    ForEach(problems.filter { $0.hasPrefix("Ticket \(i + 1):") }, id: \.self) { e in
                        Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
                    }
                }
            }
        }
    }

    private func binding(_ id: UUID, _ key: WritableKeyPath<HostPartyDraft.Tier, String>) -> Binding<String> {
        Binding(get: { draft.tiers.first { $0.id == id }?[keyPath: key] ?? "" },
                set: { v in if let i = draft.tiers.firstIndex(where: { $0.id == id }) { draft.tiers[i][keyPath: key] = v } })
    }

    private func digits(_ b: Binding<String>, max: Int) -> Binding<String> {
        Binding(get: { b.wrappedValue }, set: { b.wrappedValue = String($0.filter(\.isNumber).prefix(max)) })
    }

    // MARK: Photos

    private var photoGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: RvSpace.s), count: 3), spacing: RvSpace.s) {
            ForEach(photos) { photo in
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay { Image(uiImage: photo.preview).resizable().scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: RvRadius.s))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.hairline))
                    .overlay(alignment: .topTrailing) {
                        CircleIconButton("xmark", label: "Remove photo", size: 28, iconSize: 12) { remove(photo) }
                            .padding(RvSpace.xs).disabled(sending)
                    }
            }
            if photos.count < HostPartyLimits.maxImages {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: HostPartyLimits.maxImages - photos.count,
                             matching: .images) {
                    VStack(spacing: RvSpace.xs) {
                        if processingPhotos { RvLoader(barWidth: 3, height: 18) } else {
                            Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(Rv.red)
                            Text("\(photos.count) / 6").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                        }
                    }
                    .frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit)
                    .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                }
                .buttonStyle(RvPressStyle(scale: 0.97))
                .disabled(busy)
                .accessibilityLabel("Add photos, \(photos.count) of 6")
            }
        }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        processingPhotos = true
        defer { processingPhotos = false; pickerItems = [] }
        var unreadable = 0
        for item in items {
            guard photos.count < HostPartyLimits.maxImages else { break }
            guard let data = try? await item.loadTransferable(type: Data.self) else { unreadable += 1; continue }
            let jpeg = await Task.detached(priority: .userInitiated) { HostPartyService.compress(data) }.value
            guard let jpeg, let preview = UIImage(data: jpeg) else { unreadable += 1; continue }
            photos.append(PickedPhoto(jpeg: jpeg, preview: preview))
        }
        if unreadable > 0 { sendError = unreadable == 1 ? "One photo couldn't be read. Try another." : "\(unreadable) photos couldn't be read. Try others." }
    }

    private func remove(_ photo: PickedPhoto) {
        photos.removeAll { $0.id == photo.id }
        if let path = photo.uploadedPath { Task { await HostPartyService.removeImages([path]) } }
    }

    // MARK: Send

    private func submit() {
        showProblems = true
        guard problems.isEmpty, !busy else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        sending = true
        Task {
            defer { sending = false }
            do {
                guard let uid = await HostPartyService.currentUserID() else { throw HostPartyError.server(code: "NOT_AUTHENTICATED", field: nil) }
                for i in photos.indices where photos[i].uploadedPath == nil {
                    photos[i].uploadedPath = try await HostPartyService.uploadImage(photos[i].jpeg, userID: uid)
                }
                try await HostPartyService.submit(draft, imagePaths: photos.compactMap(\.uploadedPath))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                sentName = draft.partyName.trimmingCharacters(in: .whitespacesAndNewlines)
                photos = []
                showProblems = false
                var next = HostPartyDraft()
                next.hostName = draft.hostName
                next.email = draft.email
                next.phone = draft.phone
                next.city = draft.city
                draft = next
                await loadRequests()
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                sendError = HostPartyError.from(error).errorDescription
            }
        }
    }

    private func confirmation(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: RvSpace.l) {
            RvCard {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 34)).foregroundStyle(Rv.success)
                    .padding(.bottom, RvSpace.m).accessibilityHidden(true)
                Eyebrow("Request sent", color: Rv.success)
                Text(name.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text).padding(.top, RvSpace.xs)
                Text("The RAVERS.IN team will review it and you'll see the status change here. Once it's published, it shows in Organizer with its takings.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).padding(.top, RvSpace.s)
                    .fixedSize(horizontal: false, vertical: true)
            }
            RvButton("SEE MY REQUESTS", symbol: "list.bullet", height: 52) { tab = .mine }
            RvButton("HOST ANOTHER PARTY", variant: .secondary, height: 48) { sentName = nil }
        }
    }

    // MARK: My requests

    @ViewBuilder private var myRequests: some View {
        if let requestsError, requests.isEmpty {
            RvErrorState(message: requestsError, title: "Couldn't load") { Task { await loadRequests() } }
        } else if !requestsLoaded {
            ForEach(0..<2, id: \.self) { _ in RvSkeleton(radius: RvRadius.m).frame(height: 120) }
        } else if requests.isEmpty {
            RvEmptyState(symbol: "party.popper", title: "No requests yet",
                         message: "Parties you send for review show here with their status.",
                         actionTitle: "Host a Party", onAction: { tab = .new })
        } else {
            if let requestsError { RvBanner(message: "Couldn't refresh. \(requestsError)", actionTitle: "RETRY") { Task { await loadRequests() } } }
            Text("Updates live. Pull down to refresh.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            ForEach(requests) { request in
                let party = request.partyID.flatMap { pid in organizer.parties.first { $0.eventRef == pid } }
                MyRequestCard(request: request, party: party,
                              onManage: party.map { p in { managing = ManageTarget(id: p.eid) } })
            }
        }
    }

    // MARK: Loading

    private func start() async {
        if !prefilled {
            prefilled = true
            if profile.profile == nil { await profile.load() }
            let p = profile.profile
            let sessionEmail = await HostPartyService.currentEmail()
            if draft.hostName.isEmpty { draft.hostName = p?.displayName ?? "" }
            if draft.email.isEmpty { draft.email = sessionEmail ?? p?.email ?? "" }
            if draft.phone.isEmpty { draft.phone = p?.phone ?? "" }
            if draft.city.isEmpty { draft.city = p?.city ?? "" }
        }
        await loadRequests()
        if let uid = await HostPartyService.currentUserID() {
            live.start("host-mine", tables: [.init(name: "host_party_requests", filter: .eq("user_id", value: uid))]) {
                await loadRequests()
            }
        }
    }

    private func loadRequests() async {
        do {
            requests = try await HostPartyService.mine()
            requestsError = nil
            // A published party makes this account its admin: load Organizer so the card can open it.
            if requests.contains(where: { $0.status == .published }) {
                await organizer.refreshRole()
                await organizer.refresh()
            }
        } catch {
            requestsError = HostPartyError.from(error).errorDescription
        }
        requestsLoaded = true
    }
}

/// One of the organizer's own requests.
private struct MyRequestCard: View {
    let request: HostPartyRequest
    /// The live party in Organizer, once published.
    var party: PartyTotals? = nil
    var onManage: (() -> Void)? = nil

    private var statusLine: String {
        switch request.status {
        case .pending: "Waiting for the RAVERS.IN team to review."
        case .approved: "Approved. The team is setting up your party page and tickets."
        case .rejected: "Not approved."
        case .published: "Live in Party. Add up to \(OrganizerStore.maxReceivers) team emails to take Rave Tokens, and see what each one received."
        }
    }

    var body: some View {
        RvCard {
            VStack(alignment: .leading, spacing: RvSpace.s) {
                HStack(alignment: .top, spacing: RvSpace.m) {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        if let when = hostPartyWhen(request.startsAt, request.endsAt) { Eyebrow(when) }
                        Text(request.partyName).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HostStatusPill(status: request.status)
                }
                HostInfoLine(symbol: "mappin", text: [request.venue, request.city].filter { !$0.isEmpty }.joined(separator: ", "))
                HostInfoLine(symbol: "ticket", text: tierSummary)
                Text(statusLine).rvStyle(RvType.bodyS)
                    .foregroundStyle(request.status == .published || request.status == .approved ? Rv.success : Rv.textMuted)
                    .padding(.top, RvSpace.xs)
                if request.status == .rejected, let note = request.reviewNote {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow("Reason", color: Rv.redText)
                        Text(note).rvStyle(RvType.bodyS).foregroundStyle(Rv.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(RvSpace.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.redTint))
                }
                if let sent = request.createdAt {
                    Text("Sent \(sent.formatted(date: .abbreviated, time: .shortened))").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                        .padding(.top, RvSpace.xs)
                }
                if let party {
                    RvDivider().padding(.vertical, RvSpace.xs)
                    HStack(spacing: RvSpace.m) {
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Eyebrow("Rave Tokens collected")
                            let n = party.admins.filter(\.isPartyAdmin).count
                            Text("\(n) \(n == 1 ? "person takes" : "people take") payments")
                                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        OrgTokenAmount(amount: party.total)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let onManage {
                    RvButton("MANAGE PARTY & RECEIVERS", symbol: "person.badge.plus", height: 48, action: onManage)
                        .padding(.top, RvSpace.xs)
                }
            }
        }
    }

    private var tierSummary: String {
        let n = request.tiers.count
        let prices = request.tiers.map(\.price)
        var s = "\(n) ticket \(n == 1 ? "category" : "categories") · \(Fmt.number(request.ticketCount)) tickets"
        if let lo = prices.min(), let hi = prices.max() {
            s += lo == hi ? " · \(Fmt.rupees(lo))" : " · \(Fmt.rupees(lo))–\(Fmt.rupees(hi))"
        }
        return s
    }
}
