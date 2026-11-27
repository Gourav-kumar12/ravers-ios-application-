//
//  CheckoutKit.swift
//  Shared checkout pieces, one to one with Android `CheckoutShared.kt`: header with step rail, scaffold with a
//  frosted bottom bar, labelled fields, choice rows, segmented / menu pickers, summary strip, test-free
//  gateway copy and the Rave Tokens row.
//

import SwiftUI

/// Max content width for checkout forms on large screens.
let checkoutMaxWidth: CGFloat = 480

enum CheckoutCopy {
    static let gatewayChoiceTitle = "Pay with UPI, card or netbanking"
    static let paymentProcessing = "Payment processing. We'll update it shortly."
    static let paymentProcessingTitle = "Payment processing"
    static let paymentFailedTitle = "Payment failed"
    static let tokenPayFailedTitle = "Couldn't pay with Rave Tokens"
    static let confirmingPayment = "Confirming your payment…"
    static let paymentsUnreachable = "Couldn't reach payments. Try again."
    static let testModeNote = "Test mode: payments are simulated until a payment gateway is connected. No money is charged."

    static func tokens(_ n: Int) -> String { Fmt.number(n) }
}

/// The "Rave Tokens" payment row: tokens pay only when the balance covers the whole total.
struct CheckoutTokenOption {
    let balance: Int
    let total: Int
    var enabled: Bool { balance >= total }
    var hint: String {
        enabled ? "Pay \(CheckoutCopy.tokens(total)) tokens"
            : "You have \(CheckoutCopy.tokens(balance)) tokens; this costs \(CheckoutCopy.tokens(total))"
    }
}

// MARK: - Header

/// Close button, a red eyebrow ("STEP 1/2 · ADDRESS") over the title, and a segmented step rail.
struct CheckoutHeader: View {
    let title: String
    let eyebrow: String
    var step = 1
    var stepCount = 1
    var closeEnabled = true
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            HStack(spacing: RvSpace.s) {
                CircleIconButton("xmark", label: "Close checkout", action: onClose)
                    .disabled(!closeEnabled).opacity(closeEnabled ? 1 : 0.4)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Eyebrow(eyebrow, color: Rv.red)
                    Text(title.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
            }
            if stepCount > 1 {
                HStack(spacing: RvSpace.xs) {
                    ForEach(0..<stepCount, id: \.self) { i in
                        Capsule().fill(i < step ? Rv.red : Rv.border).frame(height: 2)
                    }
                }
                .padding(.leading, RvSpace.xs)
                .animation(.easeOut(duration: 0.2), value: step)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(step) of \(stepCount)")
            }
        }
        .padding(.leading, RvSpace.gutter - RvSpace.xs).padding(.trailing, RvSpace.gutter).padding(.top, RvSpace.xs)
    }
}

// MARK: - Scaffold

/// Scrolling checkout body with a frosted bottom bar floating over it.
struct CheckoutScaffold<Header: View, Bottom: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var bottom: Bottom
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: RvSpace.xl) { content }
                    .frame(maxWidth: checkoutMaxWidth)
                    .padding(.horizontal, RvSpace.gutter)
                    .padding(.top, RvSpace.l).padding(.bottom, RvSpace.xl)
                    .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Rv.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: RvSpace.s) { bottom }
                .frame(maxWidth: checkoutMaxWidth)
                .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.m)
                .frame(maxWidth: .infinity)
                .background(.ultraThinMaterial)
                .background(Rv.background.opacity(0.55))
                .overlay(alignment: .top) { Rectangle().fill(Rv.border).frame(height: 1) }
        }
    }
}

