import SwiftUI

/// Vault tab root (Android features/vault/VaultView.kt): HOLDING / PASSES / ORDERS, plus TOKENS when the
/// Rave Tokens wallet is on. Pushed from other screens it shows a back bar instead of the tab header.
struct VaultView: View {
    @Environment(VaultStore.self) private var vault
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: VaultTab = .holding
    @State private var checkout: VaultCheckout?
    @State private var errorMessage: String?
    @State private var pendingRemoval: VaultItem?
    @State private var qrTicket: Ticket?
    @State private var showPayKicks = false
    @State private var showLoadKicks = false
    @Binding private var requestedTab: VaultTab?
    private let pushed: Bool

    /// The Vault tab root.
    init(requestedTab: Binding<VaultTab?>) {
        _requestedTab = requestedTab
        pushed = false
    }

    /// Pushed from another screen (back bar).
    init(initialTab: VaultTab = .holding) {
        _selectedTab = State(initialValue: initialTab)
        _requestedTab = .constant(nil)
        pushed = true
    }

    private struct VaultCheckout: Identifiable {
        let id = UUID()
        let items: [VaultItem]
    }

    enum VaultTab: String, CaseIterable, Identifiable {
        case holding = "HOLDING"
        case passes  = "PASSES"
        case orders  = "ORDERS"
        /// Rave Tokens. Shown, and selectable, only while the wallet flag is on.
        case tokens  = "TOKENS"
        var id: String { rawValue }
    }

    private var visibleTabs: [VaultTab] { VaultTab.allCases.filter { $0 != .tokens || wallet.isEnabled } }
    private var shownTab: VaultTab { selectedTab == .tokens && !wallet.isEnabled ? .holding : selectedTab }

