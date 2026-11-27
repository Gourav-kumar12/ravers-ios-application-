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

/// What the result screen shows (Android `ReceiveLook`). Only an explicit decline says "Nothing was taken".
private enum ReceiveLook: Equatable {
    case approved(amount: Int, replay: Bool)
    case declined(String)
    /// The receipt may have committed: RETRY with the kept code, else check Received.
    case unconfirmed(String, canRetry: Bool)

    init(_ result: WalletStore.ReceiveResult?, hasQR: Bool) {
        switch result {
        case .approved(let a, let r): self = .approved(amount: a, replay: r)
        case .declined(let m): self = .declined(m)
        case .unknown(let m): self = hasQR ? .unconfirmed(m, canRetry: true) : .unconfirmed(WalletMessages.receiveCheckReceived, canRetry: false)
        case nil: self = .unconfirmed(WalletMessages.receiveCheckReceived, canRetry: false)
        }
    }
}

struct OrganizerTakePaymentView: View {
    let eid: Int
    let partyName: String?
    @Environment(WalletStore.self) private var wallet
    @Environment(\.dismiss) private var dismiss

    private enum Step: Equatable { case amount, scan, working, done }
    @State private var step: Step = .amount
    @State private var amountText = ""
    @State private var result: WalletStore.ReceiveResult?
    /// The scanned code, kept only while its outcome is unconfirmed (for RETRY).
    @State private var keptQR: String?
    @State private var left = false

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
            case .done: resultView(ReceiveLook(result, hasQR: keptQR != nil))
            }
        }
        .orgScreen()
        .interactiveDismissDisabled(step == .working)
        .task { await wallet.loadReceipts() }
    }

    private func submit(_ qr: String) {
        keptQR = qr
        result = nil
        step = .working
        Task {
            let r = await wallet.receive(qr: qr, amount: amount, eid: eid)
            result = r
            switch r {
            case .approved: amountText = ""; keptQR = nil
            case .declined: keptQR = nil
            case .unknown: break
            }
            UINotificationFeedbackGenerator().notificationOccurred(r.isApproved ? .success : .error)
            step = .done
            await wallet.loadReceipts()
            if r.isApproved {
                // An approved payment goes back to the party view after a beat.
                try? await Task.sleep(for: .seconds(1.5))
                if step == .done, case .approved? = result { backToParty() }
            }
        }
    }

    private func backToParty() {
        guard !left else { return }
        left = true
        dismiss()
    }

    private func reset() {
        step = .amount
        result = nil
        keptQR = nil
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
                        OrgTokenAmount(amount: amount, numberStyle: RvType.displayXL,
                                        color: amount == 0 ? Rv.textDim : (problem != nil ? Rv.warning : Rv.text))
                        if amount > 0, let problem { Text(problem).rvStyle(RvType.mono).foregroundStyle(Rv.warning) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, RvSpace.l)
                    .accessibilityElement(children: .combine)
                    OrgAmountKeypad(
                        onDigit: { d in
                            let next = String((amountText + d).drop { $0 == "0" })
                            if next.count <= receiveMaxDigits { amountText = next }
                        },
                        onBackspace: { if !amountText.isEmpty { amountText.removeLast() } },
                        onClear: { amountText = "" })
                    if !wallet.receipts.isEmpty { RecentReceipts(receipts: wallet.receipts) }
                }
                .padding(.horizontal, RvSpace.gutter)
                .padding(.bottom, RvSpace.s)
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
                submit(code)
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

    private func resultView(_ look: ReceiveLook) -> some View {
        let tint: Color
        let symbol: String
        switch look {
        case .approved: tint = Rv.success; symbol = "checkmark"
        case .unconfirmed: tint = Rv.warning; symbol = "exclamationmark.triangle"
        case .declined: tint = Rv.red; symbol = "xmark"
        }
        let approved: Bool = if case .approved = look { true } else { false }
        return VStack(spacing: RvSpace.l) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 48, weight: .bold)).foregroundStyle(tint)
                .frame(width: 120, height: 120)
                .background(Circle().fill(tint.opacity(0.14))).overlay(Circle().stroke(tint.opacity(0.6), lineWidth: 2))
            switch look {
            case .approved(let amount, let replay):
                OrgTokenAmount(amount: amount, numberStyle: RvType.displayXL)
                Text(replay ? "ALREADY RECEIVED ✓" : "RECEIVED").rvStyle(RvType.displayS).foregroundStyle(Rv.success)
                Text("Paid to RAVERS.IN").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
            case .unconfirmed(let detail, _):
                // The receipt may have committed: never "nothing was taken", never a new code first.
                Text("NOT CONFIRMED").rvStyle(RvType.displayS).foregroundStyle(Rv.warning)
                Text(detail).rvStyle(RvType.mono).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                if !wallet.receipts.isEmpty { RecentReceipts(receipts: Array(wallet.receipts.prefix(3))) }
            case .declined(let message):
                Text(message).rvStyle(RvType.displayS).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                Text("Nothing was taken").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
            }
            Spacer()
            switch look {
            case .unconfirmed(_, let canRetry):
                if canRetry {
                    RvButton("RETRY", symbol: "arrow.clockwise") { if let qr = keptQR { submit(qr) } }
                } else {
                    RvButton("CHECK RECEIVED", symbol: "clock") {
                        reset()
                        Task { await wallet.loadReceipts() }
                    }
                }
            case .declined:
                RvButton("SCAN AGAIN", variant: .secondary, symbol: "qrcode") {
                    reset()
                    if !amountText.isEmpty { step = .scan }
                }
            case .approved: EmptyView()
            }
            RvButton("DONE", variant: approved ? .primary : .ghost) { if approved { backToParty() } else { reset() } }
        }
        .padding(RvSpace.gutter)
        .accessibilityElement(children: .contain)
    }
}

private extension WalletStore.ReceiveResult {
    var isApproved: Bool { if case .approved = self { return true }; return false }
}

/// "Received": this admin's recent receipts (Android RecentReceipts).
private struct RecentReceipts: View {
    let receipts: [AdminReceipt]

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            SectionHeader("Received")
            RvCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(receipts.prefix(10).enumerated()), id: \.element.id) { i, r in
                        if i > 0 { RvDivider() }
                        let time = PartyRow.date(r.accepted_at).map {
                            $0.formatted(.dateTime.day().month(.abbreviated)) + " · " + $0.formatted(date: .omitted, time: .shortened)
                        }
                        HStack {
                            Text(time ?? "").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            OrgTokenAmount(amount: r.amount, numberStyle: RvType.price)
                        }
                        .padding(.vertical, RvSpace.m)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(["Received \(OrgTokens.label(r.amount))", time].compactMap { $0 }.joined(separator: ", "))
                    }
                }
                .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.s)
            }
        }
    }
}
