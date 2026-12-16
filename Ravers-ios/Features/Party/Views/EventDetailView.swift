//
//  EventDetailView.swift
//  Raverse-ios
//
//  The party page, one to one with Android `EventDetailView.kt`: a 460pt parallax poster that sinks into the
//  canvas, date / time / venue facts, the held pass as a ticket stub, lineup, about, the VENUE MAP with its 3D
//  stage view, ticket tiers, the event group, and a frosted CTA bar.
//

import SwiftUI

private let heroHeight: CGFloat = 460
private let contentMaxWidth: CGFloat = 560
/// Room left under the content for the frosted CTA bar.
private let barClearance: CGFloat = 104

struct EventDetailView: View {
    let event: Event

    @Environment(\.dismiss) private var dismiss
    @Environment(VaultStore.self) private var vault
    @Environment(WalletStore.self) private var wallet
    @Environment(\.showVaultPasses) private var showVaultPasses
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var isSaved: Bool { PartyBookmarks.shared.isSaved(event.id) }
    @State private var showBooking = false
    @State private var bookingTierID: String?
    @State private var bookingWasSaved = false
    @State private var showPasses = false
    @State private var showQr = false
    @State private var showChat = false
    @State private var scroll: CGFloat = 0
    @State private var plan: VenuePlan
    @State private var selectedZoneID: String?
    /// Rave Tokens (wallet flag only): Pay and Load from this party.
    @State private var showPayKicks = false
    @State private var showLoadKicks = false
    /// Interested / Going counts and the community block (live).
    @State private var social: EventSocialStore
    @State private var communityRoute: CommunityRoute?

    init(event: Event) {
        self.event = event
        _plan = State(initialValue: VenuePlanLoader.cached(event.id))
        _social = State(initialValue: EventSocialStore(partyID: event.id))
    }

    private var ticket: Ticket? { vault.ticket(for: event.id) }
    /// Nil unless the wallet is visible and this party is an open wallet event.
    private var kicks: EventKicks? { wallet.kicks(for: event.id) }
    private var payLive: Bool { canPayLive(kicks, fallbackStart: event.date) }
    private var bookings: [Ticket] { vault.tickets(for: event.id) }
    private var canBuy: Bool { !isHosted && !salesClosed && !availableTiers.isEmpty }
    /// A rave published from Profile > Host a rave: a listing only, with no passes on the server to sell.
    private var isHosted: Bool { event.id.hasPrefix("hosted-rave-") }
    private var salesClosed: Bool { event.date <= .now }
    private var availableTiers: [Pass] {
        if event.passes.isEmpty && event.fromPrice > 0 {
            return [Pass(id: "general", name: "General admission", detail: "Entry", price: event.fromPrice)]
        }
        return event.passes.filter { ($0.remaining ?? 1) > 0 }.sorted { $0.price < $1.price }
    }
    private var heldZoneID: String? { ticket.map { plan.zoneFor($0.tier).id } }
    private var collapseRange: CGFloat { heroHeight - 120 }
    private var collapse: CGFloat { min(max(scroll / collapseRange, 0), 1) }

