//
//  CheckoutFlowView.swift
//  Raverse-ios
//
//  Address → Payment → Confirmed as one full-screen flow, one to one with Android `CheckoutFlowView.kt`.
//  Steps slide forward and back (crossfade under reduced motion). The address form is prefilled with the
//  last address that placed an order on this device. Orders are saved with `vault.placeOrder`, then paid
//  through Cashfree (`GatewayCheckout.payOrder`) or Rave Tokens (`WalletAPI.spendTokens`); only the server
//  marks anything paid.
//

import Security
import SwiftUI

// Shipping address (name, phone, postal PII) lives in the Keychain, not UserDefaults,
// so it survives a reinstall under the same Apple ID but is excluded from unencrypted backups.
private enum AddressKeychain {
    private static let service = "in.ravers.checkout"
    private static let account = "last_address"
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
    ]

    static func load() -> ShippingAddress? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ShippingAddress.self, from: data)
    }

    static func save(_ address: ShippingAddress) {
        guard let data = try? JSONEncoder().encode(address) else { return }
        var update = query
        update[kSecValueData as String] = data
        update[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            SecItemAdd(update as CFDictionary, nil)
        }
    }
}

private enum CheckoutStep: Int { case address, payment, confirmed }

/// Hosts the checkout. `onFinish` closes the whole flow.
struct CheckoutFlowView: View {
    let items: [VaultItem]
    let fromVault: Bool
    let onFinish: () -> Void
    let onOrderCompleted: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var name = ""
    @State private var phone = ""
    @State private var line = ""
    @State private var city = ""
    @State private var pincode = ""
    @State private var step: CheckoutStep = .address
    @State private var forward = true
    @State private var placedOrder: Order?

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
        if let last = AddressKeychain.load() {
            _name = State(initialValue: last.name); _phone = State(initialValue: last.phone)
            _line = State(initialValue: last.line); _city = State(initialValue: last.city)
            _pincode = State(initialValue: last.pincode)
        }
    }

    private var address: ShippingAddress {
        let t: (String) -> String = { $0.trimmingCharacters(in: .whitespaces) }
        return ShippingAddress(name: t(name), phone: t(phone), line: t(line), city: t(city), pincode: t(pincode))
    }

    private var transition: AnyTransition {
        if reduced { return .opacity }
        return forward
            ? .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity.combined(with: .offset(x: -60)))
            : .asymmetric(insertion: .opacity.combined(with: .offset(x: -60)), removal: .move(edge: .trailing).combined(with: .opacity))
    }

    private func go(_ next: CheckoutStep) {
        forward = next.rawValue > step.rawValue
        withAnimation(.easeInOut(duration: 0.35)) { step = next }
    }

    var body: some View {
        ZStack {
            Rv.background.ignoresSafeArea()
            switch step {
            case .address:
                AddressView(items: items, name: $name, phone: $phone, line: $line, city: $city, pincode: $pincode,
                            onClose: onFinish, onContinue: { go(.payment) })
                    .transition(transition)
            case .payment:
                PaymentView(items: items, fromVault: fromVault, address: address, onClose: onFinish,
                            onBack: { go(.address) }) { order in
                    AddressKeychain.save(address)
                    placedOrder = order
                    go(.confirmed)
                }
                .transition(transition)
            case .confirmed:
                if let order = placedOrder {
                    OrderConfirmedView(order: order) {
                        onOrderCompleted()
                        onFinish()
                    }
                    .transition(transition)
                }
            }
        }
        .interactiveDismissDisabled(step == .payment)
    }
}

// MARK: - Address

private struct AddressView: View {
    let items: [VaultItem]
    @Binding var name: String
    @Binding var phone: String
    @Binding var line: String
    @Binding var city: String
    @Binding var pincode: String
    let onClose: () -> Void
    let onContinue: () -> Void

    /// Errors only appear after the raver tries to continue, never while typing the first time.
    @State private var attempted = false

