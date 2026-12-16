//
//  RidesView.swift
//  Raverse-ios
//
//  Carpools (car / bike / cab) and Travel Together (train / bus / flight). A driver offers seats; riders
//  request one; the driver accepts or declines. Accepted riders join the ride's group chat.
//

import SwiftUI
import Supabase

struct RidesView: View {
    enum Kind { case carpool, travel }
    let kind: Kind
    var partyID: String?

    @Environment(\.dismiss) private var dismiss
    @AppStorage("party.city") private var savedCity = ""
    @State private var rides = CommunityList<Ride>()
    @State private var live = CommunityLive()
    @State private var offering = false
    @State private var showCityPicker = false
    @State private var showInfo = false
    @State private var managing: Ride?
    @State private var openGroup: String?
    @State private var busyID: String?
    @State private var actionError: String?
    @State private var modeFilter: RideMode?

    private var modes: [RideMode] { kind == .carpool ? RideMode.carpool : RideMode.travel }
    private var city: String? { partyID == nil && !savedCity.isEmpty ? savedCity : nil }
    private var title: String { kind == .carpool ? "Carpools" : "Travel Together" }
    private var shown: [Ride] { rides.items.filter { r in modeFilter.map { r.mode == $0.rawValue } ?? true } }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: RvSpace.m) {
                CommunityHeader(title, city: city ?? (partyID == nil ? "All cities" : nil),
                                onCity: partyID == nil ? { showCityPicker = true } : nil, onBack: { dismiss() }) {
                    CircleIconButton("plus", label: kind == .carpool ? "Offer a ride" : "Plan a trip") { offering = true }
                }
                if kind == .carpool {
                    CommunityBanner(eyebrow: "Carpools", title: "Share rides.\nSplit the cost.",
                                    message: "Find others heading to the same party and make the journey part of the night.",
                                    symbol: "car.fill", image: "party-1", onInfo: { showInfo = true })
                } else {
                    CommunityBanner(eyebrow: "Travel together", title: "Going out of town?\nGo together.",
                                    message: "Coming in by train, bus or flight for a festival? Find ravers on the same route.",
                                    symbol: "airplane", image: "party-3", onInfo: { showInfo = true })
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: RvSpace.s) {
                        CommunityPill(title: "All", selected: modeFilter == nil) { modeFilter = nil }
                        ForEach(modes) { m in
                            CommunityPill(title: m.label, symbol: m.symbol, selected: modeFilter == m) { modeFilter = m }
                        }
                    }
                }
                if let actionError { RvBanner(message: actionError) }
                CommunityListState(loaded: rides.loaded, isEmpty: shown.isEmpty, error: rides.error,
                                   emptySymbol: kind == .carpool ? "car" : "airplane",
                                   emptyTitle: kind == .carpool ? "No rides yet" : "No trips yet",
                                   emptyMessage: kind == .carpool ? "Driving to a party? Offer your spare seats."
                                                                  : "Travelling to a party? Post your route so others can join.",
                                   actionTitle: kind == .carpool ? "Offer a ride" : "Plan a trip", onAction: { offering = true },
                                   onRetry: { Task { await reload() } })
                ForEach(shown) { ride in
                    RideCard(ride: ride, busy: busyID == ride.id,
                             onRequest: { request(ride, cancel: false) },
                             onCancel: { request(ride, cancel: true) },
                             onManage: { managing = ride },
                             onChat: { openGroup = ride.groupId },
                             onReport: { report(ride) })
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
            live.start("rides", tables: [.init(name: "community_rides"), .init(name: "community_ride_requests")]) { await reload() }
        }
        .onDisappear { live.stop() }
        .navigationDestination(item: $openGroup) { GroupChatView(groupID: $0) }
        .sheet(isPresented: $offering) { OfferRideSheet(modes: modes, partyID: partyID, city: city) { Task { await reload() } } }
        .sheet(item: $managing) { ride in RideRequestsSheet(ride: ride) { Task { await reload() } } }
        .fullScreenCover(isPresented: $showCityPicker) {
            CityPickerView(current: city, partyCounts: [:]) { picked in savedCity = picked ?? "" }
        }
        .alert("How rides work", isPresented: $showInfo) {
            Button("Got it", role: .cancel) {}
        } message: {
            Text("Drivers offer seats and an optional cost share. Ask for a seat; once the driver accepts, you're both in the ride's group chat to sort out pickup. Agree on money in person, never pay a stranger in advance, and report anyone who seems off.")
        }
    }

    private func reload() async {
        await rides.load { try await CommunityService.rides(party: partyID, city: city, modes: modes) }
    }

    private func request(_ ride: Ride, cancel: Bool) {
        busyID = ride.id
        actionError = nil
        Task {
            do {
                try await CommunityService.requestSeat(ride.id, cancel: cancel)
                UISelectionFeedbackGenerator().selectionChanged()
                await reload()
            } catch { actionError = CommunityError.describe(error) }
            busyID = nil
        }
    }

    private func report(_ ride: Ride) {
        rides.replace(rides.items.filter { $0.driver.id != ride.driver.id })
        Task { try? await CommunityService.report(ride.driver.id, reason: "spam") }
    }
}

