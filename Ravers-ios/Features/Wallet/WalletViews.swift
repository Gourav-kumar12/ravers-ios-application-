import SwiftUI
import UIKit

/// Rave Tokens home outside the Vault (Profile link): the same TOKENS segment as Android's Vault, under a back bar.
struct WalletView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar(RaveTokens.name, onBack: { dismiss() })
            ScrollView {
                WalletVaultSection()
                    .padding(.horizontal, RvSpace.gutter)
                    .frame(maxWidth: 480).frame(maxWidth: .infinity)
            }
            .refreshable { await wallet.refresh() }
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await wallet.refresh() }
    }
}

private let payQuickAmounts = [100, 500, 1_000, 2_000]
private let payMaxDigits = 6

/// Pay (Android WalletPayEntry): amount readout, quick chips, in-screen keypad, PAY; then the full-screen
/// QR with its countdown until the till's charge shows up.
struct PayFlowView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = ""
    @State private var qr: PaymentQR?
    @State private var working = false
    @State private var message: String?

    private var amount: Int { Int(amountText) ?? 0 }
    private var tooMuch: Bool { amount > wallet.balance }
    private var isReady: Bool { notReadyReason == nil }
    /// Why this phone can't pay yet, in Android's words (`WalletMessages.forReason`); nil when ready.
    private var notReadyReason: String? {
        if wallet.snapshot == nil { return "Load Rave Tokens to get started." }
        if wallet.isFrozen { return "Your wallet is blocked. Contact support." }
        if wallet.balance <= 0 { return "No Rave Tokens left for this event. Load some first." }
        return nil
    }

    var body: some View {
        Group {
            if let qr {
                PaymentQrScreen(qr: qr, onDone: { dismiss() })
            } else {
                entry
            }
        }
        .background(Rv.background.ignoresSafeArea())
        .raveTokensIntroGate()
        .alert("Can't pay", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(message ?? "") }
    }

    private var entry: some View {
        VStack(spacing: 0) {
            RvTopBar("Pay with \(RaveTokens.name)", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: RvSpace.l) {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow(RaveTokens.wallet)
                        if let notReadyReason {
                            Text(notReadyReason).rvStyle(RvType.bodyS).foregroundStyle(Rv.warning)
                        } else {
                            Text("Ready to pay offline").rvStyle(RvType.monoS).foregroundStyle(Rv.success)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(spacing: RvSpace.xs) {
                        RaveTokenAmount(amount: amount, numberStyle: RvType.displayXL,
                                        color: amount == 0 ? Rv.textDim : tooMuch ? Rv.warning : Rv.text)
                        Text((tooMuch ? "Only " : "") + "\(RaveTokens.label(wallet.balance)) left")
                            .rvStyle(RvType.mono).foregroundStyle(tooMuch ? Rv.warning : Rv.textMuted)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)

                    HStack(spacing: RvSpace.s) {
                        ForEach(payQuickAmounts, id: \.self) { a in
                            VaultSelectChip(text: RaveTokens.number(a), selected: amount == a) { amountText = String(a) }
                        }
                    }

                    AmountKeypad(
                        onDigit: { d in
                            let next = String((amountText + String(d)).drop { $0 == "0" })
                            if next.count <= payMaxDigits { tick(); amountText = next }
                        },
                        onBackspace: { if !amountText.isEmpty { tick(); amountText.removeLast() } },
                        onClear: { if !amountText.isEmpty { tick(); amountText = "" } }
                    )

                    Text("Enter exactly what the till shows. Your phone doesn't need internet: the till checks the code online.")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).multilineTextAlignment(.center)
                }
                .padding(.horizontal, RvSpace.gutter)
                .padding(.bottom, RvSpace.s)
            }
            RvButton(amount > 0 ? "PAY \(RaveTokens.label(amount))" : "PAY",
                     enabled: isReady && amount > 0 && !tooMuch, loading: working, symbol: "lock.fill") {
                Task { await sign() }
            }
            .padding(RvSpace.gutter)
        }
    }

    private func tick() { UISelectionFeedbackGenerator().selectionChanged() }

    private func sign() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            qr = try await wallet.makePaymentQR(amount: amount)
            amountText = ""
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Couldn't make the code. Try again."
        }
    }
}

