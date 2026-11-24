//
//  SignalBloomBackground.swift
//  The brand's living background (Android core/components/Signal.kt SignalBackground): login, age gate,
//  Partner paywall. The AGSL shader's maths drawn with Canvas gradients (no Metal toolchain needed):
//  two drifting red blooms, a half-hertz pulse and the vignette. Frozen when Reduce Motion is on.
//

import SwiftUI

struct SignalBloomBackground: View {
    var intensity: Double = 1

    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced)) { ctx in
            // Android's clock runs 0...600 s then restarts; reduced motion freezes at t = 4.
            let t = reduced ? 4 : ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600)
            Canvas { gc, size in draw(&gc, size: size, t: t) }
        }
        .background(Color(red: 0.024, green: 0.024, blue: 0.027))
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func draw(_ gc: inout GraphicsContext, size: CGSize, t: Double) {
        let h = size.height, rect = CGRect(origin: .zero, size: size)
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: size.width / 2 + x * h, y: h / 2 + y * h) }
        let c1 = point(0.22 * sin(t * 0.17), 0.42 + 0.07 * cos(t * 0.23))
        let c2 = point(-0.30 + 0.18 * cos(t * 0.11), -0.38 + 0.08 * sin(t * 0.19))
        let pulse = 0.82 + 0.18 * sin(t * .pi)

        // exp(-k r^2) sampled into gradient stops; red = (0.95, 0.02, 0.12) added to the base.
        func bloom(_ center: CGPoint, k: Double, amount: Double) {
            let reach = sqrt(4.6 / k)  // where the gaussian falls to 1 %
            let stops = (0...12).map { i -> Gradient.Stop in
                let f = Double(i) / 12, r = f * reach
                let a = amount * exp(-k * r * r)
                return .init(color: Color(red: 0.95 * a, green: 0.02 * a, blue: 0.12 * a), location: f)
            }
            var layer = gc
            layer.blendMode = .plusLighter
            layer.fill(Path(rect), with: .radialGradient(Gradient(stops: stops), center: center,
                                                         startRadius: 0, endRadius: reach * h))
        }
        bloom(c1, k: 5, amount: intensity * 0.62 * pulse)
        bloom(c2, k: 10, amount: intensity * 0.22)

        // Vignette: col *= smoothstep(1.3, 0.2, |p|), drawn as black at alpha (1 - v).
        let vStops = (0...13).map { i -> Gradient.Stop in
            let r = Double(i) / 10
            let x = min(max((r - 1.3) / (0.2 - 1.3), 0), 1)
            let v = x * x * (3 - 2 * x)
            return .init(color: .black.opacity(1 - v), location: r / 1.3)
        }
        gc.fill(Path(rect), with: .radialGradient(Gradient(stops: vStops), center: point(0, 0),
                                                  startRadius: 0, endRadius: 1.3 * h))
    }
}
