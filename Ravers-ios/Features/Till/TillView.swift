import SwiftUI
import UIKit

// The staff till, matching Android features/till/TillEntry.kt: set this phone up for a bar, build the order from
// the menu grid (or type an amount), scan the payer's QR, see ✓ / decline, and refund recent payments.

struct TillView: View {
    @State private var store = TillStore()
    @Environment(\.dismiss) private var dismiss
    @State private var cart: [String: Int] = [:]
    @State private var customText = ""
    @State private var charging = false
    @State private var showPayments = false
    @State private var showOrganizer = false
    @State private var confirmSwitch = false
    @State private var confirmAbandon = false
    @State private var notice: TillNotice?

    private var menu: [TillSync.Item] { store.sync?.menu ?? [] }
    private var total: Int {
        if let custom = Int(customText), custom > 0 { return custom }
        return menu.reduce(0) { $0 + $1.price * (cart[$1.id] ?? 0) }
    }

    var body: some View {
        Group {
            if store.isRegistered { till } else { setup }
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await store.loadAssignments()
            await store.refresh()
        }
        .tillNotice($notice)
    }

    // MARK: - Setup

    private var setup: some View {
        VStack(spacing: 0) {
            RvTopBar("Set up this till", onBack: { dismiss() })
            ScrollView {
                LazyVStack(alignment: .leading, spacing: RvSpace.l) {
                    Text("Pick the event and the bar or stall this phone takes payments for. The phone gets its own key so only it can charge as this till.")
                        .rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                    let open = store.assignments.filter(\.isOpen)
                    if open.isEmpty {
                        RvEmptyState(symbol: "calendar", title: "No open events", message: "You aren't staff at an open event right now.")
                    }
                    ForEach(open) { a in assignmentCard(a) }
                }
                .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.l)
            }
            .refreshable { await store.loadAssignments() }
        }
    }

    private func register(_ eid: Int, _ vendorID: String) {
        Task {
            if let message = await store.register(eid: eid, vendorID: vendorID) {
                notice = TillNotice(title: "Couldn't set up the till", message: message)
            }
        }
    }

    private func assignmentCard(_ a: StaffAssignment) -> some View {
        RvCard {
            HStack {
                Text(a.title.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RvChip(a.role.uppercased())
            }
            .padding(.bottom, RvSpace.m)
            let vendors = a.vendors ?? []
            if vendors.isEmpty, let v = a.vendor_id {
                RvButton("Use this phone here", variant: .secondary, loading: store.busy, height: 48) { register(a.eid, v) }
            } else if vendors.isEmpty {
                Text("No active bars or stalls for this event yet.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
            ForEach(vendors, id: \.id) { v in
                RvButton(v.name, variant: .secondary, loading: store.busy, height: 48) { register(a.eid, v.id) }
                    .padding(.top, RvSpace.s)
            }
        }
    }

    // MARK: - Till

    private var till: some View {
        VStack(spacing: 0) {
            RvTopBar(store.sync?.till.vendor_name ?? "Staff till", onBack: { dismiss() }) {
                HStack(spacing: RvSpace.s) {
                    CircleIconButton("clock", label: "Recent payments") { showPayments = true }
                    if store.isOrganizer { CircleIconButton("doc.text", label: "Organizer tools") { showOrganizer = true } }
                }
            }
            if let s = store.sync {
                HStack(spacing: RvSpace.s) {
                    Eyebrow(s.event.name).frame(maxWidth: .infinity, alignment: .leading)
                    RvChip(s.role.uppercased())
                    TextAction("SWITCH", color: Rv.textMuted) { confirmSwitch = true }
                }
                .padding(.horizontal, RvSpace.gutter)
                if s.event.status != "open" {
                    RvBanner(message: "This event is closed. The till can't take payments.").padding(RvSpace.gutter)
                }
                if let order = store.unresolvedOrder {
                    RvBanner(message: "Last payment of \(Fmt.rupees(order.total)) wasn't confirmed. Check before charging again.",
                             actionTitle: "Check", onAction: checkUnresolved)
                        .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.s)
                }
                menuGrid
                orderBar(open: s.event.status == "open")
            } else if let error = store.error {
                RvErrorState(message: error, title: "Till offline") { Task { await store.refresh() } }
                Spacer()
            } else {
                Spacer()
                RvLoader()
                Spacer()
            }
        }
        .fullScreenCover(isPresented: $charging) { chargeScreen }
        .fullScreenCover(isPresented: $showPayments) { PaymentsScreen(store: store) }
        .fullScreenCover(isPresented: $showOrganizer) { OrganizerToolsScreen(store: store) }
        .orgConfirmDialog(confirmSwitch, title: "Switch till?",
                          message: "This phone stops taking payments for \(store.sync?.till.vendor_name ?? "this till"). You can set it up again any time.",
                          confirmTitle: "Switch",
                          onConfirm: {
                              confirmSwitch = false
                              if store.unregister() {
                                  cart = [:]; customText = ""
                              } else {
                                  notice = TillNotice(title: "Can't switch yet", message: TillMessages.forCode(TillMessages.orderUnresolved))
                              }
                          },
                          onDismiss: { confirmSwitch = false })
        .orgConfirmDialog(confirmAbandon, title: "Payment not found",
                          message: "The server has no payment for that order. Only drop it if the customer confirms they weren't charged.",
                          confirmTitle: "Drop order",
                          onConfirm: { confirmAbandon = false; store.abandonUnresolvedOrder() },
                          onDismiss: { confirmAbandon = false })
        .onChange(of: store.state) { _, s in
            switch s {
            case .approved:
                // The order is paid: the next order starts empty.
                cart = [:]; customText = ""
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .declined, .failed: UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
            }
        }
    }

    private func checkUnresolved() {
        Task {
            switch await store.checkUnresolvedOrder() {
            case .paid(let p):
                notice = TillNotice(title: "Payment confirmed", message: "That order was paid (\(Fmt.rupees(p.amount))). Start the next order.")
            case .refunded:
                notice = TillNotice(title: "Payment refunded", message: "That order was paid and then refunded.")
            case .notFound: confirmAbandon = true
            case .nothingUnresolved: break
            case .failed(let m): notice = TillNotice(title: "Couldn't check", message: m)
            }
        }
    }

    private var menuGrid: some View {
        ScrollView {
            if menu.isEmpty {
                RvEmptyState(symbol: "doc.text", title: "No menu", message: "Ask the organizer to add items for this stall.")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: RvSpace.s)], spacing: RvSpace.s) {
                    ForEach(menu) { item in menuTile(item) }
                }
                .padding(RvSpace.gutter)
            }
            OrgField(label: menu.isEmpty ? "Amount" : "Or type an amount", text: $customText, placeholder: "0", keyboard: .numberPad,
                     hint: "Overrides the menu total")
                .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.l)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refresh() }
    }

    private func setQuantity(_ item: TillSync.Item, _ q: Int) {
        guard store.state != .processing else { return }
        cart[item.id] = min(99, max(0, q))
    }

    private func menuTile(_ item: TillSync.Item) -> some View {
        let q = cart[item.id] ?? 0
        return VStack(alignment: .leading, spacing: RvSpace.s) {
            Text(item.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(2)
            Spacer(minLength: 0)
            HStack(spacing: RvSpace.s) {
                Text(Fmt.rupees(item.price)).rvStyle(RvType.price).foregroundStyle(Rv.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if q > 0 {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        setQuantity(item, q - 1)
                    } label: {
                        Image(systemName: "minus").font(.system(size: 14, weight: .bold)).foregroundStyle(Rv.text)
                            .frame(width: 32, height: 32).background(Circle().fill(Rv.surface2))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(RvPressStyle(scale: 0.9))
                    .accessibilityLabel("Remove one \(item.name)")
                    Text("×\(q)").rvStyle(RvType.price).foregroundStyle(Rv.text)
                }
            }
        }
        .padding(RvSpace.m)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(q > 0 ? Rv.redTint : Rv.surface))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(q > 0 ? Rv.red : Rv.hairline))
        .contentShape(Rectangle())
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            setQuantity(item, q + 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name), \(Fmt.rupees(item.price)), \(q) in order")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { setQuantity(item, q + 1) }
    }

    private func orderBar(open: Bool) -> some View {
        VStack(spacing: RvSpace.m) {
            HStack {
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Eyebrow("Order total")
                    Text(Fmt.rupees(total)).rvStyle(RvType.displayM).foregroundStyle(Rv.text)
                }
                Spacer()
                if total > 0 && !store.hasUnresolvedOrder {
                    TextAction("CLEAR", color: Rv.textMuted) { if store.newOrder() { cart = [:]; customText = "" } }
                }
            }
            RvButton("SCAN TO CHARGE \(Fmt.rupees(total))", enabled: total > 0 && open, symbol: "qrcode") { charging = true }
        }
        .padding(RvSpace.gutter)
        .background(Rv.surface.ignoresSafeArea(edges: .bottom))
    }

    // MARK: - Charge

    private func closeCharge() {
        guard store.state != .processing else { return }
        store.dismissResult()
        charging = false
    }

    private var chargeScreen: some View {
        ZStack(alignment: .top) {
            Rv.background.ignoresSafeArea()
            switch store.state {
            case .idle:
                TokenScannerCamera(onScan: { code in
                    guard code.hasPrefix(QrPayload.prefix) else { return false }
                    Task { await store.redeem(qr: code, total: total) }
                    return true
                }, onError: { _ in })
                .ignoresSafeArea()
                .accessibilityLabel("QR code camera scanner")
                HStack {
                    CircleIconButton("xmark", label: "Close scanner", background: .black.opacity(0.45)) { closeCharge() }
                    Spacer()
                    Text("CHARGE \(Fmt.rupees(total))").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                }
                .padding(RvSpace.gutter)
            case .processing:
                VStack(spacing: RvSpace.l) {
                    RvLoader(barWidth: 5, height: 36)
                    Text("CHECKING PAYMENT…").rvStyle(RvType.eyebrow).foregroundStyle(Rv.text)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                result(store.state)
            }
        }
        .interactiveDismissDisabled(store.state == .processing)
    }

    private func result(_ state: TillStore.SaleState) -> some View {
        let approved: (amount: Int, balance: Int?)? = if case .approved(let a, let b, _) = state { (a, b) } else { nil }
        let ok = approved != nil
        let tint = ok ? Rv.success : Rv.red
        return VStack(spacing: RvSpace.l) {
            Spacer()
            Image(systemName: ok ? "checkmark" : "xmark")
                .font(.system(size: 48, weight: .bold)).foregroundStyle(tint)
                .frame(width: 120, height: 120)
                .background(Circle().fill(tint.opacity(0.14))).overlay(Circle().stroke(tint.opacity(0.6), lineWidth: 2))
            if let approved {
                Text(Fmt.rupees(approved.amount)).rvStyle(RvType.displayXL).foregroundStyle(Rv.text)
                Text(state.message.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.success).multilineTextAlignment(.center)
                if let balance = approved.balance {
                    Text("Customer's balance: \(Fmt.rupees(balance))").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
                }
            } else {
                Text(state.message).rvStyle(RvType.displayS).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                Text("Payment not taken").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
            }
            Spacer()
            if state.canRetry {
                RvButton("RETRY", symbol: "arrow.clockwise") { Task { await store.retry() } }
            }
            if !ok {
                RvButton("SCAN AGAIN", variant: .secondary) { store.dismissResult() }
            }
            RvButton(ok ? "NEXT ORDER" : "BACK TO ORDER", variant: ok ? .primary : .ghost) { closeCharge() }
        }
        .padding(RvSpace.gutter)
        .accessibilityElement(children: .contain)
    }
}

