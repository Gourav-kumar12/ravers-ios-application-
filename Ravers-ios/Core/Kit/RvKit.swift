//
//  RvKit.swift
//  The Android "Rv" design system (core/theme/Theme.kt + core/components/*.kt) ported to SwiftUI, one to one.
//  Every iOS screen that mirrors an Android screen builds from these, so the two apps look the same.
//  Only the bottom tab bar stays iOS (Liquid Glass).
//

import CoreText
import SwiftUI
import UIKit

// MARK: - Tokens (Rv, RvSpace, RvRadius)

enum Rv {
    static let background = Color.black
    static let surface0 = Color(hex: 0x0C0D10)
    static let surface = Color(hex: 0x121317)
    static let surface2 = Color(hex: 0x1A1B21)
    static let overlay = Color.white.opacity(0.06)
    static let glass = Color(hex: 0x0B0B0E).opacity(0.78)
    static let border = Color.white.opacity(0.12)
    static let hairline = Color.white.opacity(0.07)
    static let borderStrong = Color.white.opacity(0.22)
    static let red = Color(hex: 0xF2051F)
    static let redText = Color(hex: 0xFF4757)
    static let redDeep = Color(hex: 0xA6050D)
    static let redTint = Color(hex: 0xF2051F).opacity(0.14)
    static let onRed = Color.white
    static let text = Color(hex: 0xF5F2EA)
    static let textMuted = Color(hex: 0xC4BDAC)
    static let textDim = Color(hex: 0x8E897D)
    static let success = Color(hex: 0x3DDC97)
    static let warning = Color(hex: 0xFFB020)
    static let scrim = Color.black.opacity(0.62)

    static let redCTA = LinearGradient(colors: [red, redDeep], startPoint: .leading, endPoint: .trailing)
    static let backgroundGradient = LinearGradient(colors: [.black, Color(hex: 0x40050A), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let imageScrim = LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.45), location: 0.7),
                                                   .init(color: .black.opacity(0.92), location: 1)], startPoint: .top, endPoint: .bottom)
    static let fallback = LinearGradient(colors: [redDeep, .black], startPoint: .topTrailing, endPoint: .bottomLeading)
}

enum RvSpace {
    static let xxs: CGFloat = 2, xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16
    static let xl: CGFloat = 24, xxl: CGFloat = 32, xxxl: CGFloat = 48
    static let gutter: CGFloat = 18, touch: CGFloat = 48
}

enum RvRadius {
    static let xs: CGFloat = 4, s: CGFloat = 10, m: CGFloat = 16, l: CGFloat = 24
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: alpha)
    }
}

// MARK: - Type (RvType)

/// A text style: font, line height and tracking (em), applied with `.rvStyle(_:)`.
struct RvTextStyle {
    let font: Font
    let size: CGFloat
    let lineHeight: CGFloat
    let tracking: CGFloat   // em
}

enum RvFontFace {
    /// Bricolage Grotesque at a weight, optionally narrowed (Doorlight uses width 75).
    static func display(_ size: CGFloat, weight: CGFloat, width: CGFloat = 100) -> Font {
        let desc = UIFontDescriptor(fontAttributes: [.family: "Bricolage Grotesque"])
            .addingAttributes([UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String):
                                [2003265652: weight, 2003072104: width, 1869640570: 96]])  // wght, wdth, opsz
        return Font(UIFont(descriptor: desc, size: UIFontMetrics(forTextStyle: .title1).scaledValue(for: size)))
    }

    static func body(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        .custom("Geist", size: size, relativeTo: size >= 17 ? .body : .footnote).weight(weight)
    }
}

