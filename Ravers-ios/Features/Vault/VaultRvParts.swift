//
//  VaultRvParts.swift
//  Vault / Rave Tokens building blocks ported from Android (core/components/RaveTokens.kt, Ticket.kt,
//  Components.kt Chip/SelectChip/DateReadout, checkout/CheckoutShared.kt SegmentedPicker). Built on RvKit.
//

import SwiftUI
import UIKit

// MARK: - Rave Tokens copy and numbers (Android RaveTokens)

enum RaveTokens {
    static let name = "Rave Tokens"
    static let unit = "TOKENS"
    static let wallet = "RAVE TOKENS"
    static let rateNote = "1 Rave Token = ₹1"
    static let expiryNote = "Your Rave Tokens stay valid for 1 year after your last load."
    static let loadNotice = "Rave Tokens can be used at any RAVERS.IN party and in the store. They stay valid for 1 year after your last load and are not refundable."
    static let introSpendCopy = "\(rateNote). Use them at any RAVERS.IN party and in the store. They stay valid for 1 year after your last load. They can't be refunded."

    /// Indian grouping without a currency sign: 1,23,456.
    static func number(_ amount: Int) -> String { (amount < 0 ? "-" : "") + Fmt.number(abs(amount)) }
    static func unit(_ amount: Int) -> String { abs(amount) == 1 ? "TOKEN" : unit }
    /// "1,400 TOKENS" (singular "1 TOKEN").
    static func label(_ amount: Int) -> String { "\(number(amount)) \(unit(amount))" }
}

// MARK: - Dates (Android Fmt.time / Fmt.dateTime / Fmt.pattern)

enum VaultFmt {
    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_IN")
        f.dateFormat = pattern
        return f
    }
    private static let timeF = formatter("h:mm a")
    private static let dateTimeF = formatter("d MMM yyyy, h:mm a")
    private static let dayF = formatter("EEE · d MMM")
    private static let longDateF = formatter("d MMM yyyy")
    private static let dayKeyF = formatter("yyyy-MM-dd")

    static func time(_ d: Date) -> String { timeF.string(from: d).uppercased() }
    /// "24 Nov 2026, 12:11 PM"
    static func dateTime(_ d: Date) -> String {
        let s = dateTimeF.string(from: d)
        return s.replacingOccurrences(of: "am", with: "AM").replacingOccurrences(of: "pm", with: "PM")
    }
    /// "TUE · 24 NOV"
    static func day(_ d: Date) -> String { dayF.string(from: d).uppercased() }
    static func longDate(_ d: Date) -> String { longDateF.string(from: d) }
    static func dayKey(_ d: Date) -> String { dayKeyF.string(from: d) }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()
    static func parse(_ s: String) -> Date? { iso.date(from: s) ?? isoPlain.date(from: s) }
}

// MARK: - Token symbol and amount

/// The app's red "AV" mark (Android R.drawable.ic_brand_mark), from the asset catalog.
struct BrandMark: View {
    var scale: CGFloat = 1
    var body: some View {
        Image("brand-mark").resizable().scaledToFit().scaleEffect(scale).accessibilityHidden(true)
    }
}

/// The Rave Token symbol: the red "AV" mark struck on a dark coin with a red rim.
struct RaveTokenSymbol: View {
    var size: CGFloat = 20
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Rv.surface2, Rv.background], center: .center, startRadius: 0, endRadius: size / 2))
            BrandMark(scale: 1.45)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(LinearGradient(colors: [Rv.red, Rv.redDeep], startPoint: .topLeading, endPoint: .bottomTrailing),
                                       lineWidth: max(1, size / 14)))
        .accessibilityHidden(true)
    }
}

/// A Rave Token amount: coin symbol, number in `numberStyle`, unit in mono, baseline-aligned.
struct RaveTokenAmount: View {
    let amount: Int
    var numberStyle: RvTextStyle = RvType.price
    var unitStyle: RvTextStyle = RvType.monoS
    var color: Color = Rv.text
    var unitColor: Color = Rv.textMuted
    var signed = false
    var showSymbol = true