    var body: some View {
        VStack(spacing: 0) {
            if pushed {
                RvTopBar("Vault", onBack: { dismiss() }) { badge }
            } else {
                TabHeader("Vault") { badge }
            }
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    picker
                    content
                }
                .padding(.horizontal, RvSpace.gutter)
                .padding(.top, RvSpace.s)
                .padding(.bottom, RvSpace.xxl)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await vault.load()
                if shownTab == .tokens { await wallet.refresh() }
            }
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await vault.load() }
        .task { await wallet.refresh() }
        .onChange(of: requestedTab, initial: true) { _, tab in
            if let tab {
                selectedTab = tab
                requestedTab = nil
            }
        }
        .alert("Couldn't update Vault", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(errorMessage ?? "") }
        .alert("Remove from Vault?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { item in
            Button("REMOVE", role: .destructive) { updateCart { try await vault.remove(item) } }
            Button("Cancel", role: .cancel) { }
        } message: { item in
            Text("\(item.product.name)\(item.size.map { " · size \($0)" } ?? "") will be taken out of your Vault.")
        }
        .sheet(item: $qrTicket) { ticket in
            TicketQrSheet(ticket: ticket)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Rv.surface)
        }
        .fullScreenCover(item: $checkout) { selection in
            CheckoutFlowView(
                items: selection.items,
                fromVault: true,
                onFinish: { checkout = nil },
                onOrderCompleted: { selectedTab = .orders }
            )
        }
        .fullScreenCover(isPresented: $showPayKicks) { PayFlowView() }
        .fullScreenCover(isPresented: $showLoadKicks) { LoadTokensView() }
    }

    /// Header badge: the user's Rave Tokens (wallet flag only); tapping it opens the TOKENS segment.
    @ViewBuilder private var badge: some View {
        if wallet.isEnabled {
            RaveTokenBalancePill(tokens: wallet.balance) { withAnimation { selectedTab = .tokens } }
        }
    }

    private var picker: some View {
        let counts: [VaultTab: Int] = [.holding: vault.count, .passes: vault.tickets.count, .orders: vault.orders.count]
        let tabs = visibleTabs
        return VaultSegmentedPicker(
            options: tabs.map(\.rawValue),
            selected: tabs.firstIndex(of: shownTab) ?? 0,
            badges: tabs.map { tab in counts[tab].flatMap { $0 > 0 ? String($0) : nil } }
        ) { selectedTab = tabs[$0] }
    }

    // MARK: - Sections

    private enum SectionState { case content, loading, error, empty }

    private func sectionState(isEmpty: Bool, isCurrent: Bool) -> SectionState {
        if !isEmpty { return .content }
        if vault.isLoading { return .loading }
        if !isCurrent || vault.loadError != nil { return .error }
        return .empty
    }

    @ViewBuilder
    private var content: some View {
        switch shownTab {
        case .holding:
            switch sectionState(isEmpty: vault.items.isEmpty, isCurrent: true) {
            case .loading: skeletons(124)
            case .error:
                RvErrorState(message: "We couldn't load your Vault. Check your connection and try again.") { reload() }
            case .empty:
                RvEmptyState(symbol: "bag", title: "Nothing in your vault yet",
                             message: "Pieces you add from the store land here, ready for checkout.")
            case .content: holdingContent
            }
        case .passes:
            switch sectionState(isEmpty: vault.tickets.isEmpty, isCurrent: vault.ticketsAreCurrent) {
            case .loading: skeletons(200)
            case .error:
                RvErrorState(message: "We couldn't load your passes. Check your connection and try again.") { reload() }
            case .empty:
                RvEmptyState(symbol: "ticket", title: "No passes yet",
                             message: "Book a party and your entry pass shows up here with its QR code.")
            case .content:
                if vault.isShowingSavedTickets && !vault.isLoading {
                    RvBanner(message: "Showing saved bookings. Refreshing when connected.", actionTitle: "RETRY") { reload() }
                }
                ForEach(vault.tickets) { ticket in
                    PassStub(ticket: ticket, onShowQr: { qrTicket = ticket },
                             kicks: wallet.kicks(for: ticket.event.id),
                             onPayKicks: { showPayKicks = true }, onLoadKicks: { showLoadKicks = true })
                }
            }
        case .orders:
            switch sectionState(isEmpty: vault.orders.isEmpty, isCurrent: vault.ordersAreCurrent) {
            case .loading: skeletons(180)
            case .error:
                RvErrorState(message: "We couldn't load your orders. Check your connection and try again.") { reload() }
            case .empty:
                RvEmptyState(symbol: "shippingbox", title: "No orders yet",
                             message: "Orders you place show up here with their status and delivery address.")
            case .content:
                if vault.isShowingSavedOrders && !vault.isLoading {
                    RvBanner(message: "Showing saved orders. Refreshing when connected.", actionTitle: "RETRY") { reload() }
                }
                ForEach(vault.orders) { OrderCard(order: $0) }
            }
        case .tokens:
            WalletVaultSection()
        }
    }

    private func skeletons(_ height: CGFloat) -> some View {
        ForEach(0..<3, id: \.self) { _ in RvSkeleton(radius: RvRadius.m).frame(height: height) }
    }

    @ViewBuilder
    private var holdingContent: some View {
        ForEach(vault.items) { item in
            VaultItemCard(
                item: item,
                enabled: !vault.isBusy,
                onIncrement: { updateCart { try await vault.increment(item) } },
                onDecrement: { updateCart { try await vault.decrement(item) } },
                onRemove: { pendingRemoval = item }
            )
        }
        SummaryCard(total: vault.goodsTotal, count: vault.count, enabled: !vault.isBusy) {
            checkout = VaultCheckout(items: vault.items)
        }
    }

    private func reload() { Task { await vault.load() } }

    private func updateCart(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { errorMessage = error.localizedDescription }
        }
    }
}

// MARK: - Holding

private struct SummaryCard: View {
    let total: Int
    let count: Int
    let enabled: Bool
    let onCheckout: () -> Void

    var body: some View {
        RvCard(radius: 28, glass: true) {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                HStack {
                    Eyebrow("Items")
                    Spacer()
                    Text(String(format: "%02d", count)).rvStyle(RvType.mono).foregroundStyle(Rv.text)
                }
                RvDivider()
                HStack {
                    Eyebrow("Total", color: Rv.text)
                    Spacer()
                    PriceText(amount: total, style: RvTextStyle(font: RvType.price.font, size: 22, lineHeight: 26, tracking: 0))
                }
                .accessibilityElement(children: .combine)
                Text("Delivery details are confirmed at checkout.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                RvButton("CHECKOUT", enabled: enabled, action: onCheckout).padding(.top, RvSpace.xs)
            }
        }
    }
}