/// In-screen 3×4 keypad (no system keyboard, so PAY is never covered).
private struct AmountKeypad: View {
    let onDigit: (Character) -> Void
    let onBackspace: () -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(spacing: RvSpace.s) {
            ForEach(["123", "456", "789"], id: \.self) { row in
                HStack(spacing: RvSpace.s) {
                    ForEach(Array(row), id: \.self) { d in key(String(d), spoken: String(d)) { onDigit(d) } }
                }
            }
            HStack(spacing: RvSpace.s) {
                key("C", spoken: "Clear", action: onClear)
                key("0", spoken: "0") { onDigit("0") }
                key(nil, spoken: "Delete", action: onBackspace)
            }
        }
    }

    private func key(_ text: String?, spoken: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let text { Text(text).rvStyle(RvType.displayS).foregroundStyle(text == "C" ? Rv.textMuted : Rv.text) }
                else { Image(systemName: "delete.left").font(.system(size: 22)).foregroundStyle(Rv.text) }
            }
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle())
        .accessibilityLabel(spoken)
    }
}

/// Full-screen QR with the countdown; swaps to PAID once the till's charge is found.
private struct PaymentQrScreen: View {
    @Environment(WalletStore.self) private var wallet
    let qr: PaymentQR
    let onDone: () -> Void
    @State private var now = Date()
    @State private var charged: WalletSnapshot.HistoryItem?

    private var lifetime: Int { wallet.snapshot?.qr_max_age_s ?? 120 }
    private var secondsLeft: Int { max(0, lifetime - Int(now.timeIntervalSince(qr.signedAt))) }

