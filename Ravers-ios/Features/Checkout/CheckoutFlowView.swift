//
//  CheckoutFlowView.swift
//  Raverse-ios
//
//  The "Order now" flow, presented from the product screen: Address details →
//  Payment (Cashfree in-app checkout or Ravers tokens) → Payment successful.
//  Orders are stored in Supabase and marked paid only by the server.
//

import SwiftUI

/// Hosts the checkout navigation stack. `onFinish` closes the whole flow.
struct CheckoutFlowView: View {
    let items: [VaultItem]
    let fromVault: Bool
    let onFinish: () -> Void
    let onOrderCompleted: () -> Void

    init(product: Product, size: String?, quantity: Int,
         onFinish: @escaping () -> Void, onOrderCompleted: @escaping () -> Void) {
        self.init(items: [VaultItem(id: VaultItem.key(productID: product.id, size: size),
                                   product: product, size: size, quantity: quantity)],
                  fromVault: false, onFinish: onFinish, onOrderCompleted: onOrderCompleted)
    }

    init(items: [VaultItem], fromVault: Bool,
         onFinish: @escaping () -> Void, onOrderCompleted: @escaping () -> Void) {
        self.items = items
        self.fromVault = fromVault
        self.onFinish = onFinish
        self.onOrderCompleted = onOrderCompleted
    }

    var body: some View {
        NavigationStack {
            AddressView(items: items, fromVault: fromVault,
                        onFinish: onFinish, onOrderCompleted: onOrderCompleted)
        }
    }
}

// MARK: - Address details

private struct AddressView: View {
    let items: [VaultItem]
    let fromVault: Bool
    let onFinish: () -> Void
    let onOrderCompleted: () -> Void

    @State private var name = ""
    @State private var phone = ""
    @State private var line = ""
    @State private var city = ""
    @State private var pincode = ""
    @State private var goToPayment = false

    private var address: ShippingAddress {
        ShippingAddress(name: name, phone: phone, line: line, city: city, pincode: pincode)
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        phone.filter(\.isNumber).count >= 10 &&
        !line.trimmingCharacters(in: .whitespaces).isEmpty &&
        !city.trimmingCharacters(in: .whitespaces).isEmpty &&
        pincode.filter(\.isNumber).count >= 5
    }

    var body: some View {
        ZStack {
            Color.rvBackground.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    CheckoutHeader(title: "DELIVERY ADDRESS", step: 1, onClose: onFinish)

                    CheckoutItemsSummary(items: items)

                    VStack(spacing: 14) {
                        field("Full name", text: $name, placeholder: "Rehan Malhotra")
                        field("Phone", text: $phone, placeholder: "98765 43210", keyboard: .phonePad)
                        field("Address", text: $line, placeholder: "Flat / house, street, area")
                        HStack(spacing: 12) {
                            field("City", text: $city, placeholder: "Bengaluru")
                            field("Pincode", text: $pincode, placeholder: "560102", keyboard: .numberPad)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: 440)
        }
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            CheckoutBottomButton(title: "CONTINUE TO PAYMENT", enabled: isValid) {
                goToPayment = true
            }
        }
        .navigationDestination(isPresented: $goToPayment) {
            PaymentView(items: items, fromVault: fromVault,
                        address: address,
                        onFinish: onFinish,
                        onOrderCompleted: onOrderCompleted)
        }
    }

    private func field(
        _ title: String,
        text: Binding<String>,
        placeholder: String,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.brand(size: 11, weight: .semibold, design: .monospaced))
                .tracking(1)
                .foregroundStyle(Color.rvTextMuted)
            TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Color.rvTextMuted.opacity(0.6)))
                .font(.brand(size: 15, weight: .medium))
                .foregroundStyle(Color.rvText)
                .keyboardType(keyboard)
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.rvBorder, lineWidth: 1)
                )
        }
    }
}

// MARK: - Payment

private enum PayOption { case online, tokens }

private struct PaymentView: View {
    let items: [VaultItem]
    let fromVault: Bool
    let address: ShippingAddress
    let onFinish: () -> Void
    let onOrderCompleted: () -> Void

    @Environment(VaultStore.self) private var vault
    @Environment(WalletStore.self) private var wallet
    @State private var option: PayOption = .online
    @State private var tokenPaymentAttempted = false
    @State private var placedOrder: Order?
    /// Same ID across retries, so a cancelled/failed attempt reuses one order and
    /// one Cashfree session instead of creating duplicates.
    @State private var requestID = UUID()
    @State private var busyLabel: String?
    @State private var errorMessage: String?