private struct VaultItemCard: View {
    let item: VaultItem
    let enabled: Bool
    let onIncrement: () -> Void
    let onDecrement: () -> Void
    let onRemove: () -> Void

    var body: some View {
        let name = item.product.name
        RvCard(padding: RvSpace.m) {
            HStack(alignment: .top, spacing: RvSpace.m) {
                VaultImage(name: item.product.imageName)
                    .frame(width: 84, height: 105)
                    .clipShape(RoundedRectangle(cornerRadius: RvRadius.s))
                VStack(alignment: .leading, spacing: RvSpace.xs) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: RvSpace.xs) {
                            Text(name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(2)
                            if let size = item.size {
                                Text("SIZE \(size)").rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
                            }
                        }
                        .padding(.top, RvSpace.xs)
                        Spacer(minLength: 0)
                        CircleIconButton("trash", label: "Remove \(name) from Vault", size: 36, iconSize: 16,
                                         tint: Rv.textMuted, action: onRemove)
                            .disabled(!enabled)
                    }
                    Spacer(minLength: 0)
                    HStack {
                        stepper(name)
                        Spacer()
                        PriceText(amount: item.total)
                    }
                }
            }
        }
        .opacity(enabled ? 1 : 0.7)
    }

    private func stepper(_ name: String) -> some View {
        HStack(spacing: 0) {
            CircleIconButton("minus", label: "Decrease quantity of \(name)", size: 32, iconSize: 14,
                             background: Rv.surface0, action: onDecrement)
                .disabled(!enabled || item.quantity <= 1).opacity(item.quantity <= 1 ? 0.4 : 1)
            Text("\(item.quantity)").rvStyle(RvType.mono).foregroundStyle(Rv.text)
                .frame(minWidth: 24)
                .accessibilityLabel("Quantity \(item.quantity)")
            CircleIconButton("plus", label: "Increase quantity of \(name)", size: 32, iconSize: 14,
                             background: Rv.surface0, action: onIncrement)
                .disabled(!enabled || item.quantity >= 99)
        }
        .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
    }
}

// MARK: - Orders

private struct OrderCard: View {
    let order: Order

    var body: some View {
        let pending = order.paymentStatus == "pending"
        RvCard {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: RvSpace.xxs) {
                        Eyebrow("Order · " + String(order.id.suffix(8)).uppercased(), color: Rv.text)
                        Text(VaultFmt.dateTime(order.placedAt)).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                    }
                    Spacer(minLength: RvSpace.s)
                    RvChip(order.statusLabel, background: pending ? Rv.overlay : Rv.redTint,
                           color: pending ? Rv.warning : Rv.text)
                }
                ForEach(order.items) { item in
                    HStack(spacing: RvSpace.m) {
                        VaultImage(name: item.product.imageName)
                            .frame(width: 48, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: RvRadius.s))
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Text(item.product.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                            Text([item.size.map { "SIZE \($0)" }, "QTY \(item.quantity)"].compactMap { $0 }.joined(separator: " · "))
                                .rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
                        }
                        Spacer(minLength: 0)
                        PriceText(amount: item.total)
                    }
                    .frame(minHeight: 56)
                    .accessibilityElement(children: .combine)
                }
                RvDivider()
                HStack {
                    Eyebrow("Total", color: Rv.text)
                    Spacer()
                    PriceText(amount: order.total)
                }
                .accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text("\(order.address.name) · \(order.address.oneLine)").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    Text((order.paymentMethod == "tokens" ? "Paid with Rave Tokens" : "\(order.paymentLabel) preference").uppercased())
                        .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                }
            }
        }
    }
}

// MARK: - Passes

private extension Ticket {
    var entriesLabel: String { quantity == 1 ? "1 entry" : "\(quantity) entries" }
    /// Why the QR can't be used at the door yet, or nil when it's valid.
    var entryNote: String? {
        if isActive { return nil }
        if paymentStatus == "pending" { return "PAYMENT PENDING — not valid for entry yet" }
        if status == "Used" { return "CHECKED IN — this pass has been used at the door" }
        return "\(statusLabel.uppercased()) — not valid for entry"
    }
}