    private var nameError: String? { name.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter the recipient's name" : nil }
    private var phoneError: String? { phone.filter(\.isNumber).count < 10 ? "Enter a 10-digit phone number" : nil }
    private var lineError: String? { line.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter a street address" : nil }
    private var cityError: String? { city.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter a city" : nil }
    private var pinError: String? { pincode.filter(\.isNumber).count < 5 ? "Enter a valid pincode" : nil }
    private var isValid: Bool { [nameError, phoneError, lineError, cityError, pinError].allSatisfy { $0 == nil } }

    var body: some View {
        CheckoutScaffold {
            CheckoutHeader(title: "Delivery address", eyebrow: "Step 1/2 · Address", step: 1, stepCount: 2, onClose: onClose)
        } bottom: {
            RvButton("CONTINUE TO PAYMENT") {
                if isValid {
                    onContinue()
                } else {
                    attempted = true
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }
        } content: {
            VStack(spacing: RvSpace.s) {
                ForEach(items) { CheckoutSummaryStrip(product: $0.product, size: $0.size, quantity: $0.quantity) }
            }
            VStack(alignment: .leading, spacing: RvSpace.l) {
                SectionHeader("Ship to")
                CheckoutField(title: "Full name", text: $name, placeholder: "Your name", error: attempted ? nameError : nil)
                CheckoutField(title: "Phone", text: $phone, placeholder: "98765 43210", keyboard: .phonePad,
                              error: attempted ? phoneError : nil)
                CheckoutField(title: "Address", text: $line, placeholder: "Flat / house, street, area",
                              error: attempted ? lineError : nil)
                HStack(alignment: .top, spacing: RvSpace.m) {
                    CheckoutField(title: "City", text: $city, placeholder: "City", error: attempted ? cityError : nil)
                    CheckoutField(title: "Pincode", text: $pincode, placeholder: "560102", keyboard: .numberPad,
                                  error: attempted ? pinError : nil)
                }
            }
        }
    }
}

// MARK: - Payment

private struct PaymentView: View {
    let items: [VaultItem]
    let fromVault: Bool
    let address: ShippingAddress
    let onClose: () -> Void
    let onBack: () -> Void
    let onPlaced: (Order) -> Void

    @Environment(VaultStore.self) private var vault
    @Environment(WalletStore.self) private var wallet
    @State private var tokensSelected = false
    /// Same ID across retries, so a cancelled/failed attempt reuses one order and one Cashfree session.
    @State private var requestID = UUID()
    @State private var isPlacing = false
    @State private var errorTitle = "Couldn't place order"
    @State private var errorMessage: String?
    @State private var gatewayMode = GatewayConfig.mode
    /// The simulated "RAVERS.IN Pay" sheet (dummy gateway, debug builds only).
    @State private var testPhase: TestPaymentPhase?

    private var total: Int { items.reduce(0) { $0 + $1.total } }
    private var tokenOption: CheckoutTokenOption? {
        wallet.isEnabled ? CheckoutTokenOption(balance: wallet.balance, total: total) : nil
    }
    private var payingWithTokens: Bool { tokensSelected && tokenOption?.enabled == true }
    private var enabled: Bool { !items.isEmpty && total > 0 && !vault.isBusy }

    var body: some View {
        CheckoutScaffold {
            CheckoutHeader(title: "Payment", eyebrow: "Step 2/2 · Payment", step: 2, stepCount: 2,
                           closeEnabled: !isPlacing, onClose: onClose)
        } bottom: {
            CheckoutTotalRow(label: "Total", amount: total)
            RvButton(payingWithTokens ? "PAY \(CheckoutCopy.tokens(total)) TOKENS" : "PROCEED TO PAY · \(Fmt.rupees(total))",
                     enabled: enabled, loading: isPlacing, symbol: "lock.fill") {
                Task { await proceed() }
            }
        } content: {
            VStack(spacing: RvSpace.s) {
                ForEach(items) { CheckoutSummaryStrip(product: $0.product, size: $0.size, quantity: $0.quantity) }
            }
            VStack(alignment: .leading, spacing: RvSpace.m) {
                SectionHeader("Ship to", action: "Edit") { if !isPlacing { onBack() } }
                RvCard(glass: true) {
                    HStack(spacing: RvSpace.m) {
                        Image(systemName: "location.fill").font(.system(size: 15)).foregroundStyle(Rv.red)
                        VStack(alignment: .leading, spacing: RvSpace.xxs) {
                            Text(address.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                            Text(address.oneLine).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(2)
                            Text(address.phone).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            CheckoutGatewayChoice(tokens: tokenOption, tokensSelected: $tokensSelected, enabled: !isPlacing)
            if !payingWithTokens && GatewayConfig.showsTestModeCopy(gatewayMode) {
                Text(CheckoutCopy.testModeNote).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
        }
        .overlay {
            if let testPhase {
                TestPaymentGateway(amount: total, phase: testPhase, onPay: { Task { await payTest() } },
                                   onCancel: { if !isPlacing { self.testPhase = nil } })
            }
        }
        .animation(.easeOut(duration: 0.2), value: testPhase)
        .task { await wallet.refresh() }
        .task { gatewayMode = await GatewayConfig.refresh() }
        .alert(errorTitle, isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func proceed() async {
        guard !isPlacing, enabled else { return }
        if !payingWithTokens {
            // Card / UPI: the dummy gateway keeps the simulated sheet; Cashfree pays for real.
            switch GatewayConfig.payAction(await GatewayConfig.current()) {
            case .simulated: testPhase = .review; return
            case .unreachable:
                errorTitle = "Couldn't place order"
                errorMessage = CheckoutCopy.paymentsUnreachable
                return
            case .gateway: break
            }
        }
        isPlacing = true
        errorMessage = nil
        defer { isPlacing = false }
        let payingTokens = payingWithTokens
        let order: Order
        do {
            // Always "upi" here, as on Android: place_product_order only accepts upi/card. A token payment
            // saves the order first, then spend_tokens_for_order charges it and sets payment_method = 'tokens'.
            order = try await vault.placeOrder(id: requestID, items: items, address: address,
                                               paymentMethod: "upi", fromVault: fromVault)
        } catch {
            fail("Couldn't place order", error, fallback: "We couldn't save your order. Please try again.")
            return
        }
        if payingTokens {
            // Same as Android: save the order, then spend tokens on it (the server checks price and balance).
            if let message = await WalletAPI.spendTokens(order: order.id) {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                errorTitle = CheckoutCopy.tokenPayFailedTitle
                errorMessage = message
                return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await wallet.refresh()
            var paid = order
            paid.paymentMethod = "tokens"; paid.paymentStatus = "paid"
            onPlaced(paid)
            await vault.load()
            return
        }
        do {
            switch try await GatewayCheckout.payOrder(order.id) {
            case .paid:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                var paid = order
                paid.paymentStatus = "paid"
                onPlaced(paid)
                await vault.load()
            case .pending:
                errorTitle = CheckoutCopy.paymentProcessingTitle
                errorMessage = CheckoutCopy.paymentProcessing
            case .failed(let message):
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                errorTitle = CheckoutCopy.paymentFailedTitle
                errorMessage = message
            }
        } catch {
            fail("Couldn't place order", error, fallback: "We couldn't save your order. Please try again.")
        }
    }

    /// Simulated payment: approve after a short "processing" beat, saving the order meanwhile.
    private func payTest() async {
        guard !isPlacing else { return }
        isPlacing = true
        errorMessage = nil
        testPhase = .processing
        defer { isPlacing = false }
        do {
            try await Task.sleep(for: testPaymentProcessing)
            let order = try await vault.placeOrder(id: requestID, items: items, address: address,
                                                   paymentMethod: "upi", fromVault: fromVault)
            testPhase = .approved
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            try? await Task.sleep(for: testPaymentApproved)
            testPhase = nil
            onPlaced(order)
        } catch {
            testPhase = nil
            fail("Couldn't place order", error, fallback: "We couldn't save your order. Please try again.")
        }
    }

    private func fail(_ title: String, _ error: Error, fallback: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        errorTitle = title
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        errorMessage = text.isEmpty ? fallback : text
    }
}

// MARK: - Confirmation

private struct OrderConfirmedView: View {
    let order: Order
    let onFinish: () -> Void

    private var paidWithTokens: Bool { order.paymentMethod == "tokens" }

    var body: some View {
        CheckoutConfirmedLayout(
            symbol: "checkmark", eyebrow: "// Order placed", title: "ORDER PLACED",
            message: paidWithTokens ? "Paid with Rave Tokens. Track your items and delivery under Vault → Orders."
                : order.paymentStatus == "paid" ? "Payment received. Track your items and delivery under Vault → Orders."
                : "Test payment approved. No money was charged. Track your items and delivery under Vault → Orders.",
            buttonTitle: "VIEW MY ORDERS", onDone: onFinish
        ) {
            CheckoutReceiptRow(label: "Order") {
                Text(String(order.id.suffix(8)).uppercased()).rvStyle(RvType.mono).foregroundStyle(Rv.text).textSelection(.enabled)
            }
            RvDivider()
            CheckoutReceiptRow(label: "Payment") {
                Text(paidWithTokens ? "PAID · \(CheckoutCopy.tokens(order.total)) TOKENS"
                     : order.paymentStatus == "paid" ? "PAID" : "TEST · APPROVED")
                    .rvStyle(RvType.monoS).foregroundStyle(Rv.success)
            }
            RvDivider()
            CheckoutReceiptRow(label: "Total") { PriceText(amount: order.total) }
        } extra: {
            Text(EventFmt.dateTime(order.placedAt) + " · " + (order.isPaid && !paidWithTokens ? "Paid online" : order.paymentLabel))
                .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
        }
        .onAppear { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }
}

#Preview {
    CheckoutFlowView(
        product: Product(id: "p", name: "BASSLINE TECH HOODIE", category: "HOODIES",
                         price: 3499, compareAtPrice: 4000, isPartnerKey: false,
                         imageName: "hoody", description: nil, sizes: ["S", "M", "L"]),
        size: "M", quantity: 1, onFinish: {}, onOrderCompleted: {}
    )
    .environment(VaultStore())
    .environment(PaymentMethodStore())
    .environment(WalletStore(userID: UUID()))
}
