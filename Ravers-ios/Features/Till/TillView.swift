import SwiftUI
import UIKit

/// The staff till: pick your bar, build the order from the menu (or type an amount), scan the payer's QR.
struct TillView: View {
    @State private var store = TillStore()
    @State private var cart: [String: Int] = [:]
    @State private var customText = ""
    @State private var scanning = false
    @State private var refunding: TillPayment?

    private var menu: [TillSync.Item] { store.sync?.menu ?? [] }
    private var total: Int {
        if let custom = Int(customText), custom > 0 { return custom }
        return menu.reduce(0) { $0 + $1.price * (cart[$1.id] ?? 0) }
    }

    var body: some View {
        Group {
            if store.isRegistered {
                till
            } else {
                setup
            }
        }
        .background(Color.rvBackground.ignoresSafeArea())
        .navigationTitle(store.sync.map { $0.till.vendor_name ?? "Till" } ?? "Till")
        .task {
            await store.loadAssignments()
            await store.refresh()
        }
        .refreshable { await store.refresh() }
        .sheet(item: $refunding) { p in RefundSheet(store: store, payment: p) }
    }

    // MARK: - Setup

    private var setup: some View {
        List {
            Section {
                Text("Set up this phone as a till for your bar. It stays set up until you reset it.")
                    .font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
            }
            if store.assignments.isEmpty {
                Section { Text("You're not staff at any party yet. Ask your organizer to add you.").foregroundStyle(Color.rvTextMuted) }
            }
            ForEach(store.assignments.filter(\.isOpen)) { a in
                Section(a.title) {
                    let vendors = a.vendors ?? []
                    if vendors.isEmpty, let v = a.vendor_id {
                        Button("Use this phone here") { Task { await store.register(eid: a.eid, vendorID: v) } }
                    }
                    ForEach(vendors, id: \.id) { v in
                        Button("Till for \(v.name)") { Task { await store.register(eid: a.eid, vendorID: v.id) } }
                    }
                }
            }
            if let error = store.error { Section { Text(error).foregroundStyle(Color.rvRedText) } }
        }
        .scrollContentBackground(.hidden)
        .disabled(store.busy)
        .overlay { if store.busy { ProgressView().tint(.rvRed) } }
    }

    // MARK: - Till

    private var till: some View {
        List {
            if let s = store.sync {
                Section {
                    Text("\(s.event.name) · \(s.role.capitalized)").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                }
            }
            switch store.state {
            case .idle:
                Section("Order") {
                    ForEach(menu) { item in
                        HStack {
                            Text(item.name).font(.brand(.body))
                            Spacer()
                            Text("\(item.price)").font(.brand(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(Color.rvTextMuted)
                            Stepper("", value: Binding(get: { cart[item.id] ?? 0 }, set: { cart[item.id] = $0 }), in: 0...20)
                                .labelsHidden()
                                .accessibilityLabel("\(item.name) quantity")
                            Text("\(cart[item.id] ?? 0)").font(.brand(size: 15, weight: .bold, design: .monospaced)).frame(width: 24)
                        }
                    }
                    TextField(menu.isEmpty ? "Amount in tokens" : "Or type an amount", text: $customText).keyboardType(.numberPad)
                }
                Section {
                    Button {
                        scanning = true
                    } label: {
                        Text("Charge \(total) tokens").font(.brand(size: 17, weight: .bold))
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .disabled(total < 1 || store.sync?.event.status != "open")
                }
            case .processing:
                Section { HStack { ProgressView(); Text("Taking payment…") } }
            case .approved(let m):
                resultSection(icon: "checkmark.circle.fill", color: .rvSuccess, text: m, button: "Next order") {
                    cart = [:]; customText = ""; store.newSale()
                }
            case .declined(let m):
                resultSection(icon: "xmark.octagon.fill", color: .rvRed, text: m, button: "Back to order") { store.newSale() }
            case .unknown(let m):
                resultSection(icon: "wifi.exclamationmark", color: .rvWarning, text: m, button: "Scan again") { scanning = true }
            }
            if !store.payments.isEmpty {
                Section("Recent payments") {
                    ForEach(store.payments) { p in
                        HStack {
                            Text("\(p.amount) tokens").font(.brand(.headline))
                            Spacer()
                            Text(p.status == "reversed" ? "Refunded" : "Paid").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                        }
                        .swipeActions {
                            if store.isSupervisor && p.status == "posted" {
                                Button("Refund") { refunding = p }.tint(.rvRed)
                            }
                        }
                    }
                }
            }
            if let error = store.error { Section { Text(error).foregroundStyle(Color.rvRedText) } }
            Section {
                Button("Reset this till", role: .destructive) { store.reset() }
            } footer: { Text("Use this when moving the phone to another bar.") }
        }
        .scrollContentBackground(.hidden)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                VStack(spacing: 16) {
                    Text("Scan the payer's QR for \(total) tokens").font(.brand(.headline)).foregroundStyle(Color.rvText)
                    TokenScannerCamera(onScan: { code in
                        guard code.hasPrefix(QrPayload.prefix) else { return false }
                        scanning = false
                        Task { await store.redeem(qr: code, total: total) }
                        return true
                    }, onError: { _ in })
                    .frame(maxWidth: 340).frame(height: 340)
                    .clipShape(RoundedRectangle(cornerRadius: 24))
                    .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.rvRed, lineWidth: 2))
                    .accessibilityLabel("QR code camera scanner")
                    Spacer()
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.rvBackground)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { scanning = false } } }
            }
        }
        .onChange(of: store.state) { _, s in
            switch s {
            case .approved: UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .declined: UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
            }
        }
    }

    private func resultSection(icon: String, color: Color, text: String, button: String, action: @escaping () -> Void) -> some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 56)).foregroundStyle(color)
                Text(text).font(.brand(.title3)).multilineTextAlignment(.center)
                Button(button, action: action).font(.brand(.headline))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
        }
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
        NavigationStack {
            Form {
                Section { Text("Refund \(payment.amount) tokens to the payer's wallet.").foregroundStyle(Color.rvTextMuted) }
                SecureField("Supervisor PIN", text: $pin).keyboardType(.numberPad)
                TextField("Reason", text: $reason)
                if let message { Text(message).foregroundStyle(Color.rvRedText) }
            }
            .scrollContentBackground(.hidden)
            .background(Color.rvBackground)
            .navigationTitle("Refund").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Refund") {
                        Task {
                            working = true
                            message = await store.refund(paymentID: payment.payment_id, pin: pin, reason: reason)
                            working = false
                            if message == nil { dismiss() }
                        }
                    }
                    .disabled(working || pin.count < 4 || reason.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