enum RvType {
    static let displayXL = RvTextStyle(font: RvFontFace.display(44, weight: 800), size: 44, lineHeight: 44, tracking: -0.045)
    static let displayL = RvTextStyle(font: RvFontFace.display(36, weight: 800), size: 36, lineHeight: 37, tracking: -0.04)
    static let displayM = RvTextStyle(font: RvFontFace.display(26, weight: 700), size: 26, lineHeight: 28, tracking: -0.03)
    static let displayS = RvTextStyle(font: RvFontFace.display(20, weight: 600), size: 20, lineHeight: 24, tracking: -0.02)
    static let titleL = RvTextStyle(font: RvFontFace.display(22, weight: 600), size: 22, lineHeight: 26, tracking: -0.025)
    static let titleM = RvTextStyle(font: RvFontFace.body(17, .semibold), size: 17, lineHeight: 22, tracking: -0.01)
    static let titleS = RvTextStyle(font: RvFontFace.body(15, .semibold), size: 15, lineHeight: 20, tracking: 0)
    static let body = RvTextStyle(font: RvFontFace.body(15, .regular), size: 15, lineHeight: 22, tracking: 0)
    static let bodyS = RvTextStyle(font: RvFontFace.body(13, .regular), size: 13, lineHeight: 18, tracking: 0)
    static let label = RvTextStyle(font: RvFontFace.body(13, .medium), size: 13, lineHeight: 16, tracking: 0)
    static let button = RvTextStyle(font: RvFontFace.body(16, .semibold), size: 16, lineHeight: 20, tracking: -0.01)
    static let eyebrow = RvTextStyle(font: RvFontFace.body(13, .medium), size: 13, lineHeight: 16, tracking: 0)
    static let mono = RvTextStyle(font: RvFontFace.body(13, .medium).monospacedDigit(), size: 13, lineHeight: 18, tracking: 0)
    static let monoS = RvTextStyle(font: RvFontFace.body(12, .semibold).monospacedDigit(), size: 12, lineHeight: 15, tracking: 0)
    static let price = RvTextStyle(font: RvFontFace.body(15, .semibold).monospacedDigit(), size: 15, lineHeight: 18, tracking: 0)
    static let readoutL = RvTextStyle(font: RvFontFace.display(30, weight: 700).monospacedDigit(), size: 30, lineHeight: 32, tracking: -0.03)
    static let readoutM = RvTextStyle(font: RvFontFace.display(22, weight: 700).monospacedDigit(), size: 22, lineHeight: 24, tracking: -0.02)
}

extension View {
    /// Applies an RvType / DlType style (font, tracking, line spacing).
    func rvStyle(_ s: RvTextStyle) -> some View {
        self.font(s.font)
            .tracking(s.tracking * s.size)
            .lineSpacing(max(0, s.lineHeight - s.size * 1.2))
    }
}

// MARK: - Press feedback (Android `pressable`)

struct RvPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Liquid Glass (iOS 26)

/// The app's Liquid Glass recipes. Every shared button uses these, so the look changes in one place.
enum RvGlass {
    /// Main call to action: red-tinted glass, keeps the brand red.
    static let primary: Glass = .regular.tint(Rv.red).interactive()
    /// Secondary actions and icon buttons: clear dark glass.
    static let standard: Glass = .regular.interactive()
    /// Destructive actions: clear glass with a faint red tint (the label is red).
    static let destructive: Glass = .regular.tint(Rv.red.opacity(0.22)).interactive()
    /// Black tint strength for the floating dark glass panel, so text on it stays readable over photos.
    static let panelLift: Double = 0.35
}

extension View {
    /// A floating dark Liquid Glass panel, inset from the screen edges with the page visible beneath it.
    func rvGlassPanel(maxWidth: CGFloat = 560) -> some View {
        self
            .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
            .frame(maxWidth: maxWidth)
            .glassEffect(.regular.tint(.black.opacity(RvGlass.panelLift)),
                         in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .padding(.horizontal, RvSpace.s)
            .padding(.bottom, RvSpace.xs)
            .frame(maxWidth: .infinity)
    }
}

/// For buttons whose label carries `.glassEffect(... .interactive())`: the glass itself flexes on touch,
/// so the style only dims the label a touch instead of scaling it.
struct RvGlassPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Buttons

enum RvButtonVariant { case primary, secondary, ghost, destructive }

/// The app's button (Android RvButton): a Liquid Glass capsule, red-tinted for primary.
struct RvButton: View {
    let title: String
    var variant: RvButtonVariant = .primary
    var enabled = true
    var loading = false
    var symbol: String? = nil
    var height: CGFloat = 56
    let action: () -> Void

