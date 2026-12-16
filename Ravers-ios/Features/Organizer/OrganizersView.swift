import SwiftUI

// Organizers (super admins, from Profile): every account that sent a Host a Party request, built from
// `host_party_requests_list()` (all statuses: name, email, phone, the parties asked for) joined with
// `host_party_organizer_totals()` (published parties: tickets, token money and what each receiver took).
// List → one organizer (contact + parties) → one party (figures + Rave Tokens per receiver email).
// Both functions re-check super admin on the server (NOT_ADMIN otherwise).

/// One organizer: their requests (newest first) and, for published parties, the takings.
struct OrganizerDirectoryEntry: Identifiable, Hashable {
    let userID: String
    let requests: [HostPartyRequest]
    let totals: HostOrganizerTotals?
    var id: String { userID }

    private var latest: HostPartyRequest? { requests.first }
    var name: String {
        if let t = totals, !t.name.trimmingCharacters(in: .whitespaces).isEmpty { return t.name }
        return latest?.organizerLabel ?? totals?.label ?? "Organizer"
    }
    var email: String { totals?.email.isEmpty == false ? totals!.email : (latest?.email ?? "") }
    var phone: String { latest?.phone ?? "" }
    var city: String { latest?.city ?? "" }
    var initial: String { String(name.trimmingCharacters(in: .whitespaces).first ?? "O").uppercased() }

    var tokens: Int { totals?.tokenCollected ?? 0 }
    var ticketsSold: Int { totals?.ticketsSold ?? 0 }
    var ticketRevenue: Int { totals?.ticketRevenue ?? 0 }
    func count(_ s: HostPartyStatus) -> Int { requests.filter { $0.status == s }.count }

    /// The takings of a request's party, once it is published.
    func party(for request: HostPartyRequest) -> HostOrganizerTotals.Party? {
        guard let pid = request.partyID else { return nil }
        return totals?.parties.first { $0.partyID == pid }
    }

    /// "2 parties · 1 live · 1 pending".
    var summary: String {
        var bits = ["\(requests.count) \(requests.count == 1 ? "party" : "parties")"]
        if count(.published) > 0 { bits.append("\(count(.published)) live") }
        if count(.approved) > 0 { bits.append("\(count(.approved)) approved") }
        if count(.pending) > 0 { bits.append("\(count(.pending)) pending") }
        if count(.rejected) > 0 { bits.append("\(count(.rejected)) rejected") }
        return bits.joined(separator: " · ")
    }

