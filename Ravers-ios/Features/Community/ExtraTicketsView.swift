//
//  ExtraTicketsView.swift
//  Raverse-ios
//
//  Extra Tickets: ravers list spare tickets for a party; buyers message the seller in a private chat.
//  RAVERS.IN never handles these payments, so the screen tells people to verify before paying.
//

import SwiftUI

struct ExtraTicketsView: View {
    var partyID: String?

    @Environment(\.dismiss) private var dismiss
    @AppStorage("party.city") private var savedCity = ""
    @State private var listings = CommunityList<TicketListing>()
    @State private var live = CommunityLive()
    @State private var sort = "newest"
    @State private var selling = false
    @State private var showInfo = false
    @State private var showCityPicker = false
    @State private var openGroup: String?
    @State private var busyID: String?
    @State private var actionError: String?
    @State private var mineOnly = false

    private var city: String? { partyID == nil && !savedCity.isEmpty ? savedCity : nil }
    private var shown: [TicketListing] {
        mineOnly ? listings.items.filter(\.isMine) : listings.items.filter { $0.status == "active" || $0.isMine }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: RvSpace.m) {
                CommunityHeader("Extra Tickets", city: city ?? (partyID == nil ? "All cities" : nil),
                                onCity: partyID == nil ? { showCityPicker = true } : nil, onBack: { dismiss() }) {
                    CircleIconButton(mineOnly ? "person.fill" : "person", label: mineOnly ? "Show all listings" : "Show my listings",
                                     tint: mineOnly ? Rv.red : Rv.text) { mineOnly.toggle() }
                    CircleIconButton("plus", label: "Sell a ticket") { selling = true }
                }
                CommunityBanner(eyebrow: "Extra tickets", title: "Got an extra ticket?\nNeed a ticket?",
                                message: "Raver to raver. Sell or find spare tickets with people going to the same party. Always verify.",
                                symbol: "ticket.fill", image: "party-2", onInfo: { showInfo = true })
                HStack(spacing: RvSpace.s) {
                    Menu {
                        Picker("Sort", selection: $sort) {
                            Text("Newest").tag("newest")
                            Text("Lowest price").tag("price")
                            Text("Party date").tag("date")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(sort == "price" ? "Lowest price" : sort == "date" ? "Party date" : "Newest")
                        }
                        .rvStyle(RvType.label).foregroundStyle(Rv.textMuted)
                        .padding(.horizontal, 14).frame(minHeight: 40)
                        .overlay(Capsule().stroke(Rv.border))
                    }
                    Spacer()
                    Text("\(shown.count) LISTED").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                }
                if let actionError { RvBanner(message: actionError) }
                CommunityListState(loaded: listings.loaded, isEmpty: shown.isEmpty, error: listings.error,
                                   emptySymbol: "ticket", emptyTitle: mineOnly ? "No listings from you" : "No spare tickets yet",
                                   emptyMessage: "Can't make it to a party? List your ticket so another raver can go.",
                                   actionTitle: "Sell a ticket", onAction: { selling = true },
                                   onRetry: { Task { await reload() } })
                ForEach(shown) { listing in
                    TicketListingCard(listing: listing, busy: busyID == listing.id,
                                      onContact: { contact(listing) },
                                      onStatus: { status in setStatus(listing, status) },
                                      onReport: { report(listing) })
                }
            }
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xxxl)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await reload() }
        .task(id: "\(savedCity)|\(sort)") {
            await reload()
            live.start("tickets", tables: [.init(name: "community_ticket_listings")]) { await reload() }
        }
        .onDisappear { live.stop() }
        .navigationDestination(item: $openGroup) { GroupChatView(groupID: $0) }
        .sheet(isPresented: $selling) { SellTicketSheet(partyID: partyID, city: city) { Task { await reload() } } }
        .fullScreenCover(isPresented: $showCityPicker) {
            CityPickerView(current: city, partyCounts: [:]) { picked in savedCity = picked ?? "" }
        }
        .alert("How Extra Tickets works", isPresented: $showInfo) {
            Button("Got it", role: .cancel) {}
        } message: {
            Text("Sellers list spare tickets. Buyers message them here to agree the handover. RAVERS.IN doesn't take payments for these tickets, so check the ticket before you pay and never pay a stranger in advance. Report anyone who seems off.")
        }
    }

    private func reload() async {
        await listings.load { try await CommunityService.listings(party: partyID, city: city, sort: sort) }
    }

    private func contact(_ listing: TicketListing) {
        busyID = listing.id
        actionError = nil
        Task {
            do { openGroup = try await CommunityService.contactSeller(listing.id) }
            catch { actionError = CommunityError.describe(error) }
            busyID = nil
        }
    }

    private func setStatus(_ listing: TicketListing, _ status: String) {
        busyID = listing.id
        Task {
            do { try await CommunityService.setListing(listing.id, status: status); await reload() }
            catch { actionError = CommunityError.describe(error) }
            busyID = nil
        }
    }

    private func report(_ listing: TicketListing) {
        listings.replace(listings.items.filter { $0.seller.id != listing.seller.id })
        Task { try? await CommunityService.report(listing.seller.id, reason: "spam") }
    }
}