    init(_ title: String, variant: RvButtonVariant = .primary, enabled: Bool = true, loading: Bool = false,
         symbol: String? = nil, height: CGFloat = 56, action: @escaping () -> Void) {
        self.title = title; self.variant = variant; self.enabled = enabled; self.loading = loading
        self.symbol = symbol; self.height = height; self.action = action
    }

    private var content: Color {
        switch variant { case .primary: Rv.onRed; case .secondary, .ghost: Rv.text; case .destructive: Rv.redText }
    }

    private var glass: Glass {
        switch variant {
        case .primary: RvGlass.primary
        case .secondary, .ghost: RvGlass.standard
        case .destructive: RvGlass.destructive
        }
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if loading {
                    RvLoader(color: content, barWidth: 3, height: 18)
                } else {
                    HStack(spacing: RvSpace.s) {
                        if let symbol { Image(systemName: symbol).font(.system(size: 16, weight: .semibold)) }
                        Text(title).rvStyle(RvType.button).lineLimit(1)
                    }
                    .foregroundStyle(content)
                }
            }
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .glassEffect(glass, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(RvGlassPressStyle())
        .disabled(!enabled || loading)
        .opacity(enabled || loading ? 1 : 0.4)
        .accessibilityLabel(title)
        .accessibilityValue(loading ? "Working" : "")
    }
}

/// Round Liquid Glass icon button with a 48pt touch target (Android CircleIconButton).
/// `background` is kept for older call sites; glass replaces the fill (it reads over photos on its own).
struct CircleIconButton: View {
    let symbol: String
    var size: CGFloat = 40
    var iconSize: CGFloat = 18
    var tint: Color = Rv.text
    var background: Color = Rv.overlay
    var label: String
    let action: () -> Void

    init(_ symbol: String, label: String, size: CGFloat = 40, iconSize: CGFloat = 18, tint: Color = Rv.text,
         background: Color = Rv.overlay, action: @escaping () -> Void) {
        self.symbol = symbol; self.label = label; self.size = size; self.iconSize = iconSize
        self.tint = tint; self.background = background; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .glassEffect(RvGlass.standard, in: Circle())
                .frame(width: max(size, RvSpace.touch), height: max(size, RvSpace.touch))
                .contentShape(Rectangle())
        }
        .buttonStyle(RvGlassPressStyle())
        .accessibilityLabel(label)
    }
}

/// The back button used by every pushed screen.
struct RvBackButton: View {
    var overImage = false
    let action: () -> Void
    var body: some View {
        CircleIconButton("arrow.left", label: "Back", background: overImage ? .black.opacity(0.45) : Rv.overlay, action: action)
    }
}

/// Inline text action ("Edit", "Resend code") with a 48pt hit area.
struct TextAction: View {
    let text: String
    var color: Color = Rv.redText
    var enabled = true
    let action: () -> Void
    init(_ text: String, color: Color = Rv.redText, enabled: Bool = true, action: @escaping () -> Void) {
        self.text = text; self.color = color; self.enabled = enabled; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(text).rvStyle(RvType.label).foregroundStyle(color)
                .frame(minHeight: RvSpace.touch).padding(.horizontal, RvSpace.xs).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4)
    }
}

// MARK: - Headers and structure

/// Tab-root header: optional red eyebrow over the uppercase display title, trailing controls on the right.
struct TabHeader<Trailing: View>: View {
    let title: String
    var eyebrow: String? = nil
    @ViewBuilder var trailing: Trailing