    var body: some View {
        let sign = signed && amount > 0 ? "+" : ""
        HStack(spacing: RvSpace.xs) {
            if showSymbol {
                RaveTokenSymbol(size: min(40, max(14, numberStyle.size * 0.9))).padding(.trailing, RvSpace.xxs)
            }
            HStack(alignment: .firstTextBaseline, spacing: RvSpace.xs) {
                Text(sign + RaveTokens.number(amount)).rvStyle(numberStyle).foregroundStyle(color).lineLimit(1)
                Text(RaveTokens.unit(amount)).rvStyle(unitStyle).foregroundStyle(unitColor).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sign + RaveTokens.label(amount))
    }
}

/// Vault header pill: the coin symbol and the Rave Tokens the user holds.
struct RaveTokenBalancePill: View {
    let tokens: Int
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: RvSpace.s) {
                RaveTokenSymbol(size: 28)
                RaveTokenAmount(amount: tokens, showSymbol: false)
            }
            .padding(.leading, RvSpace.xs).padding(.trailing, RvSpace.m).padding(.vertical, RvSpace.xs)
            .background(Capsule().fill(Rv.surface2))
            .overlay(Capsule().stroke(Rv.borderStrong))
            .frame(minHeight: RvSpace.touch)
            .contentShape(Capsule())
        }
        .buttonStyle(RvPressStyle())
        .accessibilityLabel("\(RaveTokens.label(tokens)). Open Rave Tokens")
    }
}

// MARK: - Chips

/// Selectable capsule (Android SelectChip): red when selected, 48pt tall.
struct VaultSelectChip: View {
    let text: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).rvStyle(RvType.label).foregroundStyle(selected ? Rv.onRed : Rv.text).lineLimit(1)
                .padding(.horizontal, RvSpace.l)
                .frame(minHeight: RvSpace.touch)
                .background(Capsule().fill(selected ? Rv.red : Rv.overlay))
                .overlay(Capsule().stroke(selected ? Rv.red : Rv.border))
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.15), value: selected)
        }
        .buttonStyle(RvPressStyle(scale: 0.95))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Date pill with a red dot (Android DateReadout): "SAT, 28 NOV · 9:00 PM".
struct VaultDateReadout: View {
    let date: Date
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Rv.red).frame(width: 6, height: 6)
            Text(Fmt.dateBadge(date)).rvStyle(RvType.monoS).foregroundStyle(Rv.text).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .overlay(Capsule().stroke(Color.white.opacity(0.14)))
    }
}

// MARK: - Segmented picker (Android SegmentedPicker)