private struct PassStub: View {
    let ticket: Ticket
    let onShowQr: () -> Void
    /// Null unless the wallet is visible and this pass's event is an open wallet event.
    var kicks: EventKicks? = nil
    var onPayKicks: () -> Void = {}
    var onLoadKicks: () -> Void = {}

    var body: some View {
        let event = ticket.event
        TicketStub(accent: ticket.isActive ? Rv.red : Rv.borderStrong) {
            HStack {
                VaultDateReadout(date: event.date)
                Spacer(minLength: RvSpace.s)
                RvChip(ticket.statusLabel, background: ticket.isActive ? Rv.redTint : Rv.overlay,
                       color: ticket.isActive ? Rv.text : Rv.warning)
            }
            Spacer().frame(height: RvSpace.m)
            Text(event.name.uppercased()).rvStyle(RvType.displayM).foregroundStyle(Rv.text).lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Spacer().frame(height: RvSpace.xs)
            Text("\(event.venue), \(event.city)").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
            Spacer().frame(height: RvSpace.s)
            Text("\(ticket.tier.name) · \(ticket.entriesLabel) · \(VaultFmt.time(event.date))".uppercased())
                .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
        } bottom: {
            HStack {
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Eyebrow(ticket.code != nil ? "Code" : "Booking ref")
                    Text(ticket.code ?? String(ticket.id.suffix(8)).uppercased())
                        .rvStyle(RvType.mono).foregroundStyle(Rv.text).lineLimit(1).textSelection(.enabled)
                }
                Spacer(minLength: RvSpace.s)
                RvButton("SHOW QR", variant: ticket.isActive ? .primary : .secondary, symbol: "qrcode",
                         height: RvSpace.touch, action: onShowQr)
                    .frame(width: 132)
            }
            if let note = ticket.entryNote {
                Text(note).rvStyle(RvType.monoS).foregroundStyle(Rv.warning).padding(.top, RvSpace.s)
            }
            if ticket.grantsEventChat {
                NavigationLink { EventChatView(event: ticket.event) } label: {
                    Text("OPEN EVENT GROUP →").rvStyle(RvType.label).foregroundStyle(Rv.redText)
                        .frame(minHeight: RvSpace.touch).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, RvSpace.xxs)
            } else if ticket.paymentStatus == "pending" {
                Text("Event group opens after payment confirmation.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    .padding(.top, RvSpace.xxs)
            }
            if let kicks {
                RvDivider().padding(.vertical, RvSpace.m)
                PassTokensRow(kicks: kicks, onPay: onPayKicks, onLoad: onLoadKicks)
            }
        }
    }
}

private struct TicketQrSheet: View {
    let ticket: Ticket

    var body: some View {
        let note = ticket.entryNote
        ScrollView {
            VStack(spacing: RvSpace.m) {
                Eyebrow("// Entry pass", color: Rv.red)
                Text(ticket.event.name.uppercased()).rvStyle(RvType.displayM).foregroundStyle(Rv.text)
                    .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                Text(ticket.admitsLabel).rvStyle(RvType.displayS).foregroundStyle(Rv.red).multilineTextAlignment(.center)
                Text(ticket.tier.name.uppercased()).rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
                ZStack {
                    VaultQrImage(content: ticket.code ?? ticket.id,
                                 label: note == nil ? "Entry QR code for \(ticket.event.name)" : "Entry QR code, not valid yet")
                        .opacity(note == nil ? 1 : 0.25)
                    if note != nil {
                        Image(systemName: "hourglass").font(.system(size: 36, weight: .semibold)).foregroundStyle(Rv.warning)
                    }
                }
                .padding(.vertical, RvSpace.s)
                if let note {
                    Text(note).rvStyle(RvType.eyebrow).foregroundStyle(Rv.warning).multilineTextAlignment(.center)
                }
                Text(ticket.code ?? ticket.id).rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
                    .multilineTextAlignment(.center).textSelection(.enabled)
                Text(Fmt.dateBadge(ticket.event.date)).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, RvSpace.gutter)
            .padding(.top, RvSpace.xxl)
            .padding(.bottom, RvSpace.xl)
        }
    }
}