    init(_ title: String, eyebrow: String? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.eyebrow = eyebrow; self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                if let eyebrow { Eyebrow(eyebrow, color: Rv.redText) }
                Text(title.uppercased()).rvStyle(RvType.displayL).foregroundStyle(Rv.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            HStack { trailing }
        }
        .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.m).padding(.bottom, RvSpace.l)
    }
}

/// Top bar for pushed screens: back button, optional title, trailing actions.
struct RvTopBar<Actions: View>: View {
    var title: String? = nil
    var overImage = false
    let onBack: (() -> Void)?
    @ViewBuilder var actions: Actions

    init(_ title: String? = nil, overImage: Bool = false, onBack: (() -> Void)?, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title; self.overImage = overImage; self.onBack = onBack; self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 0) {
            if let onBack { RvBackButton(overImage: overImage, action: onBack) }
            if let title {
                Text(title).rvStyle(RvType.titleM).foregroundStyle(Rv.text).lineLimit(1)
                    .padding(.horizontal, RvSpace.s).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            HStack { actions }
        }
        .frame(minHeight: 56)
        .padding(.horizontal, RvSpace.gutter - RvSpace.xs - 4)
    }
}

/// Uppercase label, the brand's "frequency readout" voice.
struct Eyebrow: View {
    let text: String
    var color: Color = Rv.textMuted
    init(_ text: String, color: Color = Rv.textMuted) { self.text = text; self.color = color }
    var body: some View {
        Text(text.uppercased()).rvStyle(RvType.eyebrow).foregroundStyle(color).lineLimit(1)
    }
}

/// Section title with the red tick and an optional trailing action.
struct SectionHeader: View {
    let title: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil
    init(_ title: String, action: String? = nil, onAction: (() -> Void)? = nil) {
        self.title = title; self.action = action; self.onAction = onAction
    }
    var body: some View {
        HStack(spacing: RvSpace.s) {
            Rectangle().fill(Rv.red).frame(width: 3, height: 12)
            Eyebrow(title, color: Rv.text)
            Spacer(minLength: 0)
            if let action, let onAction { TextAction(action.uppercased(), color: Rv.textMuted, action: onAction) }
        }
        .frame(minHeight: 32)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// Hairline divider.
struct RvDivider: View {
    var body: some View { Rectangle().fill(Rv.hairline).frame(height: 1) }
}

/// Surface card with a hairline border (Android RvCard).
struct RvCard<Content: View>: View {
    var padding: CGFloat = RvSpace.l
    var radius: CGFloat = RvRadius.m
    var color: Color = Rv.surface
    /// Liquid Glass instead of the flat fill (`color` is then ignored).
    var glass = true
    @ViewBuilder var content: Content
    init(padding: CGFloat = RvSpace.l, radius: CGFloat = RvRadius.m, color: Color = Rv.surface, glass: Bool = true,
         @ViewBuilder content: () -> Content) {
        self.padding = padding; self.radius = radius; self.color = color; self.glass = glass; self.content = content()
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if glass {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular.tint(color.opacity(0.55)), in: shape)
                .overlay(shape.stroke(Rv.hairline))
        } else {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(color))
                .overlay(shape.stroke(Rv.hairline))
        }
    }
}

/// Rupee price with an optional struck compare-at price.
struct PriceText: View {
    let amount: Int
    var compareAt: Int? = nil
    var style: RvTextStyle = RvType.price
    var color: Color = Rv.text
    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: RvSpace.s) {
            Text(Fmt.rupees(amount)).rvStyle(style).foregroundStyle(color)
            if let c = compareAt, c > amount {
                Text(Fmt.rupees(c)).rvStyle(RvType.mono).strikethrough().foregroundStyle(Rv.textDim)
                    .accessibilityLabel("was \(Fmt.rupees(c))")
            }
        }
    }
}