/// Rounded dark track; the selected segment sits in a red-tinted pill; optional mono count badges.
/// Segments share the width when they fit, else the row scrolls (Android: scrollable at 4+ options).
struct VaultSegmentedPicker: View {
    let options: [String]
    let selected: Int
    var badges: [String?] = []
    let onSelect: (Int) -> Void
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(scrolling: false)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) { row(scrolling: true) }
                    .onChange(of: selected, initial: true) { _, i in
                        withAnimation(reduced ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(i, anchor: .center) }
                    }
            }
        }
        .padding(RvSpace.xs)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
    }

    private func row(scrolling: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, label in
                segment(i, label, scrolling: scrolling).id(i)
            }
        }
    }

    private func segment(_ i: Int, _ label: String, scrolling: Bool) -> some View {
        let isSelected = i == selected
        let badge = badges.indices.contains(i) ? badges[i] : nil
        return Button {
            if !isSelected {
                withAnimation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.86)) { onSelect(i) }
            }
        } label: {
            HStack(spacing: RvSpace.xs) {
                Text(label.uppercased()).rvStyle(RvType.eyebrow).foregroundStyle(isSelected ? Rv.text : Rv.textDim)
                    .lineLimit(1).fixedSize()
                if let badge {
                    Text(badge).rvStyle(RvType.monoS).foregroundStyle(isSelected ? Rv.onRed : Rv.textMuted)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, RvSpace.xs + RvSpace.xxs).padding(.vertical, RvSpace.xxs)
                        .background(Capsule().fill(isSelected ? Rv.red : Rv.surface2))
                }
            }
            .padding(.horizontal, scrolling ? RvSpace.l : RvSpace.s)
            .frame(maxWidth: scrolling ? nil : .infinity)
            .frame(height: RvSpace.touch)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: RvRadius.m - RvSpace.xs)
                        .fill(Rv.redTint)
                        .overlay(RoundedRectangle(cornerRadius: RvRadius.m - RvSpace.xs).strokeBorder(Rv.red.opacity(0.55)))
                        .matchedGeometryEffect(id: "segment", in: ns)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.96))
        .accessibilityLabel(badge.map { "\(label), \($0)" } ?? label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Ticket stub (Android TicketStub)

/// Rounded card with two semicircle notches cut where the perforation runs.
struct TicketStubShape: Shape {
    var splitY: CGFloat
    var cornerRadius: CGFloat = RvRadius.m
    var notchRadius: CGFloat = 11

    func path(in rect: CGRect) -> Path {
        let card = Path(roundedRect: rect, cornerRadius: cornerRadius)
        guard splitY > 0 else { return card }
        var notches = Path()
        notches.addEllipse(in: CGRect(x: rect.minX - notchRadius, y: splitY - notchRadius, width: notchRadius * 2, height: notchRadius * 2))
        notches.addEllipse(in: CGRect(x: rect.maxX - notchRadius, y: splitY - notchRadius, width: notchRadius * 2, height: notchRadius * 2))
        return card.subtracting(notches)
    }
}

/// A ticket stub: `top` (event, tier) above a dashed perforation, `bottom` (code, QR action) below,
/// with a 3pt accent spine down the left edge.
struct TicketStub<Top: View, Bottom: View>: View {
    var accent: Color = Rv.red
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom
    @State private var splitY: CGFloat = 0

    var body: some View {
        let shape = TicketStubShape(splitY: splitY)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) { top }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, RvSpace.xl).padding(.trailing, RvSpace.l).padding(.vertical, RvSpace.l)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { splitY = $0 }
            VStack(alignment: .leading, spacing: 0) { bottom }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, RvSpace.xl).padding(.trailing, RvSpace.l).padding(.vertical, RvSpace.m)
        }
        .background {
            ZStack(alignment: .topLeading) {
                Rv.surface
                accent.frame(width: 3)
                Path { p in
                    p.move(to: CGPoint(x: 18, y: splitY))
                    p.addLine(to: CGPoint(x: 10_000, y: splitY))
                }
                .stroke(Rv.borderStrong, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .padding(.trailing, 18)
                .clipped()
            }
        }
        .clipShape(shape)
        .overlay(shape.stroke(Rv.border))
    }
}

// MARK: - QR and images

/// QR code drawn pixel-crisp on a white quiet zone (Android QrImage).
struct VaultQrImage: View {
    let content: String
    var size: CGFloat = 220
    var label = "Entry QR code"
    var body: some View {
        Group {
            if let image = TokenQRCode.image(content) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Image(systemName: "qrcode").resizable().scaledToFit().foregroundStyle(.black)
            }
        }
        .frame(width: size, height: size)
        .padding(RvSpace.m)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Color.white))
        .accessibilityElement().accessibilityLabel(label)
    }
}

/// A product image from the asset catalog or a URL, on a Surface2 placeholder.
struct VaultImage: View {
    let name: String
    var body: some View {
        ZStack {
            Rv.surface2
            if name.hasPrefix("http"), let url = URL(string: name) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                }
            } else if UIImage(named: name) != nil {
                Image(name).resizable().scaledToFill()
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