struct RideCard: View {
    let ride: Ride
    var busy = false
    let onRequest: () -> Void
    let onCancel: () -> Void
    let onManage: () -> Void
    let onChat: () -> Void
    let onReport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack(alignment: .top, spacing: RvSpace.m) {
                CommunityAvatar(person: ride.driver, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ride.isMine ? "Your ride" : ride.driver.name).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(1)
                    Text(ride.partyName).rvStyle(RvType.label).foregroundStyle(Rv.redText).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(CommunityTime.ago(ride.createdAt)).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
            }
            VStack(alignment: .leading, spacing: RvSpace.s) {
                fact(ride.rideMode.symbol, ride.rideMode.label)
                fact("location.north.fill", "\(ride.fromArea) → \(ride.venue)")
                fact("clock.fill", "Leaves \(CommunityTime.dayAndTime(ride.departAt))")
                fact("person.2.fill", ride.seatsLeft == 0 ? "Full" : "\(ride.seatsLeft) of \(ride.seats) \(ride.seats == 1 ? "seat" : "seats") available")
                if ride.costShare > 0 { fact("indianrupeesign", "\(Fmt.rupees(ride.costShare)) per person, agreed in person") }
                if !ride.note.isEmpty {
                    Text(ride.note).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
                }
            }
            actions
        }
        .padding(RvSpace.l)
        .background(
            ZStack(alignment: .trailing) {
                RoundedRectangle(cornerRadius: RvRadius.l).fill(Rv.surface0)
                RouteDoodle().stroke(Rv.text.opacity(0.06), lineWidth: 1).frame(width: 160).padding(.vertical, RvSpace.s)
            }
        )
        .overlay(RoundedRectangle(cornerRadius: RvRadius.l).stroke(Rv.border))
        .opacity(ride.status == "open" ? 1 : 0.6)
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: RvSpace.m) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Rv.red).frame(width: 20)
            Text(text).rvStyle(RvType.body).foregroundStyle(Rv.text).lineLimit(2)
        }
    }

    @ViewBuilder private var actions: some View {
        if ride.isMine {
            HStack(spacing: RvSpace.s) {
                RvButton(ride.pending > 0 ? "REQUESTS · \(ride.pending)" : "MANAGE", variant: ride.pending > 0 ? .primary : .secondary,
                         symbol: "person.badge.clock", height: 44, action: onManage)
                if ride.groupId != nil {
                    RvButton("CHAT", variant: .secondary, symbol: "bubble.left.and.bubble.right.fill", height: 44, action: onChat)
                }
            }
        } else {
            HStack(spacing: RvSpace.s) {
                switch ride.myRequest {
                case "pending":
                    RvButton("REQUESTED · CANCEL", variant: .secondary, loading: busy, height: 44, action: onCancel)
                case "accepted":
                    RvButton("CHAT WITH RIDE", symbol: "bubble.left.and.bubble.right.fill", height: 44, action: onChat)
                    RvButton("LEAVE", variant: .ghost, loading: busy, height: 44, action: onCancel).frame(width: 96)
                default:
                    RvButton(ride.seatsLeft == 0 ? "FULL" : "REQUEST A SEAT", enabled: ride.seatsLeft > 0 && ride.status == "open",
                             loading: busy, symbol: "hand.raised.fill", height: 44, action: onRequest)
                }
                Menu {
                    Button("Report and block \(ride.driver.name)", systemImage: "flag", role: .destructive, action: onReport)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Rv.textDim).frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("More for this ride")
            }
        }
    }
}

/// A faint street-map doodle behind the ride card.
private struct RouteDoodle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in 0..<6 {
            let x = r.minX + r.width * CGFloat(i) / 5
            p.move(to: .init(x: x, y: r.minY)); p.addLine(to: .init(x: x - 30, y: r.maxY))
        }
        for i in 0..<5 {
            let y = r.minY + r.height * CGFloat(i) / 4
            p.move(to: .init(x: r.minX, y: y)); p.addLine(to: .init(x: r.maxX, y: y + 18))
        }
        p.move(to: .init(x: r.minX + 20, y: r.minY + 20))
        p.addCurve(to: .init(x: r.maxX - 20, y: r.maxY - 16), control1: .init(x: r.midX, y: r.minY + 10), control2: .init(x: r.midX - 20, y: r.maxY))
        return p
    }
}

struct OfferRideSheet: View {
    let modes: [RideMode]
    var partyID: String?
    var city: String?
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var party: Event?
    @State private var mode: RideMode = .car
    @State private var from = ""
    @State private var depart = Date().addingTimeInterval(3600 * 6)
    @State private var seats = 3
    @State private var cost = ""
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?