/// Small translucent capsule label (genres, statuses).
struct RvChip: View {
    let text: String
    var background: Color = Rv.surface2.opacity(0.84)
    var color: Color = Rv.text
    init(_ text: String, background: Color = Rv.surface2.opacity(0.84), color: Color = Rv.text) {
        self.text = text; self.background = background; self.color = color
    }
    var body: some View {
        Text(text.uppercased()).rvStyle(RvType.monoS).foregroundStyle(color).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(background))
    }
}

// MARK: - States

/// The brand loader: five equaliser bars pumping out of phase.
struct RvLoader: View {
    var color: Color = Rv.red
    var barWidth: CGFloat = 4
    var height: CGFloat = 28
    var bars = 5
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(paused: reduced)) { ctx in
            let p = reduced ? 0.35 : ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            HStack(spacing: barWidth * 0.75) {
                ForEach(0..<bars, id: \.self) { i in
                    let wave = sin((p + Double(i) / Double(bars)) * 2 * .pi)
                    Capsule().fill(color).frame(width: barWidth, height: height)
                        .scaleEffect(y: 0.3 + 0.7 * (0.5 + 0.5 * wave))
                }
            }
            .frame(height: height)
        }
        .accessibilityLabel("Loading")
    }
}

/// Shimmering placeholder block.
struct RvSkeleton: View {
    var radius: CGFloat = RvRadius.s
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        TimelineView(.animation(paused: reduced)) { ctx in
            let x = reduced ? -1 : -1 + 3 * ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.3) / 1.3
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: radius).fill(Rv.surface)
                    .overlay(LinearGradient(colors: [.clear, .white.opacity(0.05), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.5).offset(x: geo.size.width * x))
                    .clipShape(RoundedRectangle(cornerRadius: radius))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Centered empty state: red-tinted icon disc, uppercase title, message, optional secondary button.
struct RvEmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: RvSpace.m) {
            Image(systemName: symbol).font(.system(size: 24, weight: .semibold)).foregroundStyle(Rv.red)
                .frame(width: 64, height: 64)
                .background(Circle().fill(Rv.redTint)).overlay(Circle().stroke(Rv.red.opacity(0.35)))
            Text(title.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text).multilineTextAlignment(.center)
            Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
            if let actionTitle, let onAction {
                RvButton(actionTitle, variant: .secondary, height: 48, action: onAction).padding(.top, RvSpace.s)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, RvSpace.xl).padding(.vertical, RvSpace.xxl)
    }
}

/// Error state with retry ("Signal lost").
struct RvErrorState: View {
    let message: String
    var title = "Signal lost"
    var onRetry: (() -> Void)? = nil
    var body: some View {
        RvEmptyState(symbol: "wifi.slash", title: title, message: message,
                     actionTitle: onRetry == nil ? nil : "Try again", onAction: onRetry)
    }
}

/// Inline banner for non-blocking problems.
struct RvBanner: View {
    let message: String
    var symbol = "exclamationmark.triangle"
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: RvSpace.s) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Rv.warning)
            Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            Spacer(minLength: 0)
            if let actionTitle, let onAction { TextAction(actionTitle, action: onAction) }
        }
        .padding(.horizontal, RvSpace.m).padding(.vertical, RvSpace.s)
        .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.warning.opacity(0.35)))
    }
}

// MARK: - Formatting (Android Fmt)

enum Fmt {
    private static let indian: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_IN")
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()
    static func number(_ n: Int) -> String { indian.string(from: NSNumber(value: n)) ?? "\(n)" }
    /// "₹1,23,456"; negatives read "-₹500" like Android.
    static func rupees(_ n: Int) -> String { (n < 0 ? "-₹" : "₹") + number(abs(n)) }

    private static let badgeFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_IN"); f.dateFormat = "EEE, d MMM · h:mm a"; return f
    }()
    /// "SAT, 28 NOV · 9:00 PM"
    static func dateBadge(_ d: Date) -> String { badgeFormatter.string(from: d).uppercased() }
}
