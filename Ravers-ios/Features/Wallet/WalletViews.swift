import SwiftUI
import UIKit

/// Rave Tokens home: balance, Pay and Load, and history. Same server and rules as Android's wallet.
struct WalletView: View {
    @Environment(WalletStore.self) private var wallet
    @State private var showPay = false
    @State private var showLoad = false

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static func date(_ s: String) -> Date? {
        iso.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RAVE TOKENS").font(.rvMono(12)).foregroundStyle(Color.rvTextMuted)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(wallet.balance.formatted()).font(.rvDisplay(52)).foregroundStyle(Color.rvText)
                            .contentTransition(.numericText())
                        Text("tokens").font(.rvBody(17)).foregroundStyle(Color.rvTextMuted)
                    }
                    Text("1 token = ₹1").font(.rvBody(13)).foregroundStyle(Color.rvTextDim)
                    if let exp = wallet.snapshot?.next_expiry, let d = Self.date(exp.expires_at) {
                        Text("\(exp.amount) tokens expire \(d.formatted(date: .abbreviated, time: .omitted))")
                            .font(.rvBody(13)).foregroundStyle(Color.rvWarning)
                    }
                    if wallet.isFrozen {
                        Label("This wallet is frozen. Contact support.", systemImage: "snowflake")
                            .font(.rvBody(14)).foregroundStyle(Color.rvRedText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28))

                GlassEffectContainer {
                    HStack(spacing: 12) {
                        Button { showPay = true } label: {
                            Label("Pay", systemImage: "qrcode").font(.brand(size: 17, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .foregroundStyle(.white)
                                .background(Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.16, blue: 0.24), .rvRedDeep],
                                                                          startPoint: .top, endPoint: .bottom)))
                        }
                        .disabled(wallet.balance < 1 || wallet.isFrozen)
                        Button { showLoad = true } label: {
                            Label("Load", systemImage: "plus").font(.brand(size: 17, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .glassEffect(.regular.interactive(), in: Capsule())
                        }
                        .disabled(wallet.isFrozen)
                    }
                    .buttonStyle(.plain)
                }

                if let error = wallet.error {
                    Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                }

                Text("HISTORY").font(.rvMono(12)).foregroundStyle(Color.rvTextMuted).padding(.top, 8)
                if wallet.history.isEmpty {
                    Text("No activity yet. Load tokens, then pay at the bar with your QR.")
                        .font(.rvBody(15)).foregroundStyle(Color.rvTextMuted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(wallet.history) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(label(item)).font(.brand(.headline)).foregroundStyle(Color.rvText)
                                    if let d = Self.date(item.at) {
                                        Text(d.formatted(date: .abbreviated, time: .shortened)).font(.brand(.footnote))
                                            .foregroundStyle(Color.rvTextMuted)
                                    }
                                }
                                Spacer()
                                Text((item.amount > 0 ? "+" : "") + item.amount.formatted())
                                    .font(.brand(size: 17, weight: .bold, design: .monospaced))
                                    .foregroundStyle(item.amount > 0 ? Color.rvSuccess : Color.rvText)
                            }
                            .padding(.vertical, 12)
                            Divider().overlay(Color.rvBorder)
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
        .background(Color.rvBackground.ignoresSafeArea())
        .navigationTitle("Rave Tokens")
        .refreshable { await wallet.refresh() }
        .task { await wallet.refresh() }
        .sheet(isPresented: $showPay) { PayFlowView() }
        .sheet(isPresented: $showLoad) { LoadTokensView() }
    }

    private func label(_ item: WalletSnapshot.HistoryItem) -> String {
        if let l = item.label, !l.isEmpty { return l }
        if let v = item.vendor_name, !v.isEmpty { return v }
        return switch item.type {
        case "topup": "Loaded tokens"
        case "payment": "Paid at the bar"
        case "admin_receipt": "Paid RAVERS.IN"
        case "refund": "Refund"
        case "purchase", "order", "ticket": "Paid with tokens"
        case "expiry": "Tokens expired"
        default: item.type.capitalized
        }
    }
}