    private var valid: Bool {
        party != nil && !from.trimmingCharacters(in: .whitespaces).isEmpty && from.count <= 80 && note.count <= 300
            && (Int(cost.filter(\.isNumber)) ?? 0) <= 50_000
    }

    var body: some View {
        CommunitySheet(title: modes.contains(.car) ? "Offer a ride" : "Plan a trip", action: "POST", busy: busy,
                       canSubmit: valid, error: error, onClose: { dismiss() }, onSubmit: submit) {
            PartyPickerField(selection: $party, city: city)
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                Eyebrow("How")
                HStack(spacing: RvSpace.s) {
                    ForEach(modes) { m in CommunityPill(title: m.label, symbol: m.symbol, selected: mode == m, fill: true) { mode = m } }
                }
            }
            CommunityField(title: "Leaving from", text: $from, prompt: modes.contains(.car) ? "Koramangala, Hauz Khas…" : "Mumbai CST, Delhi airport…")
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                Eyebrow("Leaving at")
                DatePicker("Leaving at", selection: $depart, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden().tint(Rv.red)
            }
            CommunityStepper(title: "Seats", value: $seats, range: 1...8)
            CommunityField(title: "Cost share per person (₹, optional)", text: $cost, prompt: "0", limit: 6, keyboard: .numberPad)
            CommunityField(title: "Note (optional)", text: $note, prompt: "AC car, pickup near the metro…", limit: 300, axis: .vertical)
        }
        .onAppear { mode = modes.first ?? .car }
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
                try await CommunityService.offerRide(party: party.id, mode: mode, from: from, departAt: depart, seats: seats,
                                                     costShare: Int(cost.filter(\.isNumber)) ?? 0, note: note)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDone()
                dismiss()
            } catch { self.error = CommunityError.describe(error) }
            busy = false
        }
    }
}

/// Driver's view of seat requests: accept, decline, close or reopen the ride.
struct RideRequestsSheet: View {
    let ride: Ride
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var requests = CommunityList<SeatRequest>()
    @State private var live = CommunityLive()
    @State private var busy: String?
    @State private var error: String?

    var body: some View {
        CommunitySheet(title: "Seat requests", action: ride.status == "open" ? "CLOSE THIS RIDE" : "REOPEN THIS RIDE",
                       busy: busy == "ride", error: error, onClose: { dismiss() }, onSubmit: toggleOpen) {
            Text("\(ride.taken) of \(ride.seats) seats taken · \(ride.fromArea) → \(ride.venue)")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            CommunityListState(loaded: requests.loaded, isEmpty: requests.items.isEmpty, error: requests.error,
                               emptySymbol: "person.badge.clock", emptyTitle: "No requests yet",
                               emptyMessage: "When someone asks for a seat, it shows up here.",
                               onRetry: { Task { await reload() } })
            ForEach(requests.items) { r in
                HStack(spacing: RvSpace.m) {
                    CommunityAvatar(person: r.rider, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.rider.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                        Text(r.status == "accepted" ? "Accepted" : (r.note.isEmpty ? CommunityTime.ago(r.createdAt) : r.note))
                            .rvStyle(RvType.bodyS).foregroundStyle(r.status == "accepted" ? Rv.success : Rv.textMuted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if r.status == "pending" {
                        CircleIconButton("xmark", label: "Decline \(r.rider.name)", size: 38, iconSize: 14) { answer(r, accept: false) }
                        CircleIconButton("checkmark", label: "Accept \(r.rider.name)", size: 38, iconSize: 14, tint: Rv.success) { answer(r, accept: true) }
                    } else {
                        TextAction("Remove", color: Rv.textMuted) { answer(r, accept: false) }
                    }
                }
                .opacity(busy == r.id ? 0.5 : 1)
                .disabled(busy != nil)
            }
        }
        .task {
            await reload()
            live.start("requests", tables: [.init(name: "community_ride_requests", filter: .eq("ride_id", value: ride.id))]) { await reload() }
        }
        .onDisappear { live.stop() }
    }

    private func reload() async { await requests.load { try await CommunityService.seatRequests(ride.id) } }

    private func answer(_ r: SeatRequest, accept: Bool) {
        busy = r.id
        error = nil
        Task {
            do { try await CommunityService.answerSeat(ride.id, rider: r.riderId, accept: accept); await reload(); onChange() }
            catch { self.error = CommunityError.describe(error) }
            busy = nil
        }
    }

    private func toggleOpen() {
        busy = "ride"
        Task {
            do { try await CommunityService.setRideOpen(ride.id, open: ride.status != "open"); onChange(); dismiss() }
            catch { self.error = CommunityError.describe(error) }
            busy = nil
        }
    }
}