    var body: some View {
        ZStack(alignment: .top) {
            Rv.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    hero
                    VStack(alignment: .leading, spacing: RvSpace.xxl) {
                        facts
                        if social.isAvailable { EventInterestRow(store: social, event: event) }
                        if let ticket {
                            VStack(alignment: .leading, spacing: RvSpace.s) {
                                HeldPassCard(ticket: ticket, onShowQr: { showQr = true }, onOpenVault: openPasses)
                                if bookings.count > 1 {
                                    let people = bookings.filter(\.isActive).reduce(0) { $0 + $1.quantity }
                                    Text("You have \(bookings.count) bookings for this party" + (people > 0 ? " · \(people) \(people == 1 ? "entry" : "entries") paid." : "."))
                                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                                    TextAction("SEE ALL IN VAULT", action: openPasses)
                                }
                                if canBuy {
                                    RvButton("BUY MORE PASSES", variant: .secondary, enabled: !vault.isBusy, symbol: "plus", height: 48) {
                                        bookingTierID = nil
                                        showBooking = true
                                    }
                                }
                            }
                        }
                        if let kicks {
                            if kicks.canPay {
                                TokensCard(onPay: { showPayKicks = true }, onLoad: { showLoadKicks = true })
                            } else {
                                LoadTokensPromptCard { showLoadKicks = true }
                            }
                        }
                        if !event.lineup.isEmpty { lineup }
                        if let about = event.about { aboutSection(about) }
                        VenueSection(plan: plan, passes: event.passes, heldZoneID: heldZoneID,
                                     selectedZoneID: selectedZoneID ?? heldZoneID,
                                     onSelect: { id in
                                         UISelectionFeedbackGenerator().selectionChanged()
                                         selectedZoneID = id
                                     },
                                     onBook: !salesClosed ? { pass in
                                         bookingTierID = pass.id
                                         showBooking = true
                                     } : nil)
                        if !event.passes.isEmpty { tiers }
                        eventGroup
                        if social.isAvailable {
                            EventCommunitySection(store: social, event: event) { communityRoute = $0 }
                        }
                        Color.clear.frame(height: barClearance)
                    }
                    .frame(maxWidth: contentMaxWidth)
                    .padding(.horizontal, RvSpace.gutter)
                }
                .frame(maxWidth: .infinity)
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in scroll = y }
            .ignoresSafeArea(edges: .top)

