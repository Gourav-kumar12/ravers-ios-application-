//
//  RaveTokensIntro.swift
//  The 3-step Rave Tokens intro (Android features/wallet/RaveTokensIntro.kt): red stage-wash background,
//  three floating token coins in a red orbit, headline with a red accent word, NEXT / GET STARTED.
//

import SwiftUI

private let introSeenKey = "wallet.rave_tokens_intro_seen.v1"

private struct IntroPage { let line1: String; let accent: String; let tail: String; let body: String }

private let introPages = [
    IntroPage(line1: "Every party.", accent: "One", tail: " wallet.",
              body: "Load Rave Tokens once, then pay at every bar and food stall, and in the store, by showing a code. No cash, no cards, no queue for change."),
    IntroPage(line1: "Works with", accent: "no", tail: " signal.",
              body: "No network in the warehouse? Your phone makes the code on its own and the bar checks it."),
    IntroPage(line1: "Spend it", accent: "anywhere", tail: ".", body: RaveTokens.introSpendCopy),
]

extension View {
    /// Shows the Rave Tokens intro once, the first time the user reaches a Rave Tokens screen.
    /// Any way out (GET STARTED, Skip) counts as seen.
    func raveTokensIntroGate() -> some View { modifier(RaveTokensIntroGate()) }
}

private struct RaveTokensIntroGate: ViewModifier {
    @AppStorage(introSeenKey) private var seen = false
    @State private var show = false
    func body(content: Content) -> some View {
        content
            .onAppear { if !seen { show = true } }
            .fullScreenCover(isPresented: $show) {
                RaveTokensIntro { seen = true; show = false }
            }
    }
}

struct RaveTokensIntro: View {
    let onDone: () -> Void
    @State private var page = 0
    private var last: Bool { page == introPages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                BrandMark(scale: 1.6).frame(width: 44, height: 44)
                Text("RAVERS.IN").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                Spacer()
                PageDots(current: page, count: introPages.count)
            }
            .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.m)

            CoinStack().frame(maxWidth: .infinity, maxHeight: .infinity)

            pageText
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                    if v.translation.width < -40, page < introPages.count - 1 { withAnimation { page += 1 } }
                    if v.translation.width > 40, page > 0 { withAnimation { page -= 1 } }
                })

            VStack(spacing: RvSpace.s) {
                RvButton(last ? "GET STARTED  →" : "NEXT  →") {
                    if last { onDone() } else { withAnimation { page += 1 } }
                }
                .clipShape(Capsule())
                Button(action: onDone) {
                    Text(last ? " " : "Skip").rvStyle(RvType.label).foregroundStyle(Rv.textDim)
                        .frame(minHeight: RvSpace.touch).padding(.horizontal, RvSpace.l).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(last)
                .accessibilityLabel("Skip the intro")
                .accessibilityHidden(last)
            }
            .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.xl).padding(.bottom, RvSpace.l)
        }
        .background { IntroBackground().ignoresSafeArea() }
    }

    private var pageText: some View {
        let p = introPages[page]
        return VStack(spacing: RvSpace.m) {
            Text("\(Text(p.line1.uppercased() + "\n"))\(Text(p.accent.uppercased()).foregroundColor(Rv.red))\(Text(p.tail.uppercased()))")
                .font(RvFontFace.display(28, weight: 700)).tracking(-0.03 * 28)
                .foregroundStyle(Rv.text).multilineTextAlignment(.center).lineSpacing(0)
                .accessibilityAddTraits(.isHeader)
            Text(p.body).rvStyle(RvType.body).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                .frame(minHeight: 66, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, RvSpace.gutter)
        .id(page)
        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
        .accessibilityElement(children: .combine)
    }
}

/// Red light bleeding in from two corners, like the stage wash in the brand art.
private struct IntroBackground: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                Rv.background
                RadialGradient(colors: [Rv.red.opacity(0.55), .clear], center: .topLeading, startRadius: 0, endRadius: w * 0.75)
                RadialGradient(colors: [Rv.redDeep.opacity(0.6), .clear], center: UnitPoint(x: 1, y: 0.72),
                               startRadius: 0, endRadius: w * 0.8)
                    .frame(width: w, height: h)
            }
        }
    }
}