/// "TOTAL" eyebrow and the price, for the bottom bar.
struct CheckoutTotalRow: View {
    let label: String
    let amount: Int
    var body: some View {
        HStack {
            Eyebrow(label)
            Spacer()
            PriceText(amount: amount, style: RvTextStyle(font: RvFontFace.body(22, .semibold).monospacedDigit(),
                                                         size: 22, lineHeight: 26, tracking: 0))
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rows

/// Product line in a checkout summary: thumbnail, name, size/qty readout and line price.
struct CheckoutSummaryStrip: View {
    let product: Product
    let size: String?
    let quantity: Int

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.m)
        HStack(spacing: RvSpace.m) {
            Group {
                if UIImage(named: product.imageName) != nil {
                    Image(product.imageName).resizable().scaledToFill()
                } else {
                    Rv.surface2
                }
            }
            .frame(width: 56, height: 70)
            .background(Rv.surface2)
            .clipShape(RoundedRectangle(cornerRadius: RvRadius.s))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                Text(product.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                Text([size.map { "SIZE \($0)" }, "QTY \(quantity)"].compactMap { $0 }.joined(separator: " · "))
                    .rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
            }
            Spacer(minLength: 0)
            PriceText(amount: product.price * quantity)
        }
        .padding(RvSpace.m)
        .background(shape.fill(Rv.surface))
        .overlay(shape.stroke(Rv.hairline))
        .accessibilityElement(children: .combine)
    }
}

/// Labelled input used by checkout and payment forms.
struct CheckoutField: View {
    let title: String
    @Binding var text: String
    let placeholder: String
    var keyboard: UIKeyboardType = .default
    var error: String? = nil
    var sensitive = false
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.s)
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Eyebrow(title)
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Rv.textDim))
                .rvStyle(RvType.body).foregroundStyle(Rv.text).tint(Rv.red)
                .keyboardType(keyboard)
                .autocorrectionDisabled(keyboard != .default)
                .textInputAutocapitalization(keyboard == .default ? .words : .never)
                .focused($focused)
                .padding(.horizontal, RvSpace.m + RvSpace.xxs)
                .frame(height: 52)
                .background(shape.fill(Rv.surface0))
                .overlay(shape.stroke(error != nil ? Rv.red : (focused ? Rv.borderStrong : Rv.border)))
                .animation(.easeOut(duration: 0.12), value: focused)
                .accessibilityLabel(title)
                .accessibilityValue(error ?? "")
                .privacySensitive(sensitive)
            if let error { Text(error).rvStyle(RvType.bodyS).foregroundStyle(Rv.red) }
        }
    }
}

/// A selectable row: radio semantics, red stroke when selected.
struct CheckoutChoiceRow<Content: View>: View {
    let selected: Bool
    var enabled = true
    let onTap: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.m)
        Button(action: onTap) {
            HStack(spacing: RvSpace.m) {
                content
                CheckoutRadioDot(selected: selected)
            }
            .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(shape.fill(selected ? Rv.redTint : Rv.surface))
            .overlay(shape.stroke(selected ? Rv.red : Rv.hairline))
            .contentShape(shape)
            .animation(.easeOut(duration: 0.12), value: selected)
        }
        .buttonStyle(RvPressStyle(scale: 0.985))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct CheckoutRadioDot: View {
    let selected: Bool
    var body: some View {
        Circle().stroke(selected ? Rv.red : Rv.borderStrong, lineWidth: 1.5).frame(width: 20, height: 20)
            .overlay { if selected { Circle().fill(Rv.red).frame(width: 10, height: 10) } }
            .accessibilityHidden(true)
    }
}

/// Segmented control with a red-tinted indicator; each segment is a 48pt target.
struct CheckoutSegmentedPicker: View {
    let options: [String]
    let selected: Int
    var enabled = true
    let onSelect: (Int) -> Void
    @Namespace private var ns

