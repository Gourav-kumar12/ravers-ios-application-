//
//  Color+Theme.swift
//  Raverse-ios
//
//  The "Chrome Noir" palette — one source of truth for brand colors.
//  Use these everywhere instead of hard-coding Color(red:green:blue:) in views.
//

import SwiftUI

extension Color {
    /// App background — near-black.
    static let rvBackground = Color.black                                      // #000000 (Android Rv.Background)
    /// Slightly lifted surface (cards, fields).
    static let rvSurface    = Color(red: 0.071, green: 0.075, blue: 0.090)   // #121317
    /// Hairline borders / dividers.
    static let rvBorder     = Color.white.opacity(0.12)

    /// Primary accent — the signature red.
    static let rvRed        = Color(red: 0.949, green: 0.020, blue: 0.122)   // #F2051F (Android Rv.Red)
    /// Deep red used in gradients.
    static let rvRedDeep    = Color(red: 0.651, green: 0.020, blue: 0.051)   // #A6050D

    /// Primary text — warm bone white.
    static let rvText       = Color(red: 0.96, green: 0.949, blue: 0.918)    // #F5F2EA
    /// Muted secondary text.
    static let rvTextMuted  = Color(red: 0.769, green: 0.741, blue: 0.675)   // #C4BDAC
    /// Tertiary text.
    static let rvTextDim    = Color(red: 0.557, green: 0.537, blue: 0.490)   // #8E897D
    /// Red for text on dark (higher contrast than rvRed).
    static let rvRedText    = Color(red: 1.0, green: 0.278, blue: 0.341)     // #FF4757
    /// Raised surface.
    static let rvSurface2   = Color(red: 0.102, green: 0.106, blue: 0.129)   // #1A1B21
    static let rvSuccess    = Color(red: 0.239, green: 0.863, blue: 0.592)   // #3DDC97
    static let rvWarning    = Color(red: 1.0, green: 0.690, blue: 0.125)     // #FFB020
}
