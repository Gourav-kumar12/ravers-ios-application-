import SwiftUI
import UIKit

// Take payment (Organizer), matching Android features/wallet/AdminReceiveView.kt: a party admin takes Rave Tokens
// from anyone's Pay QR at one party, with no till. Amount → scan → result. Uses WalletStore.receive
// (`/wallet/admin/receive`); an approved payment returns to the party after a beat.

/// Server cap per payment (wallet.app_config max_payment); the server enforces the real value.
private let receiveMaxPayment = 5_000
private let receiveMaxDigits = 6

private func receiveAmountProblem(_ text: String) -> String? {
    guard let amount = Int(text), amount > 0 else { return "Enter an amount" }
    return amount > receiveMaxPayment ? "Up to \(OrgTokens.number(receiveMaxPayment)) tokens at a time" : nil
}

struct OrganizerTakePaymentView: View {
    let eid: Int
    let partyName: String?
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss

    private enum Step: Equatable { case amount, scan, working, done(ok: Bool, message: String) }
    @State private var step: Step = .amount
    @State private var amountText = ""

    private var amount: Int { Int(amountText) ?? 0 }
    private var problem: String? { receiveAmountProblem(amountText) }

    var body: some View {
        Group {
            switch step {
            case .amount: amountStep
            case .scan: scanStep
            case .working:
                VStack(spacing: RvSpace.l) {
                    RvLoader(barWidth: 5, height: 36)
                    Text("CHECKING CODE…").rvStyle(RvType.eyebrow).foregroundStyle(Rv.text)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done(let ok, let message): result(ok: ok, message: message)
            }
        }
        .orgScreen()
    }

    private var amountStep: some View {
        VStack(spacing: 0) {
            RvTopBar("Take payment", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.l) {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow(partyName ?? "RAVERS.IN")
                        Text("Enter the amount, then scan the payer's Pay code. The tokens go to RAVERS.IN\(partyName.map { " for \($0)." } ?? ".")")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    }
                    VStack(spacing: RvSpace.xs) {
                        RaveTokenAmount(amount: amount, numberStyle: RvType.displayXL,
                                        color: amount == 0 ? Rv.textDim : (problem != nil ? Rv.warning : Rv.text))
                        if amount > 0, let problem { Text(problem).rvStyle(RvType.mono).foregroundStyle(Rv.warning) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, RvSpace.l)
                    OrgAmountKeypad(
                        onDigit: { d in
                            let next = String((amountText + d).drop { $0 == "0" })
                            if next.count <= receiveMaxDigits { amountText = next }
                        },
                        onBackspace: { if !amountText.isEmpty { amountText.removeLast() } },
                        onClear: { amountText = "" })
                }
                .padding(.horizontal, RvSpace.gutter)
            }
            RvButton(problem == nil ? "SCAN TO RECEIVE \(OrgTokens.label(amount))" : "SCAN TO RECEIVE",
                     enabled: problem == nil, symbol: "qrcode") { step = .scan }
                .padding(RvSpace.gutter)
        }
    }

    private var scanStep: some View {
        ZStack(alignment: .top) {
            TokenScannerCamera(onScan: { code in
                guard code.hasPrefix(QrPayload.prefix) else { return false }
                step = .working
                Task {
                    let r = await wallet.receive(qr: code, amount: amount, eid: eid)
                    UINotificationFeedbackGenerator().notificationOccurred(r.ok ? .success : .error)
                    step = .done(ok: r.ok, message: r.message)
                    if r.ok {
                        try? await Task.sleep(for: .seconds(1.5))
                        if case .done(true, _) = step { dismiss() }
                    }
                }
                return true
            }, onError: { _ in })
            .ignoresSafeArea()
            .accessibilityLabel("QR code camera scanner")
            HStack {
                CircleIconButton("xmark", label: "Close scanner", background: .black.opacity(0.45)) { step = .amount }
                Spacer()
                Text("RECEIVE \(OrgTokens.label(amount))").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
            }
            .padding(RvSpace.gutter)
        }
    }

    private func result(ok: Bool, message: String) -> some View {
        let tint = ok ? Rv.success : Rv.red
        return VStack(spacing: RvSpace.l) {
            Spacer()
            Image(systemName: ok ? "checkmark" : "xmark").font(.system(size: 48, weight: .bold)).foregroundStyle(tint)
                .frame(width: 120, height: 120)
                .background(Circle().fill(tint.opacity(0.14))).overlay(Circle().stroke(tint.opacity(0.6), lineWidth: 2))
            if ok {
                RaveTokenAmount(amount: amount, numberStyle: RvType.displayXL)
                Text("RECEIVED").rvStyle(RvType.displayS).foregroundStyle(Rv.success)
                Text("Paid to RAVERS.IN").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
            } else {
                Text(message).rvStyle(RvType.displayS).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                Text("Nothing was taken").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
            }
            Spacer()
            if !ok { RvButton("SCAN AGAIN", variant: .secondary, symbol: "qrcode") { step = .scan } }
            RvButton("DONE", variant: ok ? .primary : .ghost) { if ok { dismiss() } else { step = .amount } }
        }
        .padding(RvSpace.gutter)
        .accessibilityElement(children: .contain)
    }
}