    static func build(requests: [HostPartyRequest], totals: [HostOrganizerTotals]) -> [OrganizerDirectoryEntry] {
        let byUser = Dictionary(grouping: requests, by: \.userID)
        let totalsByUser = Dictionary(totals.map { ($0.userID.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(byUser.keys).union(totalsByUser.keys)
        return ids.map { id in
            OrganizerDirectoryEntry(
                userID: id,
                requests: (byUser[id] ?? []).sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) },
                totals: totalsByUser[id])
        }
        .sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            if $0.count(.pending) != $1.count(.pending) { return $0.count(.pending) > $1.count(.pending) }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - List

struct OrganizersView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [OrganizerDirectoryEntry] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var query = ""
    @State private var live = CommunityLive()

    private var shown: [OrganizerDirectoryEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter {
            $0.name.lowercased().contains(q) || $0.email.lowercased().contains(q) || $0.phone.contains(q)
                || $0.requests.contains { $0.partyName.lowercased().contains(q) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Organizers", onBack: { dismiss() })
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    if let error, entries.isEmpty {
                        RvErrorState(message: error, title: "Couldn't load") { Task { await load() } }
                    } else if !loaded {
                        ForEach(0..<3, id: \.self) { _ in RvSkeleton(radius: RvRadius.m).frame(height: 96) }
                    } else if entries.isEmpty {
                        RvEmptyState(symbol: "person.2", title: "No organizers yet",
                                     message: "Anyone who sends a Host a Party request shows here.")
                    } else {
                        if let error { RvBanner(message: "Couldn't refresh. \(error)", actionTitle: "RETRY") { Task { await load() } } }
                        summary
                        OrgField(label: "Search", text: $query, placeholder: "Name, email, phone or party", keyboard: .default)
                        if shown.isEmpty {
                            Text("No organizer matches \"\(query)\".").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        }
                        ForEach(shown) { entry in
                            NavigationLink { OrganizerProfileView(entry: entry) } label: { OrganizerRow(entry: entry) }
                                .buttonStyle(RvPressStyle(scale: 0.98))
                        }
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxxl)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .refreshable { await load() }
        }
        .orgScreen()
        .task {
            await load()
            live.start("organizers", tables: [.init(name: "host_party_requests")]) { await load() }
        }
        .onDisappear { live.stop() }
    }

    private var summary: some View {
        RvCard {
            Eyebrow("All organizers")
            OrgTokenAmount(amount: entries.reduce(0) { $0 + $1.tokens }, numberStyle: RvType.displayL)
                .padding(.top, RvSpace.s)
            let pending = entries.reduce(0) { $0 + $1.count(.pending) }
            let live = entries.reduce(0) { $0 + $1.count(.published) }
            Text("\(entries.count) \(entries.count == 1 ? "organizer" : "organizers") · \(live) live "
                 + "\(live == 1 ? "party" : "parties") · \(pending) waiting for review")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).padding(.top, RvSpace.xs)
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        do {
            async let requests = HostPartyService.list(status: nil)
            async let totals = HostPartyService.organizerTotals()
            entries = OrganizerDirectoryEntry.build(requests: try await requests, totals: try await totals)
            error = nil
        } catch {
            self.error = HostPartyError.from(error).errorDescription
        }
        loaded = true
    }
}

private struct OrganizerAvatar: View {
    let initial: String
    var size: CGFloat = 44
    var body: some View {
        Text(initial).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(Rv.red)
            .frame(width: size, height: size)
            .background(Circle().fill(Rv.redTint)).overlay(Circle().stroke(Rv.red.opacity(0.35)))
            .accessibilityHidden(true)
    }
}

private struct OrganizerRow: View {
    let entry: OrganizerDirectoryEntry
    var body: some View {
        RvCard {
            HStack(spacing: RvSpace.m) {
                OrganizerAvatar(initial: entry.initial)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text(entry.name).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(1)
                    if !entry.email.isEmpty {
                        Text(entry.email).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                    }
                    Text(entry.summary).rvStyle(RvType.bodyS)
                        .foregroundStyle(entry.count(.pending) > 0 ? Rv.warning : Rv.textDim).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: RvSpace.xs) {
                    OrgTokenAmount(amount: entry.tokens)
                    ProfileChevron()
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open organizer details")
    }
}

// MARK: - One organizer

struct OrganizerProfileView: View {
    let entry: OrganizerDirectoryEntry
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Organizer", onBack: { dismiss() })
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    header
                    RvCard {
                        Eyebrow("Rave Tokens collected")
                        OrgTokenAmount(amount: entry.tokens, numberStyle: RvType.displayL).padding(.top, RvSpace.s)
                        HStack(alignment: .top, spacing: RvSpace.m) {
                            OrgDirectoryFigure(label: "Tickets sold", value: Fmt.number(entry.ticketsSold))
                            OrgDirectoryFigure(label: "Ticket revenue", value: Fmt.rupees(entry.ticketRevenue))
                            OrgDirectoryFigure(label: "Live parties", value: Fmt.number(entry.count(.published)))
                        }
                        .padding(.top, RvSpace.m)
                    }
                    .accessibilityElement(children: .combine)
                    SectionHeader("Parties")
                    ForEach(entry.requests) { request in
                        NavigationLink {
                            OrganizerPartyReportView(request: request, party: entry.party(for: request))
                        } label: {
                            OrganizerPartyRow(request: request, party: entry.party(for: request))
                        }
                        .buttonStyle(RvPressStyle(scale: 0.98))
                    }
                    // A published party with no request row (shouldn't happen) still shows its takings.
                    ForEach(orphanParties) { party in
                        NavigationLink { OrganizerPartyReportView(request: nil, party: party) } label: {
                            OrganizerPartyRow(request: nil, party: party)
                        }
                        .buttonStyle(RvPressStyle(scale: 0.98))
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxxl)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .orgScreen()
    }

    private var orphanParties: [HostOrganizerTotals.Party] {
        let linked = Set(entry.requests.compactMap(\.partyID))
        return (entry.totals?.parties ?? []).filter { !linked.contains($0.partyID) }
    }

    private var header: some View {
        RvCard {
            HStack(spacing: RvSpace.m) {
                OrganizerAvatar(initial: entry.initial, size: 56)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text(entry.name).rvStyle(RvType.displayS).foregroundStyle(Rv.text).lineLimit(2)
                    Text(entry.summary).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: RvSpace.s) {
                if !entry.email.isEmpty {
                    contactLine("envelope", entry.email, url: URL(string: "mailto:\(entry.email)"))
                }
                if !entry.phone.isEmpty {
                    contactLine("phone", entry.phone,
                                url: URL(string: "tel:\(entry.phone.filter { $0.isNumber || $0 == "+" })"))
                }
                if !entry.city.isEmpty { HostInfoLine(symbol: "mappin", text: entry.city) }
                if let first = entry.requests.last?.createdAt {
                    HostInfoLine(symbol: "clock", text: "First request \(first.formatted(date: .abbreviated, time: .omitted))")
                }
            }
            .padding(.top, RvSpace.m)
        }
    }

    private func contactLine(_ symbol: String, _ text: String, url: URL?) -> some View {
        Button { if let url { openURL(url) } } label: {
            HostInfoLine(symbol: symbol, text: text, color: Rv.text)
        }
        .buttonStyle(.plain)
        .accessibilityHint(symbol == "phone" ? "Call" : "Write an email")
    }
}

private struct OrgDirectoryFigure: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.xxs) {
            Text(value).rvStyle(RvType.price).foregroundStyle(Rv.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(label.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct OrganizerPartyRow: View {
    let request: HostPartyRequest?
    let party: HostOrganizerTotals.Party?

    var body: some View {
        RvCard {
            HStack(alignment: .top, spacing: RvSpace.m) {
                VStack(alignment: .leading, spacing: RvSpace.xs) {
                    if let when = hostPartyWhen(request?.startsAt ?? party?.startsAt, request?.endsAt) { Eyebrow(when) }
                    Text(request?.partyName ?? party?.name ?? "Party").rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(2)
                    if let r = request {
                        Text([r.venue, r.city].filter { !$0.isEmpty }.joined(separator: ", "))
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                    }
                    if let party {
                        Text("\(party.receivers.count) \(party.receivers.count == 1 ? "receiver" : "receivers") · "
                             + "\(Fmt.number(party.ticketsSold)) tickets sold")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: RvSpace.s) {
                    HostStatusPill(status: request?.status ?? .published)
                    if let party { OrgTokenAmount(amount: party.tokenCollected) }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open party details")
    }
}

// MARK: - One party

struct OrganizerPartyReportView: View {
    let request: HostPartyRequest?
    let party: HostOrganizerTotals.Party?
    @Environment(\.dismiss) private var dismiss

    private var title: String { request?.partyName ?? party?.name ?? "Party" }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar(title, onBack: { dismiss() })
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    header
                    if let party {
                        takings(party)
                    } else {
                        RvCard {
                            Eyebrow("Rave Tokens")
                            Text(notLiveLine).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                                .padding(.top, RvSpace.xs).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let request { details(request) }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxxl)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .orgScreen()
    }

    private var notLiveLine: String {
        switch request?.status ?? .pending {
        case .pending: "Waiting for review. Approve it in Party requests; token totals show here once it's published."
        case .approved: "Approved as a draft. Publish it in the party editor; token totals show here once it's live."
        case .rejected: "This request was not approved."
        case .published: "No takings yet."
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: RvSpace.xs) {
            if let when = hostPartyWhen(request?.startsAt ?? party?.startsAt, request?.endsAt) { Eyebrow(when) }
            Text(title).rvStyle(RvType.displayM).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
            HStack(spacing: RvSpace.s) {
                HostStatusPill(status: request?.status ?? .published)
                if let s = party?.status, s != "published" { RvChip(partyStatusLabel(s)) }
            }
            .padding(.top, RvSpace.xs)
        }
    }

    @ViewBuilder private func takings(_ party: HostOrganizerTotals.Party) -> some View {
        RvCard {
            Eyebrow("Rave Tokens collected")
            OrgTokenAmount(amount: party.tokenCollected, numberStyle: RvType.displayL).padding(.top, RvSpace.s)
            HStack(alignment: .top, spacing: RvSpace.m) {
                OrgDirectoryFigure(label: "Tickets sold", value: Fmt.number(party.ticketsSold))
                OrgDirectoryFigure(label: "Bookings", value: Fmt.number(party.bookings))
                OrgDirectoryFigure(label: "Ticket revenue", value: Fmt.rupees(party.ticketRevenue))
            }
            .padding(.top, RvSpace.m)
        }
        .accessibilityElement(children: .combine)
        HStack(spacing: RvSpace.s) {
            SectionHeader("Tokens by receiver")
            RvChip("\(party.receivers.count)")
        }
        Text("Each email that takes Rave Tokens at this party, and how much it received.")
            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
        if party.receivers.isEmpty {
            Text("No payment receivers yet.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
        } else {
            RvCard(padding: 0) {
                ForEach(Array(party.receivers.enumerated()), id: \.offset) { i, r in
                    if i > 0 { RvDivider() }
                    HStack(spacing: RvSpace.m) {
                        Text(String(format: "%02d", i + 1)).rvStyle(RvType.mono).foregroundStyle(Rv.textDim)
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            HStack(spacing: RvSpace.s) {
                                Text(r.label).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                                if r.isOrganizer { RvChip("Organizer", color: Rv.textMuted) }
                            }
                            Text(([r.email == r.label ? nil : r.email,
                                   "\(r.receipts) \(r.receipts == 1 ? "payment" : "payments")"] as [String?])
                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        OrgTokenAmount(amount: r.total)
                    }
                    .padding(.vertical, RvSpace.m)
                    .accessibilityElement(children: .combine)
                }
                .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.xs)
            }
        }
    }

    @ViewBuilder private func details(_ r: HostPartyRequest) -> some View {
        SectionHeader("Request details")
        RvCard {
            VStack(alignment: .leading, spacing: RvSpace.s) {
                HostInfoLine(symbol: "person", text: r.hostName.isEmpty ? r.organizerLabel : r.hostName)
                if !r.email.isEmpty { HostInfoLine(symbol: "envelope", text: r.email) }
                if !r.phone.isEmpty { HostInfoLine(symbol: "phone", text: r.phone) }
                HostInfoLine(symbol: "mappin", text: [r.venue, r.address, r.city].filter { !$0.isEmpty }.joined(separator: ", "))
                if !r.category.isEmpty { HostInfoLine(symbol: "music.note", text: r.category) }
                if let sent = r.createdAt {
                    HostInfoLine(symbol: "clock", text: "Sent \(sent.formatted(date: .abbreviated, time: .shortened))")
                }
                if !r.description.isEmpty {
                    Text(r.description).rvStyle(RvType.bodyS).foregroundStyle(Rv.text)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, RvSpace.xs)
                }
                if !r.tiers.isEmpty { HostTierTable(tiers: r.tiers).padding(.top, RvSpace.xs) }
                if !r.imagePaths.isEmpty { HostPhotoStrip(paths: r.imagePaths).padding(.top, RvSpace.xs) }
                if r.status == .rejected, let note = r.reviewNote {
                    HostInfoLine(symbol: "xmark.circle", text: "Reason: \(note)", color: Rv.redText)
                }
            }
        }
    }
}
