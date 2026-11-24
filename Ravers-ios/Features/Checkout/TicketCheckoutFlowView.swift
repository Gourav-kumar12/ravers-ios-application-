import SwiftUI

/// Tickets use the same payment selection, saved preferences and visual components
/// as product checkout. They do not ask for a delivery address.
struct TicketCheckoutFlowView: View {
    let event: Event
    let tiers: [Pass]
    let onFinish: () -> Void
    let onCompleted: () -> Void
    @Environment(VaultStore.self) private var vault
    @Environment(PaymentMethodStore.self) private var payments
    @Environment(WalletStore.self) private var wallet
    @State private var useTokens = false
    @State private var tokenPaymentAttempted = false
    @State private var selectedTierID: String
    @State private var selectedMethodID: UUID?
    @State private var paymentDraft = PaymentMethodDraft()
    @State private var requestID = UUID()
    @State private var isBooking = false
    @State private var errorMessage: String?
    @State private var ticket: Ticket?

    init(event: Event, tiers: [Pass], onFinish: @escaping () -> Void, onCompleted: @escaping () -> Void) {
        self.event = event; self.tiers = tiers; self.onFinish = onFinish; self.onCompleted = onCompleted
        _selectedTierID = State(initialValue: tiers.first?.id ?? "")
    }
    private var selectedTier: Pass? { tiers.first { $0.id == selectedTierID } }
    private var paymentIsValid: Bool {
        if useTokens { return (selectedTier?.price ?? 0) > 0 && (tokenPaymentAttempted || wallet.balance >= (selectedTier?.price ?? 0)) }
        return (selectedTier?.price ?? 0) > 0
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    CheckoutHeader(title: "TICKET PAYMENT", step: 2, onClose: onFinish)
                    HStack(spacing: 14) {
                        Image(systemName: "ticket.fill").font(.brand(.largeTitle)).foregroundStyle(Color.rvRed)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(event.name).font(.brand(.title3).bold()).foregroundStyle(Color.rvText)
                            Text(event.venue).font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
                            Text(event.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                        }
                    }
                    Picker("Ticket tier", selection: $selectedTierID) {
                        ForEach(tiers) { tier in Text("\(tier.name) · ₹\(tier.price.formatted())").tag(tier.id) }
                    }
                    .tint(.rvRed).foregroundStyle(Color.rvText)
                    Text("1 entry").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                    if wallet.isEnabled {
                        Toggle("Pay with Rave Tokens", isOn: $useTokens).tint(.rvRed).foregroundStyle(Color.rvText)
                    }
                    if useTokens {
                        Text("\(selectedTier?.price ?? 0) tokens · Available: \(wallet.balance.formatted())").foregroundStyle(Color.rvText)
                    } else {
                        Label("UPI · Cards · Net banking, secured by Cashfree", systemImage: "indianrupeesign.circle.fill")
                            .font(.brand(.subheadline)).foregroundStyle(Color.rvText)
                    }
                    Text(useTokens ? "Your global token balance is charged when your ticket is confirmed. The server checks the ticket price and availability." : "You'll pay securely inside the app. Your pass is confirmed as soon as the payment succeeds.")
                        .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                    HStack {
                        Text("TOTAL"); Spacer(); Text("₹\((selectedTier?.price ?? 0).formatted())")
                    }.font(.brand(.headline)).foregroundStyle(Color.rvText)
                    if let errorMessage { Text(errorMessage).font(.brand(.footnote)).foregroundStyle(Color.rvRed) }
                }
                .padding(20).frame(maxWidth: 440)
            }
            .background(Color.rvBackground).toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) {
                CheckoutBottomButton(title: isBooking ? "SAVING BOOKING…" : "BOOK PASS · ₹\((selectedTier?.price ?? 0).formatted())",
                    enabled: !isBooking && !vault.isBusy && !payments.isBusy && selectedTier != nil && paymentIsValid && event.date > .now) {
                    Task { await book() }
                }
            }
            .disabled(isBooking).interactiveDismissDisabled(isBooking)
            .navigationDestination(item: $ticket) { saved in
                VStack(spacing: 22) {
                    Spacer()
                    Image(systemName: "ticket.fill").font(.brand(size: 64)).foregroundStyle(Color.rvRed)
                    Text("BOOKING SAVED").font(.brand(.title).bold()).foregroundStyle(Color.rvText)
                    Text(saved.isActive ? "Your pass is confirmed and paid. Your entry pass is saved in Vault." : "Your payment is still confirming with the bank. Your pass will activate in Vault as soon as it's confirmed.")
                        .multilineTextAlignment(.center).foregroundStyle(Color.rvTextMuted)
                    Text("Booking reference: \(saved.id)").font(.brand(.caption).monospacedDigit()).textSelection(.enabled)
                        .foregroundStyle(Color.rvTextMuted)
                    Spacer()
                    CheckoutBottomButton(title: "VIEW MY PASS", enabled: true, action: onCompleted)
                }
                .padding(20).frame(maxWidth: .infinity).background(Color.rvBackground)
                .toolbar(.hidden, for: .navigationBar).navigationBarBackButtonHidden()
            }
        }
        .task { await wallet.refresh() }
    }
    private func book() async {
        guard !isBooking, let tier = selectedTier, event.date > .now else { return }
        isBooking = true
        errorMessage = nil
        defer { isBooking = false }
        do {
            if useTokens {
                tokenPaymentAttempted = true
                let booked = try await vault.bookTicket(id: requestID, event: event, tier: tier, paymentMethodID: nil)
                if let message = await WalletAPI.spendTokens(ticket: booked.id) {
                    throw GatewayCheckout.PaymentError.message(message)
                }
                await vault.load()
                await wallet.refresh()
                ticket = vault.tickets.first { $0.id == booked.id } ?? booked
                return
            }
            // Same server flow as Android: save the pass (pending), then pay through Cashfree via the
            // shared `wallet` function, which checks price and seats and confirms the payment.
            let booked = try await vault.bookTicket(id: requestID, event: event, tier: tier, paymentMethodID: nil)
            if case .failed(let message) = try await GatewayCheckout.payTicket(booked.id) {
                throw GatewayCheckout.PaymentError.message(message)
            }
            await vault.load()
            ticket = vault.tickets.first { $0.id == booked.id } ?? booked
        } catch {
            errorMessage = ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                + " You can try again."
        }
    }
}
