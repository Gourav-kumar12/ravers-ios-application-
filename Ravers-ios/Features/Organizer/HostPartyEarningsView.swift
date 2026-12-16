import SwiftUI

// Organizer earnings (super admins): `host_party_organizer_totals()`, per organizer → their parties → tickets
// sold, bookings, ticket revenue, token money collected and what each payment receiver took.

struct HostPartyEarningsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var organizers: [HostOrganizerTotals] = []
    @State private var loaded = false
    @State private var error: String?

    private var revenue: Int { organizers.reduce(0) { $0 + $1.ticketRevenue } }
    private var tokens: Int { organizers.reduce(0) { $0 + $1.tokenCollected } }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Organizer earnings", onBack: { dismiss() })
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    if let error, organizers.isEmpty {
                        RvErrorState(message: error, title: "Couldn't load") { Task { await load() } }
                    } else if !loaded {
                        RvLoader(barWidth: 3, height: 20).frame(maxWidth: .infinity).padding(RvSpace.xl)
                    } else if organizers.isEmpty {
                        RvEmptyState(symbol: "indianrupeesign.circle", title: "No organizers yet",
                                     message: "Organizers show here once a Host a Party request is published.")
                    } else {
                        if let error { RvBanner(message: "Couldn't refresh. \(error)", actionTitle: "RETRY") { Task { await load() } } }
                        summary
                        ForEach(organizers) { OrganizerCard(organizer: $0) }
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
        .task { await load() }
    }

    private var summary: some View {
        RvCard {
            Eyebrow("All organizers")
            HStack(alignment: .top, spacing: RvSpace.l) {
                EarningsFigure(label: "Ticket revenue", value: Fmt.rupees(revenue), big: true)
                EarningsFigure(label: "Token money", value: Fmt.rupees(tokens), big: true)
            }
            .padding(.top, RvSpace.s)
            Text("\(organizers.count) \(organizers.count == 1 ? "organizer" : "organizers") · \(organizers.reduce(0) { $0 + $1.parties.count }) parties")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).padding(.top, RvSpace.s)
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        do {
            organizers = try await HostPartyService.organizerTotals()
                .sorted { $0.ticketRevenue + $0.tokenCollected > $1.ticketRevenue + $1.tokenCollected }
            error = nil
        } catch {
            self.error = HostPartyError.from(error).errorDescription
        }
        loaded = true
    }
}

private struct EarningsFigure: View {
    let label: String
    let value: String
    var big = false

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.xxs) {
            Text(value).rvStyle(big ? RvType.readoutM : RvType.price).foregroundStyle(Rv.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(label.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct OrganizerCard: View {
    let organizer: HostOrganizerTotals
    @State private var open = true

    var body: some View {
        RvCard {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: RvSpace.m) {
                    VStack(alignment: .leading, spacing: RvSpace.xxs) {
                        Text(organizer.label).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(1)
                        if !organizer.email.isEmpty, organizer.email != organizer.label {
                            Text(organizer.email).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ProfileChevron(symbol: open ? "chevron.up" : "chevron.down")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Hide parties" : "Show parties")
            HStack(alignment: .top, spacing: RvSpace.m) {
                EarningsFigure(label: "Tickets", value: Fmt.number(organizer.ticketsSold))
                EarningsFigure(label: "Ticket revenue", value: Fmt.rupees(organizer.ticketRevenue))
                EarningsFigure(label: "Token money", value: Fmt.rupees(organizer.tokenCollected))
            }
            .padding(.top, RvSpace.m)
            if open {
                if organizer.parties.isEmpty {
                    Text("No parties yet.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).padding(.top, RvSpace.m)
                }
                ForEach(organizer.parties) { party in
                    RvDivider().padding(.vertical, RvSpace.m)
                    PartyEarnings(party: party)
                }
            }
        }
    }
}

private struct PartyEarnings: View {
    let party: HostOrganizerTotals.Party

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            if let d = party.startsAt { Eyebrow(Fmt.dateBadge(d)) }
            Text(party.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
            HStack(alignment: .top, spacing: RvSpace.m) {
                EarningsFigure(label: "Sold", value: Fmt.number(party.ticketsSold))
                EarningsFigure(label: "Bookings", value: Fmt.number(party.bookings))
                EarningsFigure(label: "Tickets ₹", value: Fmt.rupees(party.ticketRevenue))
                EarningsFigure(label: "Tokens ₹", value: Fmt.rupees(party.tokenCollected))
            }
            .accessibilityElement(children: .combine)
            if party.receivers.isEmpty {
                Text("No payment receivers yet.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Eyebrow("Payment receivers · \(party.receivers.count)").padding(.vertical, RvSpace.s)
                    ForEach(Array(party.receivers.enumerated()), id: \.offset) { i, r in
                        if i > 0 { RvDivider() }
                        HStack(spacing: RvSpace.m) {
                            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                                Text(r.label).rvStyle(RvType.label).foregroundStyle(Rv.text).lineLimit(1)
                                Text("\(r.receipts) \(r.receipts == 1 ? "receipt" : "receipts")" + (r.email.isEmpty || r.email == r.label ? "" : " · \(r.email)"))
                                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(Fmt.rupees(r.total)).rvStyle(RvType.price).foregroundStyle(Rv.text)
                        }
                        .padding(.vertical, RvSpace.s)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, RvSpace.m)
                .glassEffect(RvGlass.standard, in: RoundedRectangle(cornerRadius: RvRadius.s, style: .continuous))
            }
        }
    }
}
