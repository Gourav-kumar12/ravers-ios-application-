//
//  TicketCheckoutFlowView.swift
//  Raverse-ios
//
//  Single-step pass booking (tier + payment) followed by a confirmation, one to one with Android
//  `TicketCheckoutFlowView.kt`. Passes are saved with `vault.bookTicket`, then paid through Cashfree
//  (`GatewayCheckout.payTicket`) or Rave Tokens (`WalletAPI.spendTokens`).
//

import SwiftUI

struct TicketCheckoutFlowView: View {
    let event: Event
    let tiers: [Pass]
    var initialTierID: String? = nil
    let onFinish: () -> Void
    let onCompleted: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var saved: Ticket?

    init(event: Event, tiers: [Pass], initialTierID: String? = nil,
         onFinish: @escaping () -> Void, onCompleted: @escaping () -> Void) {
        self.event = event; self.tiers = tiers; self.initialTierID = initialTierID
        self.onFinish = onFinish; self.onCompleted = onCompleted
    }

    var body: some View {
        ZStack {
            Rv.background.ignoresSafeArea()
            if let saved {
                BookingSavedView(saved: saved, onCompleted: onCompleted)
                    .transition(reduced ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else {
                BookingForm(event: event, tiers: tiers, initialTierID: initialTierID, onFinish: onFinish) { ticket in
                    withAnimation(.easeInOut(duration: 0.35)) { saved = ticket }
                }
                .transition(reduced ? .opacity : .opacity.combined(with: .offset(x: -60)))
            }
        }
    }
}

private struct BookingForm: View {
    let event: Event
    let tiers: [Pass]
    let onFinish: () -> Void
    let onBooked: (Ticket) -> Void

    @Environment(VaultStore.self) private var vault
    @Environment(WalletStore.self) private var wallet
    @State private var selectedTierID: String
    @State private var tokensSelected = false
    /// Same ID across retries, so the server returns the same booking. A new pass or quantity is a new
    /// request: the server then updates the unpaid booking to it.
    @State private var requestID = UUID()
    @State private var quantity = 1
    @State private var isBooking = false
    @State private var errorMessage: String?
    @State private var gatewayMode = GatewayConfig.mode
    /// The simulated "RAVERS.IN Pay" sheet (dummy gateway, debug builds only).
    @State private var testPhase: TestPaymentPhase?

    init(event: Event, tiers: [Pass], initialTierID: String?, onFinish: @escaping () -> Void, onBooked: @escaping (Ticket) -> Void) {
        self.event = event; self.tiers = tiers; self.onFinish = onFinish; self.onBooked = onBooked
        let selectable = { (p: Pass) in p.remaining != 0 }
        let initial = initialTierID.flatMap { id in tiers.first { $0.id == id && selectable($0) }?.id }
            ?? tiers.first(where: selectable)?.id ?? ""
        _selectedTierID = State(initialValue: initial)
    }

    private var selectedTier: Pass? { tiers.first { $0.id == selectedTierID && $0.remaining != 0 } }
    private var maxQuantity: Int { maxTicketQuantity(for: selectedTier) }
    private var qty: Int { min(max(1, quantity), maxQuantity) }
    /// The booking's total: the pass price times the number of passes.
    private var price: Int { (selectedTier?.price ?? 0) * qty }
    private var hasEnded: Bool { event.date <= .now }
    private var tokenOption: CheckoutTokenOption? {
        wallet.isEnabled ? CheckoutTokenOption(balance: wallet.balance, total: price) : nil
    }
    private var payingWithTokens: Bool { tokensSelected && tokenOption?.enabled == true }
    private var enabled: Bool { !vault.isBusy && selectedTier != nil && price > 0 && !hasEnded }

    var body: some View {
        CheckoutScaffold {
            CheckoutHeader(title: "Book pass", eyebrow: "Pass · Payment", closeEnabled: !isBooking, onClose: onFinish)
        } bottom: {
            CheckoutTotalRow(label: qty == 1 ? "Total · 1 entry" : "Total · \(qty) entries", amount: price)
            RvButton(payingWithTokens ? "PAY \(CheckoutCopy.tokens(price)) TOKENS" : "PROCEED TO PAY · \(Fmt.rupees(price))",
                     enabled: enabled, loading: isBooking, symbol: "lock.fill") {
                Task { await proceed() }
            }
        } content: {
            RvCard {
                VStack(alignment: .leading, spacing: RvSpace.s) {
                    Eyebrow(EventFmt.dateBadge(event.date) + " · " + EventFmt.time(event.date), color: Rv.red)
                    Text(event.name.uppercased()).rvStyle(RvType.displayM).foregroundStyle(Rv.text).lineLimit(2)
                    Text("\(event.venue), \(event.city)").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
                .accessibilityElement(children: .combine)
            }
            if hasEnded { RvBanner(message: "This event has already started, so passes can't be booked.") }
            VStack(alignment: .leading, spacing: RvSpace.s) {
                SectionHeader("Tier")
                ForEach(tiers) { tier in
                    let soldOut = tier.remaining == 0
                    CheckoutChoiceRow(selected: tier.id == selectedTierID && !soldOut, enabled: !isBooking && !soldOut,
                                      onTap: { selectedTierID = tier.id }) {
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Text(tier.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                            let meta = [tier.detail, soldOut ? "Sold out" : tier.remaining.map { "\($0) left" }]
                                .compactMap { $0 }.joined(separator: " · ")
                            if !meta.isEmpty { Text(meta).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(2) }
                        }
                        Spacer(minLength: 0)
                        PriceText(amount: tier.price)
                    }
                }
            }
            if let tier = selectedTier {
                VStack(alignment: .leading, spacing: RvSpace.s) {
                    SectionHeader("How many")
                    RvCard {
                        HStack(spacing: RvSpace.m) {
                            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                                Text("\(tier.name) passes").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                                Text(maxQuantity < maxTicketQuantity
                                     ? "Up to \(maxQuantity) in one booking (only \(maxQuantity) left)"
                                     : "Up to \(maxTicketQuantity) in one booking · one QR lets everyone in")
                                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            QuantityStepper(quantity: qty, name: tier.name, enabled: !isBooking, max: maxQuantity,
                                            onDecrement: { quantity = max(1, qty - 1) },
                                            onIncrement: { quantity = min(maxQuantity, qty + 1) })
                        }
                    }
                }
            }
            CheckoutGatewayChoice(tokens: tokenOption, tokensSelected: $tokensSelected, enabled: !isBooking)
            if !payingWithTokens && GatewayConfig.showsTestModeCopy(gatewayMode) {
                Text(CheckoutCopy.testModeNote).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
            if let errorMessage { RvBanner(message: errorMessage) }
        }
        .overlay {
            if let testPhase {
                TestPaymentGateway(amount: price, phase: testPhase, onPay: { Task { await payTest() } },
                                   onCancel: { if !isBooking { self.testPhase = nil } })
            }
        }
        .animation(.easeOut(duration: 0.2), value: testPhase)
        .task { gatewayMode = await GatewayConfig.refresh() }
        .interactiveDismissDisabled(isBooking || testPhase != nil)
        .onChange(of: selectedTierID) { _, _ in requestID = UUID() }
        .onChange(of: qty) { _, _ in requestID = UUID() }
        .task { await wallet.refresh() }
    }

    private func proceed() async {
        guard !isBooking, enabled, let tier = selectedTier else { return }
        if !payingWithTokens {
            // Card / UPI: the dummy gateway keeps the simulated sheet; Cashfree pays for real.
            switch GatewayConfig.payAction(await GatewayConfig.current()) {
            case .simulated: testPhase = .review; return
            case .unreachable: errorMessage = CheckoutCopy.paymentsUnreachable; return
            case .gateway: break
            }
        }
        isBooking = true
        errorMessage = nil
        defer { isBooking = false }
        let payingTokens = payingWithTokens
        let booked: Ticket
        do {
            booked = try await vault.bookTicket(id: requestID, event: event, tier: tier, quantity: qty)
        } catch {
            reject((error as? LocalizedError)?.errorDescription ?? "We couldn't save your booking. Please try again.")
            return
        }
        if payingTokens {
            if let message = await WalletAPI.spendTokens(ticket: booked.id) {
                reject(message)
                return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await wallet.refresh()
            var paid = booked
            paid.paymentMethod = "tokens"; paid.paymentStatus = "paid"; paid.status = "Confirmed"
            onBooked(paid)
            await vault.load()
            return
        }
        do {
            switch try await GatewayCheckout.payTicket(booked.id) {
            case .paid:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                var paid = booked
                paid.paymentStatus = "paid"; paid.status = "Confirmed"
                onBooked(paid)
                await vault.load()
            case .pending:
                errorMessage = CheckoutCopy.paymentProcessing
            case .failed(let message):
                reject(message)
            }
        } catch {
            reject((error as? LocalizedError)?.errorDescription ?? "We couldn't save your booking. Please try again.")
        }
    }

    /// Simulated payment: approve after a short "processing" beat, saving the booking meanwhile.
    private func payTest() async {
        guard !isBooking, !hasEnded, let tier = selectedTier else { return }
        isBooking = true
        errorMessage = nil
        testPhase = .processing
        defer { isBooking = false }
        do {
            try await Task.sleep(for: testPaymentProcessing)
            let booked = try await vault.bookTicket(id: requestID, event: event, tier: tier, quantity: qty)
            testPhase = .approved
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            try? await Task.sleep(for: testPaymentApproved)
            testPhase = nil
            onBooked(booked)
        } catch {
            testPhase = nil
            reject((error as? LocalizedError)?.errorDescription ?? "We couldn't save your booking. Please try again.")
        }
    }

    private func reject(_ message: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        errorMessage = message
    }
}

private struct BookingSavedView: View {
    let saved: Ticket
    let onCompleted: () -> Void
    @Environment(WalletStore.self) private var wallet
    @State private var showLoadKicks = false

    var body: some View {
        CheckoutConfirmedLayout(
            symbol: "ticket.fill", eyebrow: "// Booking confirmed", title: "YOU'RE ON THE LIST",
            message: saved.paymentMethod == "tokens" ? "Paid with Rave Tokens. Your pass is saved in Vault → Passes."
                : saved.paymentStatus == "paid" ? "Payment received. Your pass is saved in Vault → Passes."
                : "Test payment approved. No money was charged. Your booking is saved in Vault → Passes.",
            buttonTitle: "VIEW MY PASS", onDone: onCompleted
        ) {
            CheckoutReceiptRow(label: "Booking") {
                Text(String(saved.id.suffix(8)).uppercased()).rvStyle(RvType.mono).foregroundStyle(Rv.text).textSelection(.enabled)
            }
            RvDivider()
            CheckoutReceiptRow(label: "Tier") { Text(saved.tier.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text) }
            if let method = saved.paymentMethod {
                RvDivider()
                CheckoutReceiptRow(label: method == "tokens" || saved.paymentStatus == "paid" ? "Payment" : "Preference") {
                    Text(method == "card" ? "CARD" : method == "tokens" ? "RAVE TOKENS" : "UPI")
                        .rvStyle(RvType.monoS).foregroundStyle(Rv.text)
                }
            }
        } extra: {
            // Wallet (Rave Tokens): only for an open wallet event with the flag on.
            if wallet.kicks(for: saved.event.id) != nil {
                LoadTokensPromptCard(message: "Load Rave Tokens now — skip the bar queue") { showLoadKicks = true }
            }
        }
        .task { if wallet.isEnabled && wallet.openEvents.isEmpty && !wallet.isLoading { await wallet.refresh() } }
        .fullScreenCover(isPresented: $showLoadKicks) { LoadTokensView() }
    }
}