/// Pay: choose an amount, confirm with Face ID / passcode, then show the QR until it's charged.
struct PayFlowView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = ""
    @State private var qr: PaymentQR?
    @State private var working = false
    @State private var message: String?
    @State private var charged: WalletSnapshot.HistoryItem?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let qr {
                    if let charged {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 72)).foregroundStyle(Color.rvSuccess)
                        Text("Paid \(abs(charged.amount)) tokens").font(.rvDisplay(28)).foregroundStyle(Color.rvText)
                        Button("Done") { dismiss() }.font(.brand(size: 17, weight: .bold))
                            .frame(maxWidth: .infinity, minHeight: 52).glassEffect(.regular.interactive(), in: Capsule())
                    } else {
                        Text("Show this to the bar or a party admin").font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
                        if let image = TokenQRCode.image(qr.qr) {
                            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                                .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 24))
                                .frame(maxWidth: 320)
                                .accessibilityLabel("Payment QR for \(qr.amount) tokens")
                        }
                        Text("\(qr.amount) tokens").font(.rvDisplay(32)).foregroundStyle(Color.rvText)
                        Text("They enter the same amount, then scan. Make a new QR if this one expires.")
                            .font(.rvBody(14)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center)
                        ProgressView().tint(.rvRed)
                    }
                } else {
                    Text("How many tokens?").font(.rvDisplay(28)).foregroundStyle(Color.rvText)
                    TextField("0", text: $amountText)
                        .keyboardType(.numberPad).multilineTextAlignment(.center)
                        .font(.rvDisplay(56)).foregroundStyle(Color.rvText)
                        .onChange(of: amountText) { _, v in
                            let d = String(v.filter(\.isNumber).prefix(6)); if d != v { amountText = d }
                        }
                        .accessibilityLabel("Amount in tokens")
                    Text("Balance: \(wallet.balance.formatted()) tokens").font(.rvBody(14)).foregroundStyle(Color.rvTextMuted)
                    if let message { Text(message).font(.rvBody(14)).foregroundStyle(Color.rvRedText).multilineTextAlignment(.center) }
                    PrimaryButton(title: working ? "CONFIRMING…" : "MAKE PAYMENT QR") { Task { await sign() } }
                        .disabled(working || (Int(amountText) ?? 0) < 1)
                        .opacity((Int(amountText) ?? 0) < 1 ? 0.5 : 1)
                }
                Spacer()
            }
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.rvBackground)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task(id: qr?.id) { await watch() }
            .onChange(of: qr != nil && charged == nil) { _, showing in
                UIApplication.shared.isIdleTimerDisabled = showing
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    private func sign() async {
        working = true
        message = nil
        defer { working = false }
        do {
            qr = try await wallet.makePaymentQR(amount: Int(amountText) ?? 0)
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Couldn't make the QR. Try again."
        }
    }

    /// Polls the wallet until this QR (kid, ctr) shows up as a charge.
    private func watch() async {
        guard let qr else { return }
        while !Task.isCancelled && charged == nil {
            try? await Task.sleep(for: .seconds(3))
            if let c = await wallet.charge(for: qr) {
                charged = c
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }
}

/// Load tokens through Cashfree (₹100–₹10,000, 1 token = ₹1).
struct LoadTokensView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @State private var amount = 500
    @State private var custom = ""
    @State private var phone = ""
    @State private var working = false
    @State private var message: String?

    private var value: Int { Int(custom) ?? amount }

    var body: some View {
        NavigationStack {
            Form {
                Section("Amount") {
                    Picker("Amount", selection: $amount) {
                        ForEach([100, 500, 1000, 2000], id: \.self) { Text("₹\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Or another amount (₹100–₹10,000)", text: $custom).keyboardType(.numberPad)
                }
                Section {
                    TextField("Phone (10 digits)", text: $phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                } header: { Text("Phone") } footer: { Text("Cashfree needs a phone number for the payment receipt.") }
                Section {
                    Text("You'll get \(value.formatted()) tokens. Tokens can't be cashed out and expire 12 months after your last load.")
                        .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                }
                if let message { Section { Text(message).foregroundStyle(Color.rvRedText) } }
            }
            .scrollContentBackground(.hidden)
            .background(Color.rvBackground)
            .navigationTitle("Load tokens")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Pay ₹\(value)") {
                            Task {
                                working = true
                                let digits = phone.filter(\.isNumber)
                                message = await wallet.load(amount: value, phone: digits.isEmpty ? nil : String(digits.suffix(10)))
                                working = false
                                if message == nil { dismiss() }
                            }
                        }
                        .disabled(!(100...10_000).contains(value))
                    }
                }
            }
            .interactiveDismissDisabled(working)
        }
    }
}

/// Party admins: enter the amount, scan the payer's QR, take the tokens (`/wallet/admin/receive`).
struct TakePaymentView: View {
    let eid: Int
    let partyName: String
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = ""
    @State private var scanning = false
    @State private var working = false
    @State private var result: (ok: Bool, message: String)?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text(partyName).font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
                if let result {
                    Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.system(size: 72)).foregroundStyle(result.ok ? Color.rvSuccess : Color.rvRed)
                    Text(result.message).font(.rvBody(18)).foregroundStyle(Color.rvText).multilineTextAlignment(.center)
                    PrimaryButton(title: "NEXT PAYMENT") { self.result = nil; amountText = "" }
                } else if scanning {
                    TokenScannerCamera(onScan: { code in
                        guard code.hasPrefix(QrPayload.prefix) else { return false }
                        scanning = false
                        Task {
                            working = true
                            result = await wallet.receive(qr: code, amount: Int(amountText) ?? 0, eid: eid)
                            working = false
                        }
                        return true
                    }, onError: { _ in })
                    .frame(maxWidth: 340).frame(height: 340)
                    .clipShape(RoundedRectangle(cornerRadius: 24))
                    .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.rvRed, lineWidth: 2))
                    .accessibilityLabel("QR code camera scanner")
                    Text("Scan the payer's QR for \(amountText) tokens").font(.rvBody(15)).foregroundStyle(Color.rvTextMuted)
                } else if working {
                    ProgressView("Taking payment…").tint(.rvRed)
                } else {
                    Text("Amount").font(.rvDisplay(24)).foregroundStyle(Color.rvText)
                    TextField("0", text: $amountText)
                        .keyboardType(.numberPad).multilineTextAlignment(.center)
                        .font(.rvDisplay(56)).foregroundStyle(Color.rvText)
                        .onChange(of: amountText) { _, v in
                            let d = String(v.filter(\.isNumber).prefix(6)); if d != v { amountText = d }
                        }
                        .accessibilityLabel("Amount in tokens")
                    Text("Ask the payer to make a QR for the same amount.").font(.rvBody(14)).foregroundStyle(Color.rvTextMuted)
                    PrimaryButton(title: "SCAN QR") { scanning = true }
                        .disabled((Int(amountText) ?? 0) < 1)
                        .opacity((Int(amountText) ?? 0) < 1 ? 0.5 : 1)
                }
                Spacer()
            }
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.rvBackground)
            .navigationTitle("Take payment").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) } }
        }
    }
}