    var body: some View {
        Group {
            if let charged { done(charged) } else { code }
        }
        .padding(RvSpace.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Rv.background.ignoresSafeArea())
        .task(id: qr.id) {
            UIApplication.shared.isIdleTimerDisabled = true
            while !Task.isCancelled && charged == nil && Date().timeIntervalSince(qr.signedAt) < Double(lifetime + 30) {
                try? await Task.sleep(for: .seconds(2))
                if let c = await wallet.charge(for: qr) {
                    charged = c
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        }
        .task(id: qr.id) {
            while !Task.isCancelled && secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var code: some View {
        let expired = secondsLeft <= 0
        return VStack(spacing: RvSpace.l) {
            Spacer()
            Eyebrow(RaveTokens.wallet)
            RaveTokenAmount(amount: qr.amount, numberStyle: RvType.displayXL)
            ZStack {
                VaultQrImage(content: qr.qr, size: 280, label: "Payment code for \(RaveTokens.label(qr.amount))")
                if expired {
                    RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.background.opacity(0.88))
                        .frame(width: 280 + RvSpace.l * 2, height: 280 + RvSpace.l * 2)
                    Text("CODE EXPIRED").rvStyle(RvType.displayS).foregroundStyle(Rv.text)
                }
            }
            Text(expired ? "Make a new code if the till didn't scan this one."
                 : "Show this to the till · \(secondsLeft / 60):\(String(format: "%02d", secondsLeft % 60))")
                .rvStyle(RvType.mono).foregroundStyle(expired ? Rv.warning : Rv.textMuted).multilineTextAlignment(.center)
            Spacer()
            RvButton("DONE", variant: .secondary, action: onDone)
        }
    }

    private func done(_ paid: WalletSnapshot.HistoryItem) -> some View {
        VStack(spacing: RvSpace.l) {
            Spacer()
            Image(systemName: "checkmark").font(.system(size: 52, weight: .bold)).foregroundStyle(Rv.success)
                .frame(width: 120, height: 120)
                .background(Circle().fill(Rv.success.opacity(0.14)))
                .overlay(Circle().stroke(Rv.success.opacity(0.6), lineWidth: 2))
            RaveTokenAmount(amount: abs(paid.amount), numberStyle: RvType.displayXL)
            Text("PAID").rvStyle(RvType.displayS).foregroundStyle(Rv.success)
            if let who = paid.vendor_name ?? paid.label {
                Text(who).rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
            }
            Text("\(RaveTokens.label(wallet.balance)) left").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
            Spacer()
            RvButton("DONE", action: onDone)
        }
        .accessibilityElement(children: .combine)
    }
}

private let topupAmounts = [100, 500, 1_000, 2_000]

/// Load Rave Tokens through Cashfree (Android TopUpScreen): amount chips, the notice to agree to, PAY ₹X.
struct LoadTokensView: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss
    @State private var amount = 500
    @State private var agreed = false
    @State private var phone = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            RvTopBar("Load \(RaveTokens.name)", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.xl) {
                    VStack(alignment: .leading, spacing: RvSpace.s) {
                        SectionHeader("Amount")
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: RvSpace.s) { chips(topupAmounts) }
                            VStack(alignment: .leading, spacing: RvSpace.s) {
                                HStack(spacing: RvSpace.s) { chips(Array(topupAmounts.prefix(3))) }
                                HStack(spacing: RvSpace.s) { chips(Array(topupAmounts.dropFirst(3))) }
                            }
                            VStack(alignment: .leading, spacing: RvSpace.s) {
                                HStack(spacing: RvSpace.s) { chips(Array(topupAmounts.prefix(2))) }
                                HStack(spacing: RvSpace.s) { chips(Array(topupAmounts.dropFirst(2))) }
                            }
                        }
                        Text(RaveTokens.rateNote).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                    }

                    Button { UISelectionFeedbackGenerator().selectionChanged(); agreed.toggle() } label: {
                        HStack(alignment: .top, spacing: RvSpace.m) {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                                .foregroundStyle(agreed ? Rv.onRed : .clear)
                                .frame(width: 22, height: 22)
                                .background(RoundedRectangle(cornerRadius: RvRadius.xs).fill(agreed ? Rv.red : Rv.surface2))
                                .overlay(RoundedRectangle(cornerRadius: RvRadius.xs).stroke(agreed ? Rv.red : Rv.borderStrong))
                            Text(RaveTokens.loadNotice).rvStyle(RvType.bodyS).foregroundStyle(Rv.text)
                                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(RvSpace.l)
                        .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface))
                        .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(agreed ? Rv.red.opacity(0.5) : Rv.border))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(agreed ? [.isSelected] : [])
                    .accessibilityValue(agreed ? "Checked" : "Not checked")

                    VStack(alignment: .leading, spacing: RvSpace.s) {
                        Eyebrow("Phone for the receipt (optional)")
                        TextField("", text: $phone, prompt: Text("10-digit mobile").foregroundStyle(Rv.textDim))
                            .keyboardType(.phonePad).textContentType(.telephoneNumber)
                            .rvStyle(RvType.body).foregroundStyle(Rv.text)
                            .padding(.horizontal, RvSpace.l).frame(minHeight: RvSpace.touch)
                            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
                            .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
                            .accessibilityLabel("Phone for the receipt")
                    }
                }
                .padding(.horizontal, RvSpace.gutter)
                .padding(.bottom, RvSpace.l)
            }
            RvButton("PAY \(Fmt.rupees(amount)) FOR \(RaveTokens.label(amount))", enabled: agreed && !wallet.isFrozen,
                     loading: working) { pay() }
                .padding(RvSpace.gutter)
        }
        .background(Rv.background.ignoresSafeArea())
        .raveTokensIntroGate()
        .interactiveDismissDisabled(working)
        .alert("Couldn't load Rave Tokens", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(message ?? "") }
    }

    private func chips(_ amounts: [Int]) -> some View {
        ForEach(amounts, id: \.self) { a in
            VaultSelectChip(text: RaveTokens.label(a), selected: amount == a) { amount = a }
                .fixedSize()
        }
    }

    private func pay() {
        guard !working else { return }
        working = true
        Task {
            let digits = phone.filter(\.isNumber)
            let result = await wallet.load(amount: amount, phone: digits.isEmpty ? nil : String(digits.suffix(10)))
            working = false
            if let result { message = result } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            }
        }
    }
}