    var body: some View {
        let track = RoundedRectangle(cornerRadius: RvRadius.m)
        let indicator = RoundedRectangle(cornerRadius: RvRadius.m - RvSpace.xs)
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, label in
                let isSelected = i == selected
                Button { if !isSelected { onSelect(i) } } label: {
                    Text(label.uppercased()).rvStyle(RvType.eyebrow).lineLimit(1)
                        .foregroundStyle(isSelected ? Rv.text : Rv.textDim)
                        .frame(maxWidth: .infinity, minHeight: RvSpace.touch)
                        .background {
                            if isSelected {
                                indicator.fill(Rv.redTint).overlay(indicator.stroke(Rv.red.opacity(0.55)))
                                    .matchedGeometryEffect(id: "seg", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(RvPressStyle(scale: 0.96))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: selected)
        .padding(RvSpace.xs)
        .background(track.fill(Rv.surface0))
        .overlay(track.stroke(Rv.hairline))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// A menu-style picker row: label on the left, current value + chevron on the right.
struct CheckoutMenuPicker: View {
    let label: String
    @Binding var value: String
    let options: [String]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.s)
        Menu {
            ForEach(options, id: \.self) { option in Button(option) { value = option } }
        } label: {
            HStack {
                Text(label).rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                Spacer()
                HStack(spacing: RvSpace.xs) {
                    Text(value).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                    Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold)).foregroundStyle(Rv.red)
                }
            }
            .padding(.leading, RvSpace.m + RvSpace.xxs).padding(.trailing, RvSpace.s)
            .frame(minHeight: RvSpace.touch)
            .background(shape.fill(Rv.surface0))
            .overlay(shape.stroke(Rv.border))
            .contentShape(shape)
        }
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

/// The coin mark for Rave Tokens: the app's red "AV" mark on a dark coin (same as Android RaveTokenSymbol).
struct CheckoutTokenSymbol: View {
    var size: CGFloat = 22
    var body: some View { RaveTokenSymbol(size: size) }
}

/// Cashfree mode payment section: an optional Rave Tokens row plus one "UPI, card or netbanking" row.
struct CheckoutGatewayChoice: View {
    let tokens: CheckoutTokenOption?
    @Binding var tokensSelected: Bool
    var enabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Payment")
            if let tokens {
                CheckoutChoiceRow(selected: tokensSelected, enabled: enabled && tokens.enabled, onTap: { tokensSelected = true }) {
                    CheckoutTokenSymbol()
                    VStack(alignment: .leading, spacing: RvSpace.xxs) {
                        Text("Rave Tokens").rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                        Text(tokens.hint).rvStyle(RvType.bodyS).foregroundStyle(tokens.enabled ? Rv.textMuted : Rv.textDim)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            CheckoutChoiceRow(selected: !tokensSelected, enabled: enabled, onTap: { tokensSelected = false }) {
                Image(systemName: "creditcard").font(.system(size: 18)).foregroundStyle(Rv.red).frame(width: 20)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text(CheckoutCopy.gatewayChoiceTitle).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(2)
                    Text("Choose how to pay on the next screen").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// Confirmation screen layout shared by the order and booking receipts.
struct CheckoutConfirmedLayout<Card: View, Extra: View>: View {
    let symbol: String
    let eyebrow: String
    let title: String
    let message: String
    let buttonTitle: String
    let onDone: () -> Void
    @ViewBuilder var card: Card
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(spacing: RvSpace.l) {
            Spacer(minLength: 0)
            Image(systemName: symbol).font(.system(size: 38, weight: .semibold)).foregroundStyle(Rv.red)
                .frame(width: 88, height: 88)
                .background(Circle().fill(Rv.redTint)).overlay(Circle().stroke(Rv.red.opacity(0.4)))
                .accessibilityHidden(true)
            VStack(spacing: RvSpace.s) {
                Eyebrow(eyebrow, color: Rv.red)
                Text(title).rvStyle(RvType.displayL).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(message).rvStyle(RvType.body).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            RvCard { VStack(spacing: RvSpace.m) { card } }
            extra
            Spacer(minLength: 0)
            RvButton(buttonTitle, action: onDone)
        }
        .frame(maxWidth: checkoutMaxWidth)
        .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Rv.background.ignoresSafeArea())
    }
}

struct CheckoutReceiptRow<Value: View>: View {
    let label: String
    @ViewBuilder var value: Value
    var body: some View {
        HStack {
            Eyebrow(label)
            Spacer()
            value
        }
        .accessibilityElement(children: .combine)
    }
}

/// − n + for a quantity from 1 to `max`; `name` labels the buttons for VoiceOver.
struct QuantityStepper: View {
    let quantity: Int
    let name: String
    var enabled = true
    let max: Int
    let onDecrement: () -> Void
    let onIncrement: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            CircleIconButton("minus", label: "Decrease quantity of \(name)", size: 32, iconSize: 14,
                             background: Rv.surface0, action: onDecrement)
                .disabled(!enabled || quantity <= 1).opacity(quantity <= 1 ? 0.4 : 1)
            Text("\(quantity)").rvStyle(RvType.mono).foregroundStyle(Rv.text)
                .frame(minWidth: 24)
                .accessibilityLabel("Quantity \(quantity)")
            CircleIconButton("plus", label: "Increase quantity of \(name)", size: 32, iconSize: 14,
                             background: Rv.surface0, action: onIncrement)
                .disabled(!enabled || quantity >= max).opacity(quantity >= max ? 0.4 : 1)
        }
        .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
    }
}


// MARK: - Gateway mode (Android PendingPayments.kt)

/// Which gateway the server pays card / UPI through (`GET /wallet/config` gateway_mode).
enum GatewayMode: String {
    /// Simulated payments: the test-mode flow and copy. Also no mode or an unknown one.
    case dummy
    /// Cashfree sandbox or production: real checkout, no test-mode copy.
    case cashfree

    static func parse(_ raw: String?) -> GatewayMode {
        raw == "cashfree_sandbox" || raw == "cashfree_production" ? .cashfree : .dummy
    }
}

/// What a card / UPI pay tap does for a gateway mode.
enum PayAction { case simulated, gateway, unreachable }

@MainActor
enum GatewayConfig {
    /// Release builds never run the simulated checkout or show test-mode copy: a server left on the dummy
    /// gateway reads as "payments unreachable" instead of handing out free orders and passes.
    #if DEBUG
    static let simulatedAllowed = true
    #else
    static let simulatedAllowed = false
    #endif

    private static let key = "raverse.gateway.mode.v1"
    private static let loadsKey = "raverse.gateway.token_loads.v1"

    /// Load buttons show unless the server said token loads are off (unknown: shown; the server still checks).
    static var tokenLoadsShown: Bool { UserDefaults.standard.object(forKey: loadsKey) as? Bool != false }

    /// The last known mode (cached on this phone), nil until known.
    static var mode: GatewayMode? { UserDefaults.standard.string(forKey: key).flatMap(GatewayMode.init(rawValue:)) }

    /// GET /wallet/config; returns the mode, or the last known one when it can't be fetched.
    @discardableResult
    static func refresh() async -> GatewayMode? {
        if let r: GatewayConfigReply = try? await WalletAPI.call("GET", "/wallet/config") {
            UserDefaults.standard.set(GatewayMode.parse(r.gateway_mode).rawValue, forKey: key)
            UserDefaults.standard.set(r.token_loads_enabled ?? false, forKey: loadsKey)
        }
        return mode
    }

    static func current() async -> GatewayMode? {
        if let mode { return mode }
        return await refresh()
    }

    static func payAction(_ mode: GatewayMode?) -> PayAction {
        switch mode {
        case .dummy: simulatedAllowed ? .simulated : .unreachable
        case .cashfree: .gateway
        // Never fall back to a simulated payment when the mode isn't known.
        case nil: .unreachable
        }
    }

    /// The "Test mode" copy: shown unless the gateway is Cashfree (and never in release builds).
    static func showsTestModeCopy(_ mode: GatewayMode?) -> Bool { simulatedAllowed && mode != .cashfree }
}

// MARK: - Test payment (no gateway yet)

enum TestPaymentPhase { case review, processing, approved }

/// Simulated gateway time, so the flow feels like a real payment.
let testPaymentProcessing: Duration = .milliseconds(1400)
/// How long "approved" shows before the confirmation screen.
let testPaymentApproved: Duration = .milliseconds(900)

/// Stand-in for a payment gateway (Android TestPaymentGateway): review → processing → approved, charging
/// nothing. The caller saves the order or booking while it shows "processing". A scrim plus a bottom panel.
struct TestPaymentGateway: View {
    let amount: Int
    let phase: TestPaymentPhase
    let onPay: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Rv.scrim.ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { if phase == .review { onCancel() } }
                .accessibilityHidden(true)
            VStack(spacing: RvSpace.l) {
                HStack(spacing: RvSpace.s) {
                    RvChip("Test mode", background: Rv.warning.opacity(0.16), color: Rv.warning)
                    Eyebrow("RAVERS.IN Pay")
                }
                Group {
                    switch phase {
                    case .review:
                        VStack(spacing: RvSpace.l) {
                            PriceText(amount: amount, style: RvType.displayL)
                            Text("Payments are simulated until a gateway is connected. Tapping Pay approves this instantly and charges nothing.")
                                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                            RvButton("PAY \(Fmt.rupees(amount))", symbol: "lock.fill", action: onPay)
                            RvButton("Cancel", variant: .ghost, height: 48, action: onCancel)
                        }
                    case .processing:
                        VStack(spacing: RvSpace.l) {
                            RvLoader(barWidth: 5, height: 36)
                            Text("PROCESSING PAYMENT…").rvStyle(RvType.eyebrow).foregroundStyle(Rv.text)
                            Text("Don't close the app.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                        }
                    case .approved:
                        VStack(spacing: RvSpace.l) {
                            Image(systemName: "checkmark").font(.system(size: 30, weight: .bold)).foregroundStyle(Rv.success)
                                .frame(width: 72, height: 72)
                                .background(Circle().fill(Rv.success.opacity(0.14)))
                                .overlay(Circle().stroke(Rv.success.opacity(0.5)))
                                .accessibilityHidden(true)
                            Text("PAYMENT APPROVED").rvStyle(RvType.displayS).foregroundStyle(Rv.text)
                            Text("Test payment · no money charged").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: phase)
            }
            .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.xl)
            .frame(maxWidth: checkoutMaxWidth)
            .background(UnevenRoundedRectangle(topLeadingRadius: RvRadius.l, topTrailingRadius: RvRadius.l).fill(Rv.surface)
                .ignoresSafeArea(edges: .bottom))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: RvRadius.l, topTrailingRadius: RvRadius.l).stroke(Rv.border)
                .ignoresSafeArea(edges: .bottom))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .transition(.opacity)
    }
}