/// A titled one-button notice (Android RvAlert).
struct TillNotice: Identifiable {
    let title: String
    let message: String
    var id: String { title + message }
}

extension View {
    func tillNotice(_ notice: Binding<TillNotice?>) -> some View {
        alert(notice.wrappedValue?.title ?? "", isPresented: Binding(get: { notice.wrappedValue != nil },
                                                                     set: { if !$0 { notice.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(notice.wrappedValue?.message ?? "") }
    }
}

// MARK: - Recent payments + refunds

private struct PaymentsScreen: View {
    let store: TillStore
    @Environment(\.dismiss) private var dismiss
    @State private var refunding: TillPayment?
    @State private var blocking: String?
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Recent payments", onBack: { dismiss() })
            if !loaded && store.payments.isEmpty {
                Spacer()
                RvLoader()
                Spacer()
            } else if store.payments.isEmpty {
                RvEmptyState(symbol: "shippingbox", title: "No payments yet", message: "Payments taken on this till show here.")
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.payments) { p in
                            row(p)
                            RvDivider()
                        }
                    }
                    .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.s)
                }
                .refreshable { await store.loadPayments() }
            }
        }
        .background(Rv.background.ignoresSafeArea())
        .task { await store.loadPayments(); loaded = true }
        .fullScreenCover(item: $refunding) { p in RefundScreen(store: store, payment: p) }
        .freezeWalletDialog(store: store, walletID: $blocking)
    }

    private func row(_ p: TillPayment) -> some View {
        let reversed = p.status == "reversed"
        let time = PartyRow.date(p.accepted_at)?.formatted(date: .omitted, time: .shortened)
        return HStack(spacing: RvSpace.m) {
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                Text(Fmt.rupees(p.amount)).rvStyle(RvType.price).foregroundStyle(reversed ? Rv.textDim : Rv.text)
                Text([time, reversed ? "Refunded" : nil].compactMap { $0 }.joined(separator: " · "))
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if store.isOrganizer, let wid = p.wallet_id { TextAction("BLOCK", color: Rv.textMuted) { blocking = wid } }
            if store.isSupervisor && p.status == "posted" { TextAction("REFUND") { refunding = p } }
        }
        .padding(.vertical, RvSpace.m)
    }
}