private struct PageDots: View {
    let current: Int
    let count: Int
    var body: some View {
        HStack(spacing: RvSpace.s) {
            ForEach(0..<count, id: \.self) { i in
                Circle().fill(i == current ? Rv.red : Rv.textDim.opacity(0.5)).frame(width: 8, height: 8)
            }
        }
        .padding(.horizontal, RvSpace.m).padding(.vertical, RvSpace.s)
        .background(Capsule().fill(Rv.surface2))
        .accessibilityElement().accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

/// Three Rave Token coins floating in a red orbit, with sparkles. Holds still under reduced motion.
private struct CoinStack: View {
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(paused: reduced)) { ctx in
            let t = reduced ? 0 : ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.8) / 4.8
            GeometryReader { g in
                let s = min(g.size.width, g.size.height)
                let bob = { (phase: Double) in CGFloat(sin(2 * .pi * (t + phase)) * 6) }
                ZStack {
                    orbit(g.size, t: t)
                    Coin(diameter: 0.40 * s, tilt: 52, spin: -14).offset(x: 0.12 * s, y: -0.30 * s + bob(0))
                    Coin(diameter: 0.46 * s, tilt: 56, spin: 8).offset(x: -0.20 * s, y: -0.04 * s + bob(0.33))
                    Coin(diameter: 0.56 * s, tilt: 50, spin: -18).offset(x: 0.14 * s, y: 0.22 * s + bob(0.66))
                }
                .frame(width: g.size.width, height: g.size.height)
            }
        }
        .accessibilityElement().accessibilityLabel("Rave Token coins")
    }

    private func orbit(_ size: CGSize, t: Double) -> some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let m = min(size.width, size.height)
            let rect = CGRect(x: -size.width * 0.46, y: -m * 0.17, width: size.width * 0.92, height: m * 0.34)
            var o = ctx
            o.translateBy(x: c.x, y: c.y)
            o.rotate(by: .degrees(-24))
            o.stroke(Path(ellipseIn: rect), with: .color(Rv.red.opacity(0.18)), lineWidth: 10)
            o.stroke(Path(ellipseIn: rect), with: .color(Rv.red.opacity(0.75)), lineWidth: 2)
            let twinkle = 0.55 + 0.45 * sin(2 * .pi * t)
            sparkle(ctx, CGPoint(x: size.width * 0.86, y: size.height * 0.1), 18, twinkle)
            sparkle(ctx, CGPoint(x: size.width * 0.14, y: size.height * 0.86), 14, 1.5 - twinkle)
            for (x, y) in [(0.18, 0.18), (0.78, 0.36), (0.08, 0.52), (0.9, 0.74), (0.7, 0.94), (0.36, 0.04)] {
                let p = CGPoint(x: size.width * x, y: size.height * y)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Rv.red))
            }
        }
    }

    private func sparkle(_ ctx: GraphicsContext, _ at: CGPoint, _ r: CGFloat, _ alpha: Double) {
        let a = min(1, max(0, alpha))
        let glow = Path(ellipseIn: CGRect(x: at.x - r * 1.4, y: at.y - r * 1.4, width: r * 2.8, height: r * 2.8))
        ctx.fill(glow, with: .radialGradient(Gradient(colors: [.white.opacity(0.35 * a), .clear]), center: at, startRadius: 0, endRadius: r * 1.4))
        var p = Path()
        p.move(to: CGPoint(x: at.x, y: at.y - r)); p.addLine(to: CGPoint(x: at.x + r * 0.12, y: at.y - r * 0.12))
        p.addLine(to: CGPoint(x: at.x + r, y: at.y)); p.addLine(to: CGPoint(x: at.x + r * 0.12, y: at.y + r * 0.12))
        p.addLine(to: CGPoint(x: at.x, y: at.y + r)); p.addLine(to: CGPoint(x: at.x - r * 0.12, y: at.y + r * 0.12))
        p.addLine(to: CGPoint(x: at.x - r, y: at.y)); p.addLine(to: CGPoint(x: at.x - r * 0.12, y: at.y - r * 0.12))
        p.closeSubpath()
        ctx.fill(p, with: .color(.white.opacity(a)))
    }
}

/// One coin: a red-rimmed dark disc with the brand mark, tipped back in 3D with a ridged edge and a red glow.
private struct Coin: View {
    let diameter: CGFloat
    let tilt: Double
    let spin: Double

    var body: some View {
        let edge = diameter * 0.075
        ZStack {
            Circle().fill(RadialGradient(colors: [Rv.red.opacity(0.55), .clear], center: .center, startRadius: 0, endRadius: diameter * 0.5))
                .scaleEffect(1.35)
            ForEach(0..<6, id: \.self) { i in
                Circle().fill(i % 2 == 0 ? Color(hex: 0x1C0A0D) : Color(hex: 0x2A0E12))
                    .overlay(Circle().stroke(Rv.red.opacity(0.35), lineWidth: 1))
                    .offset(y: edge * CGFloat(6 - i) / 6)
            }
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(hex: 0x26262C), Color(hex: 0x09090B)], center: .center,
                                             startRadius: 0, endRadius: diameter / 2))
                Circle().strokeBorder(LinearGradient(colors: [Rv.red, .white.opacity(0.7), Rv.redDeep],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: diameter * 0.03)
                Circle().stroke(.white.opacity(0.12), lineWidth: 1).padding(diameter * 0.07)
                BrandMark(scale: 1.5).padding(diameter * 0.07)
            }
        }
        .frame(width: diameter, height: diameter)
        .rotation3DEffect(.degrees(tilt), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
        .rotationEffect(.degrees(spin))
    }
}