/// A ticket-shaped card: date stub on the left, party and tier on the right, price in green.
struct TicketListingCard: View {
    let listing: TicketListing
    var busy = false
    let onContact: () -> Void
    let onStatus: (String) -> Void
    let onReport: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 2) {
                Text(CommunityTime.day(listing.partyStartsAt)).rvStyle(RvType.readoutL).foregroundStyle(Rv.red)
                Text(CommunityTime.month(listing.partyStartsAt)).rvStyle(RvType.monoS).foregroundStyle(Rv.redText)
                Rectangle().fill(Rv.red.opacity(0.5)).frame(width: 22, height: 1).padding(.vertical, 2)
                Text(CommunityTime.weekday(listing.partyStartsAt)).rvStyle(RvType.monoS).foregroundStyle(Rv.redText.opacity(0.8))
            }
            .frame(width: 72)
            Rectangle().fill(Rv.hairline).frame(width: 1)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Text(listing.partyName).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(1)
                Label("\(listing.venue), \(listing.city)", systemImage: "mappin")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                Line().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(Rv.border).frame(height: 1)
                HStack(alignment: .firstTextBaseline) {
                    Label("\(listing.tierName) × \(listing.quantity) \(listing.quantity == 1 ? "ticket" : "tickets")", systemImage: "tag.fill")
                        .rvStyle(RvType.titleS).foregroundStyle(Color(hex: 0x8F7CFF)).lineLimit(1)
                    Spacer(minLength: RvSpace.s)
                    Text(listing.priceEach == 0 ? "FREE" : Fmt.rupees(listing.priceEach * listing.quantity))
                        .rvStyle(RvType.readoutM).foregroundStyle(Rv.success)
                }
                HStack(spacing: RvSpace.s) {
                    CommunityAvatar(person: listing.seller, size: 22)
                    Text(listing.isMine ? "You" : listing.seller.name).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(CommunityTime.ago(listing.createdAt)).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                }
                if !listing.note.isEmpty {
                    Text(listing.note).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
                }
                actions
            }
            .padding(RvSpace.m)
        }
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
        .opacity(listing.status == "active" ? 1 : 0.55)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var actions: some View {
        if listing.isMine {
            HStack(spacing: RvSpace.s) {
                if listing.status == "active" {
                    RvButton("MARK SOLD", variant: .secondary, loading: busy, height: 40) { onStatus("sold") }
                    RvButton("REMOVE", variant: .ghost, enabled: !busy, height: 40) { onStatus("withdrawn") }
                } else {
                    Text(listing.status == "sold" ? "SOLD" : "REMOVED").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                    Spacer()
                    RvButton("RELIST", variant: .secondary, loading: busy, height: 40) { onStatus("active") }.frame(width: 120)
                }
            }
        } else {
            HStack(spacing: RvSpace.s) {
                RvButton("MESSAGE SELLER", loading: busy, symbol: "bubble.left.fill", height: 40, action: onContact)
                Menu {
                    Button("Report and block \(listing.seller.name)", systemImage: "flag", role: .destructive, action: onReport)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Rv.textDim).frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("More for this listing")
            }
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path { Path { p in p.move(to: .init(x: 0, y: rect.midY)); p.addLine(to: .init(x: rect.maxX, y: rect.midY)) } }
    }
}

struct SellTicketSheet: View {
    var partyID: String?
    var city: String?
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var party: Event?
    @State private var tier = "GA"
    @State private var quantity = 1
    @State private var price = ""
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?

    private var priceValue: Int? { Int(price.filter(\.isNumber)) }
    private var valid: Bool {
        party != nil && !tier.trimmingCharacters(in: .whitespaces).isEmpty && tier.count <= 40
            && (priceValue ?? -1) >= 0 && (priceValue ?? 0) <= 200_000 && note.count <= 300
    }

    var body: some View {
        CommunitySheet(title: "Sell a ticket", action: "LIST TICKET", busy: busy, canSubmit: valid, error: error,
                       onClose: { dismiss() }, onSubmit: submit) {
            PartyPickerField(selection: $party, city: city)
            CommunityField(title: "Ticket type", text: $tier, prompt: "GA, VIP, Phase 1…", limit: 40)
            CommunityStepper(title: "Tickets", value: $quantity, range: 1...10)
            CommunityField(title: "Price per ticket (₹)", text: $price, prompt: "1500", limit: 7, keyboard: .numberPad)
            if let priceValue, quantity > 1 {
                Text("Total \(Fmt.rupees(priceValue * quantity)) for \(quantity) tickets").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            }
            CommunityField(title: "Note (optional)", text: $note, prompt: "How you'll hand it over", limit: 300, axis: .vertical)
            Text("Don't post a ticket's QR code or booking ID publicly. Share it only after you've agreed with the buyer.")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
        }
        .task {
            await UpcomingParties.shared.load()
            if let partyID, party == nil { party = UpcomingParties.shared.events.first { $0.id == partyID } }
        }
    }

    private func submit() {
        guard let party, let priceValue else { return }
        busy = true
        error = nil
        Task {
            do {
                try await CommunityService.listTicket(party: party.id, tier: tier, quantity: quantity, priceEach: priceValue, note: note)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDone()
                dismiss()
            } catch { self.error = CommunityError.describe(error) }
            busy = false
        }
    }
}