private struct RefundScreen: View {
    let store: TillStore
    let payment: TillPayment
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Refund \(Fmt.rupees(payment.amount))", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.l) {
                    Text("The tokens go back to the customer's balance for this event. A supervisor must enter their PIN.")
                        .rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                    VStack(alignment: .leading, spacing: RvSpace.s) {
                        Eyebrow("Supervisor PIN")
                        SecureField("", text: $pin, prompt: Text("••••").foregroundStyle(Rv.textDim))
                            .keyboardType(.numberPad).rvStyle(RvType.body).foregroundStyle(Rv.text)
                            .padding(.horizontal, RvSpace.l).frame(minHeight: 52)
                            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
                            .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(message != nil ? Rv.red : Rv.border))
                            .accessibilityLabel("Supervisor PIN")
                            .onChange(of: pin) { _, v in
                                let digits = String(v.filter(\.isNumber).prefix(12))
                                if digits != v { pin = digits }
                                if !digits.isEmpty { message = nil }
                            }
                        if let message { Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
                    }
                    RvButton("REFUND \(Fmt.rupees(payment.amount))", variant: .destructive, enabled: pin.count >= 4, loading: store.busy) {
                        Task {
                            if let m = await store.refund(paymentID: payment.payment_id, pin: pin, reason: "refund at till") {
                                message = m
                                pin = ""
                            } else {
                                dismiss()
                            }
                        }
                    }
                }
                .padding(RvSpace.gutter)
            }
        }
        .background(Rv.background.ignoresSafeArea())
        .interactiveDismissDisabled(store.busy)
    }
}