    private var total: Int { items.reduce(0) { $0 + $1.total } }
    private var isBusy: Bool { busyLabel != nil }

    var body: some View {
        ZStack {
            Color.rvBackground.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    CheckoutHeader(title: "PAYMENT", step: 2, onClose: onFinish)

                    CheckoutItemsSummary(items: items)

                    deliveringTo

                    VStack(alignment: .leading, spacing: 10) {
                        Text("PAY WITH")
                            .font(.brand(size: 11, weight: .semibold, design: .monospaced))
                            .tracking(1)
                            .foregroundStyle(Color.rvTextMuted)
                        optionCard(.online, icon: "indianrupeesign.circle.fill",
                                   title: "UPI · Cards · Net banking",
                                   subtitle: "GPay, PhonePe, Paytm & more · secured by Cashfree")
                        if wallet.isEnabled {
                            optionCard(.tokens, icon: "circle.hexagongrid.fill",
                                       title: "Rave Tokens",
                                       subtitle: "Available: \(wallet.balance.formatted()) tokens")
                        }
                    }

                    Text(option == .online
                         ? "You'll pay securely inside the app. Your order is confirmed as soon as the payment succeeds."
                         : "Tokens are deducted only when the order is confirmed. Insufficient tokens leave your balance unchanged.")
                        .font(.brand(size: 13, weight: .medium))
                        .foregroundStyle(Color.rvTextMuted)

                    totalRow
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: 440)
        }
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            CheckoutBottomButton(title: busyLabel ?? payTitle,
                                 enabled: !items.isEmpty && !isBusy && !vault.isBusy && paymentIsValid) {
                Task { await pay() }
            }
        }
        .disabled(isBusy)
        .task { await wallet.refresh() }
        .interactiveDismissDisabled(isBusy)
        .navigationBarBackButtonHidden(isBusy)
        .alert("Payment not completed", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(errorMessage ?? "") }
        .navigationDestination(item: $placedOrder) { order in
            OrderConfirmedView(order: order) {
                onOrderCompleted()
                onFinish()
            }
        }
    }

    private var payTitle: String {
        option == .online ? "PAY " + priceString(total) : "PAY \(total.formatted()) TOKENS"
    }

    private func optionCard(_ value: PayOption, icon: String, title: String, subtitle: String) -> some View {
        let selected = option == value
        return Button {
            withAnimation(.snappy(duration: 0.2)) { option = value }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.brand(size: 22, weight: .semibold))
                    .foregroundStyle(selected ? Color.rvRed : Color.rvTextMuted)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.brand(size: 14, weight: .bold))
                        .foregroundStyle(Color.rvText)
                    Text(subtitle)
                        .font(.brand(size: 12, weight: .medium))
                        .foregroundStyle(Color.rvTextMuted)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.brand(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? Color.rvRed : Color.rvBorder)
            }
            .padding(14)
            .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? Color.rvRed : Color.rvBorder, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var deliveringTo: some View {
        HStack(spacing: 12) {
            Image(systemName: "location.fill")
                .font(.brand(size: 14, weight: .semibold))
                .foregroundStyle(Color.rvRed)
            VStack(alignment: .leading, spacing: 2) {
                Text(address.name)
                    .font(.brand(size: 14, weight: .bold))
                    .foregroundStyle(Color.rvText)
                Text(address.oneLine)
                    .font(.brand(size: 12, weight: .medium))
                    .foregroundStyle(Color.rvTextMuted)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(14)
        .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.rvBorder, lineWidth: 1)
        )
    }

    private var paymentIsValid: Bool {
        guard total > 0 else { return false }
        switch option {
        case .online: return true
        // A lost response may already have debited this request. Permit a retry
        // with the same ID so the server can return its saved receipt.
        case .tokens: return tokenPaymentAttempted || wallet.balance >= total
        }
    }

    private var totalRow: some View {
        HStack {
            Text("TOTAL")
                .font(.brand(size: 14, weight: .heavy))
                .foregroundStyle(.white)
            Spacer()
            Text(priceString(total))
                .font(.brand(size: 18, weight: .heavy))
                .foregroundStyle(.white)
        }
        .padding(.top, 4)
    }

    private func pay() async {
        guard !isBusy else { return }
        defer { busyLabel = nil }
        do {
            switch option {
            case .tokens:
                busyLabel = "PAYING WITH TOKENS…"
                tokenPaymentAttempted = true
                // Same as Android: save the order, then spend tokens on it (the server checks price and balance).
                let order = try await vault.placeOrder(id: requestID, items: items, address: address,
                                                       paymentMethod: "tokens", fromVault: fromVault)
                if let message = await WalletAPI.spendTokens(order: order.id) {
                    throw GatewayCheckout.PaymentError.message(message)
                }
                await wallet.refresh()
                placedOrder = (try? await OrderPaymentService.fetchOrder(id: requestID)) ?? order
            case .online:
                busyLabel = "OPENING PAYMENT…"
                // Same server flow as Android: save the order (pending), then pay it through Cashfree
                // via the shared `wallet` function, which sets the price and confirms the payment.
                let order = try await vault.placeOrder(id: requestID, items: items, address: address,
                                                       paymentMethod: "upi", fromVault: fromVault)
                if case .failed(let message) = try await GatewayCheckout.payOrder(order.id) {
                    throw GatewayCheckout.PaymentError.message(message)
                }
                placedOrder = (try? await OrderPaymentService.fetchOrder(id: requestID)) ?? order
            }
            await vault.load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if option == .online { errorMessage! += "\n\nYou have not been charged. You can try again." }
        }
    }

    private func priceString(_ value: Int) -> String {
        "₹" + value.formatted(.number.grouping(.automatic))
    }
}

