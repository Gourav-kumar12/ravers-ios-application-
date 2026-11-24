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
    @State private var confirmSwitch = false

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
                    if let error = store.error { RvBanner(message: error) }
                }
                .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.l)
            }
            .refreshable { await store.loadAssignments() }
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
                RvButton("Use this phone here", variant: .secondary, loading: store.busy, height: 48) {
                    Task { await store.register(eid: a.eid, vendorID: v) }
                }
            } else if vendors.isEmpty {
                Text("No active bars or stalls for this event yet.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
            ForEach(vendors, id: \.id) { v in
                RvButton(v.name, variant: .secondary, loading: store.busy, height: 48) {
                    Task { await store.register(eid: a.eid, vendorID: v.id) }
                }
                .padding(.top, RvSpace.s)
            }
        }
    }

    // MARK: - Till

    private var till: some View {
        VStack(spacing: 0) {
            RvTopBar(store.sync?.till.vendor_name ?? "Staff till", onBack: { dismiss() }) {
                CircleIconButton("clock", label: "Recent payments") { showPayments = true }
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
        .orgConfirmDialog(confirmSwitch, title: "Switch till?",
                          message: "This phone stops taking payments for \(store.sync?.till.vendor_name ?? "this till"). You can set it up again any time.",
                          confirmTitle: "SWITCH",
                          onConfirm: { confirmSwitch = false; cart = [:]; customText = ""; store.reset() },
                          onDismiss: { confirmSwitch = false })
        .onChange(of: store.state) { _, s in
            switch s {
            case .approved: UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .declined: UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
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
                        cart[item.id] = q - 1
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
            cart[item.id] = min(20, q + 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name), \(Fmt.rupees(item.price)), \(q) in order")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { cart[item.id] = min(20, q + 1) }
    }

    private func orderBar(open: Bool) -> some View {
        VStack(spacing: RvSpace.m) {
            HStack {
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Eyebrow("Order total")
                    Text(Fmt.rupees(total)).rvStyle(RvType.displayM).foregroundStyle(Rv.text)
                }
                Spacer()
                if total > 0 { TextAction("CLEAR", color: Rv.textMuted) { cart = [:]; customText = "" } }
            }
            RvButton("SCAN TO CHARGE \(Fmt.rupees(total))", enabled: total > 0 && open, symbol: "qrcode") { charging = true }
        }
        .padding(RvSpace.gutter)
        .background(Rv.surface.ignoresSafeArea(edges: .bottom))
    }

    // MARK: - Charge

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
                    CircleIconButton("xmark", label: "Close scanner", background: .black.opacity(0.45)) { charging = false }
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
            case .approved(let m):
                result(ok: true, message: m, detail: nil)
            case .declined(let m):
                result(ok: false, message: m, detail: "Payment not taken")
            case .unknown(let m):
                result(ok: false, message: m, detail: "Not confirmed. Check recent payments before charging again.", unknown: true)
            }
        }
    }

    private func result(ok: Bool, message: String, detail: String?, unknown: Bool = false) -> some View {
        let tint = ok ? Rv.success : (unknown ? Rv.warning : Rv.red)
        return VStack(spacing: RvSpace.l) {
            Spacer()
            Image(systemName: ok ? "checkmark" : (unknown ? "exclamationmark.triangle" : "xmark"))
                .font(.system(size: 48, weight: .bold)).foregroundStyle(tint)
                .frame(width: 120, height: 120)
                .background(Circle().fill(tint.opacity(0.14))).overlay(Circle().stroke(tint.opacity(0.6), lineWidth: 2))
            if ok {
                Text(Fmt.rupees(total)).rvStyle(RvType.displayXL).foregroundStyle(Rv.text)
                Text(message.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.success).multilineTextAlignment(.center)
            } else {
                Text(message).rvStyle(RvType.displayS).foregroundStyle(Rv.text).multilineTextAlignment(.center)
            }
            if let detail { Text(detail).rvStyle(RvType.mono).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center) }
            Spacer()
            if unknown {
                RvButton("RETRY", symbol: "arrow.clockwise") { store.state = .idle }
            } else if !ok {
                RvButton("SCAN AGAIN", variant: .secondary) { store.newSale() }
            }
            RvButton(ok ? "NEXT ORDER" : "BACK TO ORDER", variant: ok ? .primary : .ghost) {
                if ok { cart = [:]; customText = "" }
                store.newSale()
                charging = false
            }
        }
        .padding(RvSpace.gutter)
    }
}

// MARK: - Recent payments + refunds

private struct PaymentsScreen: View {
    let store: TillStore
    @Environment(\.dismiss) private var dismiss
    @State private var refunding: TillPayment?

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Recent payments", onBack: { dismiss() })
            if store.payments.isEmpty {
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
                .refreshable { await store.refresh() }
            }
        }
        .background(Rv.background.ignoresSafeArea())
        .sheet(item: $refunding) { p in RefundSheet(store: store, payment: p) }
    }

    private func row(_ p: TillPayment) -> some View {
        let reversed = p.status == "reversed"
        let time = PartyRow.date(p.accepted_at)?.formatted(date: .omitted, time: .shortened)
        return HStack {
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                Text(Fmt.rupees(p.amount)).rvStyle(RvType.price).foregroundStyle(reversed ? Rv.textDim : Rv.text)
                Text([time, reversed ? "Refunded" : nil].compactMap { $0 }.joined(separator: " · "))
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if store.isSupervisor && p.status == "posted" { TextAction("REFUND") { refunding = p } }
        }
        .padding(.vertical, RvSpace.m)
    }
}

private struct RefundSheet: View {
    let store: TillStore
    let payment: TillPayment
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var reason = ""
    @State private var message: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.l) {
            Text("Refund \(Fmt.rupees(payment.amount))").rvStyle(RvType.titleL).foregroundStyle(Rv.text)
            Text("The tokens go back to the payer's wallet. A supervisor PIN is needed.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow("Supervisor PIN")
                SecureField("", text: $pin, prompt: Text("••••").foregroundStyle(Rv.textDim))
                    .keyboardType(.numberPad).rvStyle(RvType.body).foregroundStyle(Rv.text)
                    .padding(.horizontal, RvSpace.l).frame(minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
                    .accessibilityLabel("Supervisor PIN")
            }
            OrgField(label: "Reason", text: $reason, placeholder: "Wrong order", capitalization: .sentences)
            if let message { Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
            Spacer(minLength: 0)
            RvButton("REFUND", variant: .destructive, enabled: pin.count >= 4 && !reason.trimmingCharacters(in: .whitespaces).isEmpty,
                     loading: working, height: 48) {
                Task {
                    working = true
                    message = await store.refund(paymentID: payment.payment_id, pin: pin, reason: reason)
                    working = false
                    if message == nil { dismiss() }
                }
            }
            RvButton("Cancel", variant: .ghost, enabled: !working, height: 48) { dismiss() }
        }
        .padding(RvSpace.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Rv.surface2.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(working)
    }
}