/// "Block this wallet?" then the result (Android FreezeDialog).
private struct FreezeWalletDialog: ViewModifier {
    let store: TillStore
    @Binding var walletID: String?
    @State private var working = false
    @State private var result: TillNotice?

    func body(content: Content) -> some View {
        content
            .orgConfirmDialog(walletID != nil, title: "Block this wallet?",
                              message: "Every till declines it at once and its phone keys stop working. Use this for lost phones or fraud.",
                              confirmTitle: "Block wallet", loading: working,
                              onConfirm: {
                                  guard let wid = walletID, !working else { return }
                                  working = true
                                  Task {
                                      let m = await store.freeze(walletID: wid, reason: "blocked at till")
                                      working = false
                                      walletID = nil
                                      result = TillNotice(title: "Wallet", message: m ?? "Wallet blocked.")
                                  }
                              },
                              onDismiss: { if !working { walletID = nil } })
            .tillNotice($result)
    }
}

private extension View {
    func freezeWalletDialog(store: TillStore, walletID: Binding<String?>) -> some View {
        modifier(FreezeWalletDialog(store: store, walletID: walletID))
    }
}

// MARK: - Organizer tools

private struct OrganizerToolsScreen: View {
    let store: TillStore
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var confirmClose = false
    @State private var scanToBlock = false
    @State private var blockWallet: String?
    @State private var closing = false
    @State private var notice: TillNotice?

