//
//  Font+Theme.swift
//  Raverse-ios
//
//  Brand typography, identical to Android (core/theme/Theme.kt, RvFonts):
//    Display: Bricolage Grotesque (heavy and black weights, titles)
//    Body / UI: Geist (every other weight)
//    Numbers and codes: Geist with tabular figures (no monospace face)
//    Accent: Instrument Serif italic
//  Every size scales with Dynamic Type (relativeTo:).
//

import SwiftUI

extension Font {
    private static let display = "Bricolage Grotesque"
    private static let body = "Geist"

    /// A brand font at a fixed size. Heavy and black use the display face; `.monospaced` design gives
    /// Geist with tabular figures, like Android.
    static func brand(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let relative: Font.TextStyle = size >= 28 ? .largeTitle : size >= 20 ? .title3 : size >= 15 ? .body : .footnote
        if weight == .heavy || weight == .black {
            // Bricolage tops out at ExtraBold (800); black maps to it.
            return .custom(display, size: size, relativeTo: relative).weight(weight == .black ? .heavy : .bold)
        }
        let font = Font.custom(body, size: size, relativeTo: relative).weight(weight)
        return design == .monospaced ? font.monospacedDigit() : font
    }

    /// A brand font for a system text style (size and weight follow the style, scaled by Dynamic Type).
    static func brand(_ style: Font.TextStyle) -> Font {
        let (size, weight): (CGFloat, Font.Weight) = switch style {
        case .largeTitle: (34, .bold)
        case .title: (28, .bold)
        case .title2: (22, .bold)
        case .title3: (20, .semibold)
        case .headline: (17, .semibold)
        case .subheadline: (15, .regular)
        case .callout: (16, .regular)
        case .footnote: (13, .regular)
        case .caption: (12, .regular)
        case .caption2: (11, .regular)
        default: (17, .regular)
        }
        if style == .largeTitle || style == .title {
            return .custom(display, size: size, relativeTo: style).weight(.bold)
        }
        return .custom(body, size: size, relativeTo: style).weight(weight)
    }

    /// Big display headline (Bricolage Grotesque).
    static func rvDisplay(_ size: CGFloat) -> Font { brand(size: size, weight: .black) }

    /// Body copy (Geist).
    static func rvBody(_ size: CGFloat) -> Font { brand(size: size) }

    /// Label / eyebrow / ticket text: Geist bold with tabular figures.
    static func rvMono(_ size: CGFloat) -> Font { brand(size: size, weight: .bold, design: .monospaced) }

    /// One accent word in a title (Instrument Serif italic).
    static func rvSerif(_ size: CGFloat) -> Font { .custom("Instrument Serif", size: size, relativeTo: .title) }
}
