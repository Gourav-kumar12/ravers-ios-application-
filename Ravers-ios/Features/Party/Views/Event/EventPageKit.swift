//
//  EventPageKit.swift
//  Small pieces the event page needs that the shared kit doesn't have (Android TicketStub, DateReadout,
//  QrImage, RvFrostedBar). Prefixed so they never clash with other screens.
//

import CoreImage.CIFilterBuiltins
import SwiftUI

enum EventFmt {
    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Kolkata")
        f.dateFormat = pattern
        return f
    }
    private static let badge = formatter("EEE, d MMM")
    private static let clock = formatter("h:mm a")
    private static let stamp = formatter("d MMM yyyy, h:mm a")
    /// "SAT, 8 AUG"
    static func dateBadge(_ d: Date) -> String { badge.string(from: d).uppercased() }
    /// "9:00 PM"
    static func time(_ d: Date) -> String { clock.string(from: d) }
    /// "8 Aug 2026, 9:00 PM"
    static func dateTime(_ d: Date) -> String { stamp.string(from: d) }
}

/// "● SAT, 8 AUG" mono readout pill.
struct EventDateReadout: View {
    let date: Date
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Rv.red).frame(width: 6, height: 6)
            Text(EventFmt.dateBadge(date)).rvStyle(RvType.monoS).foregroundStyle(Rv.text)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .overlay(Capsule().stroke(Color.white.opacity(0.14)))
        .accessibilityElement(children: .combine)
    }
}

/// Rounded card with two semicircle notches cut where the perforation runs.
struct EventTicketShape: Shape {
    var corner: CGFloat = RvRadius.m
    var notch: CGFloat = 11
    var fraction: CGFloat
    func path(in rect: CGRect) -> Path {
        let card = Path(roundedRect: rect, cornerRadius: corner)
        let y = rect.minY + rect.height * fraction
        var notches = Path()
        notches.addEllipse(in: CGRect(x: rect.minX - notch, y: y - notch, width: notch * 2, height: notch * 2))
        notches.addEllipse(in: CGRect(x: rect.maxX - notch, y: y - notch, width: notch * 2, height: notch * 2))
        return card.subtracting(notches)
    }
}

/// A ticket stub: `top` above a dashed perforation, `bottom` below (Android TicketStub).
struct EventTicketStub<Top: View, Bottom: View>: View {
    var splitFraction: CGFloat = 0.68
    var accent: Color = Rv.red
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom

    var body: some View {
        let shape = EventTicketShape(fraction: splitFraction)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) { top }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, RvSpace.xl).padding(.trailing, RvSpace.l).padding(.vertical, RvSpace.l)
            Color.clear.frame(height: 1)
            VStack(alignment: .leading, spacing: 0) { bottom }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, RvSpace.xl).padding(.trailing, RvSpace.l).padding(.vertical, RvSpace.m)
        }
        .background {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Rv.surface
                    Rectangle().fill(accent).frame(width: 3)
                    Path { p in
                        let y = geo.size.height * splitFraction
                        p.move(to: CGPoint(x: 18, y: y)); p.addLine(to: CGPoint(x: geo.size.width - 18, y: y))
                    }
                    .stroke(Rv.borderStrong, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                }
            }
        }
        .clipShape(shape)
        .overlay(shape.stroke(Rv.border))
    }
}

/// QR code drawn pixel-crisp on a white quiet zone (Android QrImage).
struct EventQrImage: View {
    let content: String
    var size: CGFloat = 220
    var label = "Entry QR code"

    private var image: UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage,
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Color.white
            }
        }
        .frame(width: size, height: size)
        .padding(RvSpace.m)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Color.white))
        .accessibilityLabel(label)
    }
}

/// The frosted bottom bar with a hairline on top (Android RvFrostedBar).
struct EventFrostedBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial)
            .background(Rv.background.opacity(0.55))
            .overlay(alignment: .top) { Rectangle().fill(Rv.border).frame(height: 1) }
    }
}