    private var eid: Int? { store.sync?.event.eid }

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Organizer", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.l) {
                    SectionHeader("Settlement · \(store.sync?.event.name ?? "")")
                    if let s = store.settlement, s.eid == eid {
                        RvCard {
                            VStack(spacing: 0) {
                                line("Collected", s.totals.gross)
                                line("Refunded", -s.totals.reversed)
                                line("Platform fee (\(feePercent(s.fee_bps)))", -s.totals.fee)
                                RvDivider().padding(.vertical, RvSpace.s)
                                line("Payable by RAVERS.IN", s.totals.payable, strong: true)
                                Text("\(s.totals.payments) payments · \(Fmt.rupees(s.forfeited_total)) expired unused")
                                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if let organizers = s.organizers, organizers.count > 1 {
                            ForEach(organizers) { o in
                                RvCard {
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(o.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                                        line("Payable", o.payable)
                                    }
                                }
                            }
                        }
                        Text("Payouts are sent by bank transfer 7 days after the event.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    } else if let error {
                        Text(error).rvStyle(RvType.body).foregroundStyle(Rv.warning)
                    } else {
                        RvLoader()
                    }
                    SectionHeader("Safety")
                    RvButton("BLOCK A WALLET (SCAN ITS CODE)", variant: .secondary, symbol: "lock.fill") { scanToBlock = true }
                    SectionHeader("End of event")
                    Text("Closing the event stops all payments. Tokens attendees didn't spend expire. You can close it once the event has ended.")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    RvButton("CLOSE EVENT", variant: .destructive, loading: closing) { confirmClose = true }
                }
                .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xl)
            }
        }
        .background(Rv.background.ignoresSafeArea())
        .task {
            guard let eid else { return }
            error = await store.loadSettlement(eid: eid)
        }
        .fullScreenCover(isPresented: $scanToBlock) {
            ZStack(alignment: .topLeading) {
                Rv.background.ignoresSafeArea()
                TokenScannerCamera(onScan: { code in
                    guard code.hasPrefix(QrPayload.prefix) else { return false }
                    if let wid = TillStore.walletID(fromQR: code) {
                        blockWallet = wid
                    } else {
                        notice = TillNotice(title: "Organizer", message: "Not a valid RAVERS code")
                    }
                    scanToBlock = false
                    return true
                }, onError: { _ in })
                .ignoresSafeArea()
                .accessibilityLabel("QR code camera scanner")
                CircleIconButton("xmark", label: "Close scanner", background: .black.opacity(0.45)) { scanToBlock = false }
                    .padding(RvSpace.gutter)
            }
        }
        .freezeWalletDialog(store: store, walletID: $blockWallet)
        .orgConfirmDialog(confirmClose, title: "Close the event?",
                          message: "No more payments can be taken and unspent tokens expire. This can't be undone.",
                          confirmTitle: "Close event",
                          onConfirm: {
                              confirmClose = false
                              guard let eid else { return }
                              closing = true
                              Task {
                                  let line = await store.closeEvent(eid: eid)
                                  closing = false
                                  notice = TillNotice(title: "Close event", message: line)
                                  await store.refresh()
                                  error = await store.loadSettlement(eid: eid)
                              }
                          },
                          onDismiss: { confirmClose = false })
        .tillNotice($notice)
    }

    private func feePercent(_ bps: Int) -> String {
        let v = Double(bps) / 100
        return v == v.rounded() ? "\(Int(v))%" : "\(v)%"
    }

    private func line(_ label: String, _ amount: Int, strong: Bool = false) -> some View {
        HStack {
            Text(label).rvStyle(strong ? RvType.titleS : RvType.body).foregroundStyle(Rv.text)
            Spacer(minLength: RvSpace.s)
            Text(Fmt.rupees(amount)).rvStyle(RvType.price).foregroundStyle(strong ? Rv.text : Rv.textMuted)
        }
        .padding(.vertical, RvSpace.xs)
        .accessibilityElement(children: .combine)
    }
}