            topBar
        }
        .overlay(alignment: .bottom) { ctaBar }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: event.id) { plan = await VenuePlanLoader.load(event.id) }
        .task { await social.start() }
        .onDisappear { social.stop() }
        .navigationDestination(item: $communityRoute) { CommunityDestination(route: $0) }
        // Loads the wallet and open events once when nothing is in memory (a no-op with the wallet off).
        .task { if wallet.isEnabled && (wallet.snapshot == nil || wallet.openEvents.isEmpty) && !wallet.isLoading { await wallet.refresh() } }
        .fullScreenCover(isPresented: $showPayKicks) { PayFlowView() }
        .fullScreenCover(isPresented: $showLoadKicks) { LoadTokensView() }
        .fullScreenCover(isPresented: $showBooking, onDismiss: {
            if bookingWasSaved {
                bookingWasSaved = false
                openPasses()
            }
        }) {
            TicketCheckoutFlowView(event: event, tiers: availableTiers, initialTierID: bookingTierID,
                onFinish: { showBooking = false },
                onCompleted: { bookingWasSaved = true; showBooking = false })
        }
        .sheet(isPresented: Binding(get: { showQr && ticket?.isActive == true }, set: { showQr = $0 })) {
            if let ticket { PassQrSheet(event: event, ticket: ticket) { showQr = false } }
        }
        .navigationDestination(isPresented: $showPasses) { VaultView(initialTab: .passes) }
        .navigationDestination(isPresented: $showChat) { EventChatView(event: event) }
    }

    private func openPasses() {
        if let showVaultPasses { showVaultPasses() } else { showPasses = true }
    }

    // MARK: - Top bar

    private var topBar: some View {
        RvTopBar(overImage: true, onBack: { dismiss() }) {
            ShareLink(item: "\(event.name) · \(event.venue), \(event.city) · \(Fmt.dateBadge(event.date)) — on RAVERS.IN") {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(Rv.text)
                    .frame(width: 40, height: 40)
                    .glassEffect(RvGlass.standard, in: Circle())
                    .frame(width: RvSpace.touch, height: RvSpace.touch)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Share \(event.name)")
            CircleIconButton(isSaved ? "bookmark.fill" : "bookmark",
                             label: isSaved ? "Remove \(event.name) from saved" : "Save \(event.name)",
                             tint: isSaved ? Rv.red : Rv.text, background: .black.opacity(0.45)) {
                UISelectionFeedbackGenerator().selectionChanged()
                PartyBookmarks.shared.toggle(event.id)
            }
        }
        .background(alignment: .top) {
            Rv.background.opacity(0.94 * collapse)
                .overlay(alignment: .bottom) { if collapse >= 1 { Rectangle().fill(Rv.hairline).frame(height: 1) } }
                .ignoresSafeArea(edges: .top)
        }
    }

    // MARK: - CTA bar

    /// Replaces SOLD OUT on a hosted rave (Android HostedNotice): it was never ticketed.
    private struct HostedRaveNotice: View {
        var body: some View {
            HStack(spacing: RvSpace.m) {
                Rectangle().fill(Rv.red).frame(width: 3, height: 34)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Eyebrow("Hosted by you", color: Rv.red)
                    Text("This is a free listing, so passes can't be booked here. Ticketed parties are published from Organizer.")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 56)
            .accessibilityElement(children: .combine)
        }
    }

    private var ctaBar: some View {
        EventFrostedBar {
            Group {
                if isHosted {
                    HostedRaveNotice()
                } else if let ticket, ticket.isActive, payLive {
                    HStack(spacing: RvSpace.s) {
                        RvButton("VIEW PASS", variant: .secondary, symbol: "qrcode") { showQr = true }
                        RvButton("PAY") { showPayKicks = true }
                    }
                } else if let ticket, ticket.isActive {
                    RvButton("VIEW PASS", variant: .secondary, symbol: "qrcode") { showQr = true }
                } else if ticket != nil, canBuy, let first = availableTiers.first {
                    RvButton("GET PASS · FROM \(Fmt.rupees(first.price))", enabled: !vault.isBusy, symbol: "ticket.fill") {
                        bookingTierID = nil
                        showBooking = true
                    }
                } else if ticket != nil {
                    RvButton("VIEW IN VAULT", variant: .secondary, symbol: "ticket") { openPasses() }
                } else if salesClosed {
                    RvButton("SALES CLOSED", variant: .secondary, enabled: false) {}
                } else if let first = availableTiers.first {
                    RvButton("GET PASS · FROM \(Fmt.rupees(first.price))", enabled: !vault.isBusy, symbol: "ticket.fill") {
                        bookingTierID = nil
                        showBooking = true
                    }
                } else if event.passes.isEmpty {
                    // No passes on the page yet: not the same as sold out.
                    RvButton("TICKETS COMING SOON", variant: .secondary, enabled: false) {}
                } else {
                    RvButton("SOLD OUT", variant: .secondary, enabled: false) {}
                }
            }
            .frame(maxWidth: contentMaxWidth)
            .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.m)
        }
    }

    // MARK: - Hero

    private var hero: some View {
        let parallax = !reduced
        return ZStack(alignment: .bottom) {
            Color.clear
                .overlay {
                    PartyPoster(imageName: event.imageName)
                        .scaleEffect(parallax ? 1 + 0.06 * collapse : 1)
                        .offset(y: parallax ? max(scroll, 0) * 0.5 : 0)
                }
                .clipped()
                .accessibilityHidden(true)
            LinearGradient(stops: [
                .init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.25),
                .init(color: .clear, location: 0.5), .init(color: Rv.background.opacity(0.85), location: 0.82),
                .init(color: Rv.background, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            Rv.background.opacity(0.7 * collapse)
            VStack(alignment: .leading, spacing: RvSpace.m) {
                EventWhenBadge(date: event.date)
                if !event.genres.isEmpty {
                    HStack(spacing: RvSpace.xs + RvSpace.xxs) { ForEach(event.genres.prefix(3), id: \.self) { RvChip($0) } }
                }
                Text(event.name.uppercased()).rvStyle(RvType.displayXL).foregroundStyle(Rv.text)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(maxWidth: contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.l)
        }
        .frame(maxWidth: .infinity)
        .frame(height: heroHeight)
        .clipped()
    }

    // MARK: - Facts

    private var facts: some View {
        VStack(alignment: .leading, spacing: RvSpace.l) {
            HStack {
                EventDateReadout(date: event.date)
                Spacer()
                if let start = event.startTimeText, let end = event.endTimeText {
                    HStack(spacing: RvSpace.xs + RvSpace.xxs) {
                        Image(systemName: "clock").font(.system(size: 13)).foregroundStyle(Rv.textMuted)
                        Text("\(start) — \(end)").rvStyle(RvType.mono).foregroundStyle(Rv.text)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("From \(start) to \(end)")
                }
            }
            RvDivider()
            HStack(alignment: .top, spacing: RvSpace.m) {
                Image(systemName: "mappin.and.ellipse").font(.system(size: 16)).foregroundStyle(Rv.red)
                    .frame(width: 18).padding(.top, RvSpace.xxs)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text(event.venue).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                    if !event.city.isEmpty { Text(event.city.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim) }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: RvSpace.s)
                DirectionsButton(event: event)
            }
        }
    }

    // MARK: - Lineup

    private var lineup: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Lineup")
            RvCard(padding: 0) {
                ForEach(Array(event.lineup.enumerated()), id: \.offset) { i, slot in
                    if i > 0 { RvDivider() }
                    let headline = slot.isHeadline
                    HStack(spacing: 0) {
                        Rectangle().fill(headline ? Rv.red : Rv.borderStrong).frame(width: 3, height: headline ? 32 : 12)
                        Spacer().frame(width: RvSpace.m)
                        Text(slot.time).rvStyle(RvType.mono).foregroundStyle(headline ? Rv.red : Rv.textDim)
                            .frame(width: 56, alignment: .leading)
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            if headline { Eyebrow("Headliner", color: Rv.red) }
                            Text(headline ? slot.artist.uppercased() : slot.artist)
                                .rvStyle(headline ? RvType.displayS : RvType.titleS).foregroundStyle(Rv.text)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 56)
                    .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(slot.time), \(slot.artist)" + (headline ? ", headliner" : ""))
                }
            }
        }
    }

    private func aboutSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader(event.aboutTitle)
            Text(text).rvStyle(RvType.body).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Tickets

    private var tiers: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Tickets")
            RvCard(padding: 0) {
                ForEach(Array(event.passes.sorted { $0.price < $1.price }.enumerated()), id: \.element.id) { i, pass in
                    if i > 0 { RvDivider() }
                    let soldOut = pass.remaining == 0
                    HStack(spacing: 0) {
                        Rectangle().fill(plan.zoneFor(pass).color).frame(width: 3, height: 32)
                        Spacer().frame(width: RvSpace.m)
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Text(pass.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                            if let detail = pass.detail { Text(detail).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted) }
                        }
                        Spacer(minLength: RvSpace.s)
                        VStack(alignment: .trailing, spacing: RvSpace.xxs) {
                            PriceText(amount: pass.price)
                            if let remaining = pass.remaining {
                                if soldOut {
                                    Text("SOLD OUT").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                                } else {
                                    Text("\(remaining) LEFT").rvStyle(RvType.monoS)
                                        .foregroundStyle(remaining <= 20 ? Rv.warning : Rv.textDim)
                                }
                            }
                        }
                    }
                    .padding(RvSpace.l)
                    .opacity(soldOut ? 0.45 : 1)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - Event group

    private var eventGroup: some View {
        let enabled = ticket?.grantsEventChat == true
        let message: String = {
            if enabled { return "Talk to the other pass holders heading to this one." }
            if ticket?.paymentStatus == "pending" { return "Your access opens once payment is confirmed." }
            if ticket != nil { return "The group is open to confirmed pass holders only." }
            return "Book a pass to join this event's group. Access opens once payment is confirmed."
        }()
        return VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Event group")
            RvCard {
                HStack(alignment: .top, spacing: RvSpace.m) {
                    Image(systemName: enabled ? "bubble.left.and.bubble.right.fill" : "lock")
                        .font(.system(size: 16)).foregroundStyle(enabled ? Rv.red : Rv.textMuted)
                        .frame(width: 18).padding(.top, RvSpace.xxs)
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Text("Pass holders only").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                        Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer().frame(height: RvSpace.l)
                RvButton("OPEN EVENT GROUP", variant: .secondary, enabled: enabled, symbol: "person.3.fill", height: 48) {
                    showChat = true
                }
            }
        }
    }
}

// MARK: - Your pass

private func entries(_ n: Int) -> String { n == 1 ? "1 entry" : "\(n) entries" }

private struct HeldPassCard: View {
    let ticket: Ticket
    let onShowQr: () -> Void
    let onOpenVault: () -> Void

    var body: some View {
        let pending = ticket.paymentStatus == "pending"
        VStack(alignment: .leading, spacing: RvSpace.s) {
            EventTicketStub(splitFraction: 0.62, accent: pending ? Rv.warning : Rv.red) {
                Eyebrow("Your pass", color: pending ? Rv.warning : Rv.red)
                Spacer().frame(height: RvSpace.s)
                Text(ticket.tier.name.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text).lineLimit(1)
                Spacer().frame(height: RvSpace.xs)
                Text("\(entries(ticket.quantity)) · \(ticket.statusLabel)".uppercased()).rvStyle(RvType.monoS)
                    .foregroundStyle(Rv.textMuted)
            } bottom: {
                HStack {
                    VStack(alignment: .leading, spacing: RvSpace.xxs) {
                        Eyebrow(ticket.code != nil ? "Code" : "Booking", color: Rv.textDim)
                        Text(ticket.code ?? String(ticket.id.prefix(8)).uppercased()).rvStyle(RvType.mono)
                            .foregroundStyle(Rv.text).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: RvSpace.s)
                    if ticket.isActive {
                        RvButton("SHOW QR", variant: .secondary, symbol: "qrcode", height: 48, action: onShowQr)
                            .frame(width: 136)
                    } else {
                        TextAction("VIEW IN VAULT", action: onOpenVault)
                    }
                }
            }
            .opacity(pending ? 0.5 : 1)
            if pending {
                Text("PAYMENT PENDING — not valid for entry yet").rvStyle(RvType.monoS).foregroundStyle(Rv.warning)
            }
        }
    }
}

private struct PassQrSheet: View {
    let event: Event
    let ticket: Ticket
    let onDone: () -> Void

    var body: some View {
        let content = ticket.code ?? ticket.id
        ScrollView {
            VStack(spacing: RvSpace.m) {
                Eyebrow("Your pass", color: Rv.red)
                Text(event.name.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                Text(ticket.admitsLabel).rvStyle(RvType.displayS).foregroundStyle(Rv.red).multilineTextAlignment(.center)
                Text(ticket.tier.name.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
                EventQrImage(content: content, label: "Entry QR code for \(event.name)").padding(.vertical, RvSpace.s)
                Text(content).rvStyle(RvType.mono).foregroundStyle(Rv.text).textSelection(.enabled)
                Text("Show this at the door. One scan lets \(ticket.quantity == 1 ? "you" : "all \(ticket.quantity) of you") in.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                RvButton("DONE", variant: .ghost, height: 48, action: onDone).padding(.top, RvSpace.s)
            }
            .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.xl).padding(.bottom, RvSpace.l)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Rv.surface)
        .presentationCornerRadius(RvRadius.l)
    }
}

#Preview {
    NavigationStack {
        EventDetailView(event: Event(
            id: "x", name: "VOID FREQUENCY", venue: "Warehouse 7, Peenya Industrial Area", city: "Bengaluru",
            distanceKm: 14.2, date: .now.addingTimeInterval(86400 * 5), genres: ["Techno", "Industrial"],
            fromPrice: 799, imageName: "party-1",
            passes: [Pass(id: "p1", name: "Phase 1", detail: "Entry", price: 799, remaining: 12),
                     Pass(id: "pit", name: "Front pit", detail: "Barrier access", price: 1499, remaining: 40),
                     Pass(id: "deck", name: "VIP deck", detail: "Private bar", price: 2999, remaining: nil)],
            startTimeText: "21:00", endTimeText: "04:00",
            lineup: [LineupSlot(time: "21:00", artist: "NULLPOINT"),
                     LineupSlot(time: "03:00", artist: "ARKA b2b NULLPOINT", isHeadline: true)],
            about: "Raw industrial techno inside a working warehouse."))
        .environment(VaultStore())
        .environment(PaymentMethodStore())
    }
}
