//
//  Doorlight.swift
//  The Android "Doorlight" store design (core/theme/Doorlight.kt + core/components/door/Door.kt) in SwiftUI.
//  "The room is black and the photographs are the only light." Structure from type, space and 1pt seams;
//  buttons are dark Liquid Glass. Used by the Home store, like Android.
//

import SwiftUI

enum Dl {
    static let black = Color.black
    static let lift = Color(hex: 0x0C0C0C)
    static let lift2 = Color(hex: 0x171717)
    static let bone = Color(hex: 0xEFEAE0)
    static let bone2 = Color(hex: 0xB9B4A9)
    static let ash = Color(hex: 0x9A958B)
    static let seam = Color(hex: 0xEFEAE0).opacity(0.20)
    static let seam2 = Color(hex: 0xEFEAE0).opacity(0.34)
    static let pearl = Color(hex: 0xF4F1FF)
    static let onPearl = Color(hex: 0x111111)
    static let uv = Color(hex: 0xB9A6FF)
    static let sodium = Color(hex: 0xF2C14E)

    static let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16, s5: CGFloat = 24, s6: CGFloat = 32, s7: CGFloat = 48
    static let margin: CGFloat = 24
    static let target: CGFloat = 48
    static let topBar: CGFloat = 56
    /// Exposure of anything out of focus.
    static let dim: Double = 0.2
}

/// Doorlight type: display = Bricolage at width 75, weight 800; text = Geist.
enum DlType {
    static let xl = RvTextStyle(font: RvFontFace.display(84, weight: 800, width: 75), size: 84, lineHeight: 71, tracking: -0.02)
    static let l = RvTextStyle(font: RvFontFace.display(66, weight: 800, width: 75), size: 66, lineHeight: 57, tracking: -0.02)
    static let m = RvTextStyle(font: RvFontFace.display(46, weight: 800, width: 75), size: 46, lineHeight: 46, tracking: -0.02)
    static let s = RvTextStyle(font: RvFontFace.display(30, weight: 800, width: 75), size: 30, lineHeight: 30, tracking: -0.01)
    static let title = RvTextStyle(font: RvFontFace.body(17, .semibold), size: 17, lineHeight: 22, tracking: 0)
    static let strong = RvTextStyle(font: RvFontFace.body(15, .semibold).monospacedDigit(), size: 15, lineHeight: 20, tracking: 0)
    static let body = RvTextStyle(font: RvFontFace.body(15, .regular).monospacedDigit(), size: 15, lineHeight: 22, tracking: 0)
    static let label = RvTextStyle(font: RvFontFace.body(13, .medium).monospacedDigit(), size: 13, lineHeight: 18, tracking: 0)
    static let micro = RvTextStyle(font: RvFontFace.body(11, .semibold).monospacedDigit(), size: 11, lineHeight: 12, tracking: 0)
    static let button = RvTextStyle(font: RvFontFace.body(16, .semibold), size: 16, lineHeight: 20, tracking: 0)
}

/// 1pt hairline.
struct DlSeam: View {
    var strong = false
    var body: some View { Rectangle().fill(strong ? Dl.seam2 : Dl.seam).frame(height: 1) }
}

/// UV count badge.
struct DlBadge: View {
    let count: Int
    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)").rvStyle(DlType.micro).foregroundStyle(Dl.onPearl)
                .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
                .background(Capsule().fill(Dl.uv))
        }
    }
}

/// A 48pt icon button on a 40pt Liquid Glass disc, with an optional badge.
struct DlIconButton: View {
    let symbol: String
    let label: String
    var badge = 0
    var tint: Color = Dl.bone
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .regular)).foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .glassEffect(RvGlass.standard, in: Circle())
                .frame(width: Dl.target, height: Dl.target)
                .overlay(alignment: .topTrailing) { DlBadge(count: badge).offset(x: -2, y: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(RvGlassPressStyle())
        .accessibilityLabel(label)
        .accessibilityValue(badge > 0 ? "\(badge)" : "")
    }
}

/// Text tabs with a bone underline under the selected one (Android DlTabs).
struct DlTabs: View {
    let titles: [String]
    let selected: Int
    let onSelect: (Int) -> Void
    var body: some View {
        HStack(spacing: Dl.s5) {
            ForEach(Array(titles.enumerated()), id: \.offset) { i, t in
                Button { onSelect(i) } label: {
                    VStack(spacing: 6) {
                        Text(t).rvStyle(i == selected ? DlType.strong : DlType.body)
                            .foregroundStyle(i == selected ? Dl.bone : Dl.bone2)
                        Rectangle().fill(i == selected ? Dl.bone : .clear).frame(height: 2)
                            .frame(width: i == selected ? 18 : 0)
                    }
                    .frame(minHeight: Dl.target)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(i == selected ? .isSelected : [])
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selected)
    }
}

/// The one filled (pearl) button per screen, or its ghost sibling.
struct DlButton: View {
    let title: String
    var ghost = false
    var enabled = true
    let action: () -> Void
    init(_ title: String, ghost: Bool = false, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title; self.ghost = ghost; self.enabled = enabled; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title).rvStyle(DlType.button).foregroundStyle(ghost ? Dl.bone : Dl.onPearl)
                .frame(maxWidth: .infinity, minHeight: 56)
                .glassEffect(ghost ? RvGlass.standard : .regular.tint(Dl.pearl).interactive(), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(RvGlassPressStyle()).disabled(!enabled).opacity(enabled ? 1 : 0.4)
    }
}

extension View {
    /// Fades the bottom of a photo into black (Android `fadeBottom`).
    func dlFadeBottom(solid: CGFloat = 0.52, end: CGFloat = 0.96) -> some View {
        mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: solid),
                                    .init(color: .clear, location: end)], startPoint: .top, endPoint: .bottom))
    }

    /// Entrance: rise and fade, staggered by index (Android `dlStagger`).
    func dlStagger(_ index: Int, play: Bool) -> some View { modifier(DlStagger(index: index, play: play)) }
}

private struct DlStagger: ViewModifier {
    let index: Int
    let play: Bool
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        let on = !play || reduced || shown
        content.opacity(on ? 1 : 0).offset(y: on ? 0 : 12)
            .onAppear {
                guard play, !reduced else { return }
                withAnimation(.timingCurve(0.16, 1, 0.3, 1, duration: 0.24).delay(Double(min(index, 6)) * 0.04)) { shown = true }
            }
    }
}

/// Top scrim over a photo, so the top bar reads.
struct DlTopScrim: View {
    var height: CGFloat = 190
    var body: some View {
        LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: height).allowsHitTesting(false)
    }
}