// MARK: - Confirmation

private struct OrderConfirmedView: View {
    let order: Order
    let onFinish: () -> Void

    @State private var appeared = false
    @State private var current: Order?
    @State private var isChecking = false

    private var shown: Order { current ?? order }
    private var paid: Bool { shown.isPaid }

    var body: some View {
        ZStack {
            Color.rvBackground.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    ZStack {
                        Circle()
                            .fill((paid ? Color.green : Color.orange).opacity(0.15))
                            .frame(width: 132, height: 132)
                            .scaleEffect(appeared ? 1 : 0.4)
                        Circle()
                            .fill(paid ? Color.green : Color.orange)
                            .frame(width: 92, height: 92)
                            .scaleEffect(appeared ? 1 : 0.2)
                        Image(systemName: paid ? "checkmark" : "clock")
                            .font(.brand(size: 40, weight: .heavy))
                            .foregroundStyle(.white)
                            .scaleEffect(appeared ? 1 : 0.1)
                            .opacity(appeared ? 1 : 0)
                    }
                    .padding(.top, 40)

                    VStack(spacing: 6) {
                        Text(paid ? "PAYMENT SUCCESSFUL" : "PAYMENT PROCESSING")
                            .font(.brand(size: 13, weight: .heavy, design: .monospaced))
                            .tracking(1.5)
                            .foregroundStyle(paid ? Color.green : Color.orange)
                        Text(priceString(shown.total))
                            .font(.brand(size: 40, weight: .heavy))
                            .foregroundStyle(Color.rvText)
                        Text(paid ? "Your order is confirmed 🎉" : "We'll confirm your order as soon as the bank does.")
                            .font(.brand(size: 14, weight: .medium))
                            .foregroundStyle(Color.rvTextMuted)
                            .multilineTextAlignment(.center)
                    }
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 12)

                    VStack(spacing: 0) {
                        detailRow("Order ID", "#" + String(shown.id.prefix(8)).uppercased(), mono: true)
                        divider
                        detailRow("Paid via", shown.paymentLabel)
                        divider
                        detailRow("Items", "\(shown.items.reduce(0) { $0 + $1.quantity })")
                        divider
                        detailRow("Status", paid ? "Confirmed" : "Payment pending")
                        divider
                        detailRow("Date", shown.placedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.rvBorder, lineWidth: 1))
                    .opacity(appeared ? 1 : 0)

                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "shippingbox.fill")
                            .foregroundStyle(Color.rvRed)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("DELIVERING TO " + shown.address.name.uppercased())
                                .font(.brand(size: 12, weight: .heavy))
                                .foregroundStyle(Color.rvText)
                            Text(shown.address.oneLine)
                                .font(.brand(size: 12, weight: .medium))
                                .foregroundStyle(Color.rvTextMuted)
                            Text(shown.address.phone)
                                .font(.brand(size: 12, weight: .medium))
                                .foregroundStyle(Color.rvTextMuted)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.rvBorder, lineWidth: 1))
                    .opacity(appeared ? 1 : 0)

                    if !paid && shown.paymentMethod != "tokens" {
                        Button(isChecking ? "Checking…" : "Check payment status") {
                            Task { await recheck() }
                        }
                        .font(.brand(size: 14, weight: .bold))
                        .foregroundStyle(Color.rvRed)
                        .disabled(isChecking)
                    }

                    Text("Track it anytime under Vault → Orders.")
                        .font(.brand(size: 12, weight: .medium))
                        .foregroundStyle(Color.rvTextMuted)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: 440)
        }
        .safeAreaInset(edge: .bottom) {
            CheckoutBottomButton(title: "DONE", enabled: true, action: onFinish)
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.6)) { appeared = true }
            if order.isPaid { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    private func recheck() async {
        guard let id = UUID(uuidString: shown.id) else { return }
        isChecking = true
        defer { isChecking = false }
        _ = await GatewayCheckout.confirmRemembered(ref: shown.id)
        if let fresh = try? await OrderPaymentService.fetchOrder(id: id) {
            withAnimation { current = fresh }
            if fresh.isPaid { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.rvBorder).frame(height: 1).padding(.horizontal, 14)
    }

    private func detailRow(_ title: String, _ value: String, mono: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(.brand(size: 13, weight: .medium))
                .foregroundStyle(Color.rvTextMuted)
            Spacer()
            Text(value)
                .font(.brand(size: 13, weight: .bold, design: mono ? .monospaced : .default))
                .foregroundStyle(Color.rvText)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func priceString(_ value: Int) -> String {
        "₹" + value.formatted(.number.grouping(.automatic))
    }
}

// MARK: - Shared checkout pieces

struct CheckoutHeader: View {
    let title: String
    let step: Int
    let onClose: () -> Void

    var body: some View {
        HStack {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.brand(size: 15, weight: .bold))
                    .foregroundStyle(Color.rvText)
                    .frame(width: 40, height: 40)
                    .background(Color.rvSurface, in: Circle())
                    .overlay(Circle().stroke(Color.rvBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer()

            Text(title)
                .font(.brand(size: 16, weight: .heavy))
                .tracking(1)
                .foregroundStyle(Color.rvText)

            Spacer()

            Text("\(step)/2")
                .font(.brand(size: 13, weight: .heavy, design: .monospaced))
                .foregroundStyle(Color.rvTextMuted)
                .frame(width: 40, height: 40)
        }
    }
}

private struct CheckoutItemsSummary: View {
    let items: [VaultItem]

    var body: some View {
        VStack(spacing: 10) {
            ForEach(items) { item in
                CheckoutSummaryStrip(product: item.product, size: item.size, quantity: item.quantity)
            }
        }
    }
}

private struct CheckoutSummaryStrip: View {
    let product: Product
    let size: String?
    let quantity: Int

    var body: some View {
        HStack(spacing: 14) {
            Image(product.imageName)
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 66)
                .padding(4)
                .background(
                    LinearGradient(colors: [Color.rvRedDeep.opacity(0.4), .black], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(product.name)
                    .font(.brand(size: 14, weight: .bold))
                    .foregroundStyle(Color.rvText)
                    .lineLimit(1)
                Text([size.map { "Size \($0)" }, "Qty \(quantity)"].compactMap { $0 }.joined(separator: " · "))
                    .font(.brand(size: 12, weight: .medium))
                    .foregroundStyle(Color.rvTextMuted)
                Text("₹" + product.price.formatted(.number.grouping(.automatic)))
                    .font(.brand(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.rvBorder, lineWidth: 1)
        )
    }
}

struct CheckoutBottomButton: View {
    let title: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.brand(size: 15, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(enabled ? Color.rvRed : Color.rvRed.opacity(0.4),
                           in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
    }
}

#Preview {
    CheckoutFlowView(
        product: Product(id: "p", name: "BASSLINE TECH HOODIE", category: "HOODIES",
                         price: 3499, compareAtPrice: 4000, isPartnerKey: false,
                         imageName: "hoody", description: nil, sizes: ["S", "M", "L"]),
        size: "M",
        quantity: 1,
        onFinish: {},
        onOrderCompleted: {}
    )
    .environment(VaultStore())
    .environment(PaymentMethodStore())
    .environment(WalletStore(userID: UUID()))
}
