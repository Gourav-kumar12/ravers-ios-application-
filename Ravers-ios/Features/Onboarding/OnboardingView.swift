//
//  OnboardingView.swift
//  First-launch welcome, shown once before sign-up: two swipeable pages.
//    1. Parties & tickets: a fan of tickets that deals out, a scanning QR strip and a search pill that types.
//    2. Community: crews, carpools, extra tickets and lost & found orbiting a pulsing crew.
//  RootView shows it while `onboarding.seen` is false. Reduce Motion keeps everything still.
//

import SwiftUI

struct OnboardingView: View {
    let onDone: () -> Void

    @State private var page: Int?

    init(startPage: Int = 0, onDone: @escaping () -> Void) {
        self.onDone = onDone
        _page = State(initialValue: startPage)
    }
    private let pageCount = 2
    private var current: Int { page ?? 0 }

    var body: some View {
        ZStack {
            SignalBloomBackground(intensity: 0.75)
            VStack(spacing: 0) {
                topBar
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        OnboardingPage(
                            index: 0, active: current == 0,
                            eyebrow: "Parties & tickets",
                            title: "Find your\nnext night.",
                            subtitle: "Every rave in your city, one search away. Book in seconds and your ticket waits in your Vault.",
                            points: [
                                ("magnifyingglass", "Search by party, artist, venue or genre"),
                                ("qrcode", "QR tickets that scan straight in at the door"),
                                ("bookmark.fill", "Save parties and never miss a drop"),
                            ]
                        ) { TicketFanHero(active: current == 0) }
                        .containerRelativeFrame(.horizontal)
                        .id(0)

                        OnboardingPage(
                            index: 1, active: current == 1,
                            eyebrow: "Community",
                            title: "Never rave\nalone.",
                            subtitle: "Meet the people going to the same party. Everything updates live, the moment it happens.",
                            points: [
                                ("person.3.fill", "Start a crew and chat in real time"),
                                ("car.fill", "Carpool or plan the trip together"),
                                ("ticket.fill", "Pass on extra tickets, 18+ only"),
                            ]
                        ) { CommunityOrbitHero(active: current == 1) }
                        .containerRelativeFrame(.horizontal)
                        .id(1)
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $page)
                .scrollIndicators(.hidden)

                bottomBar
            }
        }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.selection, trigger: current)
        .task {
            // Starting past page one (previews): jump once the pages have been laid out.
            guard let start = page, start > 0 else { return }
            page = 0
            try? await Task.sleep(for: .milliseconds(50))
            page = start
        }
    }

    private var topBar: some View {
        HStack {
            AuthWordmark(width: 116)
            Spacer()
            Button("Skip", action: onDone)
                .rvStyle(RvType.label)
                .foregroundStyle(Rv.textMuted)
                .padding(.horizontal, RvSpace.l)
                .frame(minHeight: 36)
                .glassEffect(RvGlass.standard, in: Capsule())
                .opacity(current < pageCount - 1 ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: current)
                .accessibilityHidden(current == pageCount - 1)
        }
        .padding(.horizontal, RvSpace.xl)
        .padding(.top, RvSpace.s)
    }

    private var bottomBar: some View {
        VStack(spacing: RvSpace.l) {
            HStack(spacing: 6) {
                ForEach(0..<pageCount, id: \.self) { i in
                    Capsule()
                        .fill(i == current ? Rv.red : Color.white.opacity(0.25))
                        .frame(width: i == current ? 26 : 8, height: 8)
                }
            }
            .animation(.spring(duration: 0.35, bounce: 0.3), value: current)
            .accessibilityElement()
            .accessibilityLabel("Page \(current + 1) of \(pageCount)")

            PrimaryButton(title: current < pageCount - 1 ? "NEXT" : "GET STARTED") {
                if current < pageCount - 1 {
                    withAnimation(.smooth(duration: 0.45)) { page = current + 1 }
                } else {
                    onDone()
                }
            }
        }
        .padding(.horizontal, RvSpace.xl)
        .padding(.bottom, RvSpace.l)
    }
}

// MARK: - Page

private struct OnboardingPage<Hero: View>: View {
    let index: Int
    let active: Bool
    let eyebrow: String
    let title: String
    let subtitle: String
    let points: [(icon: String, text: String)]
    @ViewBuilder var hero: () -> Hero

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var shown = false

    var body: some View {
        // Short phones (SE): drop the subtitle so the animation keeps its room.
        ViewThatFits(in: .vertical) {
            content(subtitle: true, minHero: 300)
            content(subtitle: false, minHero: 170)
            content(subtitle: false, minHero: 0)
        }
        .onChange(of: active, initial: true) { _, isActive in
            // Replay the text cascade every time the page comes into view.
            if isActive {
                shown = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    shown = true
                }
            }
        }
    }

    private func content(subtitle showSubtitle: Bool, minHero: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            hero()
                .frame(minHeight: minHero)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                    content
                        .offset(x: phase.value * 90)
                        .scaleEffect(1 - abs(phase.value) * 0.12)
                        .opacity(1 - abs(phase.value) * 0.6)
                }

            VStack(alignment: .leading, spacing: RvSpace.m) {
                Eyebrow(eyebrow, color: Rv.red)
                    .reveal(shown, step: 0, reduced: reduced)
                VStack(alignment: .leading, spacing: -8) {
                    ForEach(Array(title.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                        Text(line).rvStyle(RvType.displayL).foregroundStyle(Rv.text)
                    }
                }
                .reveal(shown, step: 1, reduced: reduced)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                if showSubtitle {
                    Text(subtitle)
                        .rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .reveal(shown, step: 2, reduced: reduced)
                }

                VStack(alignment: .leading, spacing: RvSpace.s) {
                    ForEach(Array(points.enumerated()), id: \.offset) { i, point in
                        HStack(spacing: RvSpace.m) {
                            Image(systemName: point.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Rv.redText)
                                .frame(width: 30, height: 30)
                                .background(Rv.redTint, in: Circle())
                            Text(point.text)
                                .rvStyle(RvType.label).foregroundStyle(Rv.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .reveal(shown, step: 3 + i, reduced: reduced)
                    }
                }
                .padding(.top, RvSpace.xs)
            }
            .padding(.horizontal, RvSpace.xl)
            .padding(.bottom, RvSpace.l)
            .layoutPriority(1)
        }
    }
}

private extension View {
    /// Fades and lifts a line in, one step after another.
    func reveal(_ shown: Bool, step: Int, reduced: Bool) -> some View {
        self
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduced ? 0 : 18)
            .animation(reduced ? .easeOut(duration: 0.2)
                       : .spring(duration: 0.55, bounce: 0.25).delay(Double(step) * 0.07),
                       value: shown)
    }
}

// MARK: - Page 1 hero: tickets

private struct TicketFanHero: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var dealt = false

    private let tickets: [(image: String, title: String, when: String, price: String)] = [
        ("party-2", "WAREHOUSE 09", "FRI · 10 PM", "₹999"),
        ("party-1", "DEEP SIGNAL", "SAT · 9 PM", "₹1,499"),
        ("party-3", "NIGHT SHIFT", "SUN · 6 PM", "₹799"),
    ]

    var body: some View {
        GeometryReader { geo in
            // Designed at 380 x 420 points; shrink to fit smaller phones.
            let scale = min(1, geo.size.height / 420, geo.size.width / 380)
            VStack(spacing: 22) {
                TypingSearchPill(active: active)
                    .opacity(dealt ? 1 : 0)
                    .offset(y: dealt ? 0 : -12)

                ZStack {
                    ForEach(Array(tickets.enumerated()), id: \.offset) { i, t in
                        let side = Double(i - 1)
                        TicketCard(image: t.image, title: t.title, when: t.when, price: t.price, scanning: i == 1 && active)
                            .rotationEffect(.degrees(dealt ? side * 11 : 0), anchor: .bottom)
                            .offset(x: dealt ? side * 82 : 0, y: dealt ? abs(side) * 22 : 40)
                            .opacity(dealt || i == 1 ? 1 : 0)
                            .zIndex(i == 1 ? 2 : 0)
                    }
                    FloatingChip(icon: "flame.fill", text: "Selling fast", tint: Rv.warning, active: active, delay: 0)
                        .offset(x: -112, y: -150)
                        .opacity(dealt ? 1 : 0)
                        .zIndex(3)
                    FloatingChip(icon: "checkmark.seal.fill", text: "In your Vault", tint: Rv.success, active: active, delay: 0.7)
                        .offset(x: 0, y: 172)
                        .opacity(dealt ? 1 : 0)
                        .zIndex(3)
                }
                .frame(height: 320)
            }
            .frame(width: 380, height: 420)
            .scaleEffect(scale)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
        .onChange(of: active, initial: true) { _, isActive in
            if reduced { dealt = true; return }
            if isActive {
                dealt = false
                withAnimation(.spring(duration: 0.85, bounce: 0.38).delay(0.2)) { dealt = true }
            }
        }
    }
}

private struct TicketCard: View {
    let image: String
    let title: String
    let when: String
    let price: String
    let scanning: Bool

    private let width: CGFloat = 176
    private let imageHeight: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(width: width, height: imageHeight)
                .overlay { Image(image).resizable().scaledToFill() }
                .overlay(alignment: .topTrailing) {
                    Text(price)
                        .rvStyle(RvType.monoS).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Rv.red, in: Capsule())
                        .padding(8)
                }
                .clipped()

            Line()
                .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .foregroundStyle(Color.white.opacity(0.25))
                .frame(height: 1)
                .padding(.horizontal, 14)

            VStack(alignment: .leading, spacing: 4) {
                Text(title).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                Text(when).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                Barcode(scanning: scanning)
                    .frame(height: 26)
                    .padding(.top, 4)
            }
            .padding(12)
        }
        .frame(width: width)
        .background(Rv.surface2)
        .clipShape(TicketShape(notchY: imageHeight), style: FillStyle(eoFill: true))
        .overlay(TicketShape(notchY: imageHeight).stroke(Rv.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 18, y: 12)
    }
}

/// A rounded card with a half-circle bite out of each side at the tear line.
private struct TicketShape: Shape {
    var notchY: CGFloat
    var radius: CGFloat = 9
    var corner: CGFloat = 18

    func path(in rect: CGRect) -> Path {
        var p = Path(roundedRect: rect, cornerRadius: corner)
        p.addEllipse(in: CGRect(x: rect.minX - radius, y: notchY - radius, width: radius * 2, height: radius * 2))
        p.addEllipse(in: CGRect(x: rect.maxX - radius, y: notchY - radius, width: radius * 2, height: radius * 2))
        return p
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: rect.minX, y: rect.midY)); p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
    }
}

/// A barcode with a red scan line sweeping across it.
private struct Barcode: View {
    let scanning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let bars: [CGFloat] = [2, 1, 3, 1, 1, 2, 4, 1, 2, 1, 3, 2, 1, 1, 3, 1, 2, 4, 1, 2, 1, 1, 3, 1, 2, 2, 1, 3]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, w in
                Rectangle().fill(Rv.textMuted).frame(width: w)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            if scanning && !reduced {
                GeometryReader { geo in
                    PhaseAnimator([false, true]) { right in
                        Rectangle()
                            .fill(LinearGradient(colors: [.clear, Rv.red, .clear], startPoint: .leading, endPoint: .trailing))
                            .frame(width: 18)
                            .shadow(color: Rv.red, radius: 6)
                            .offset(x: right ? geo.size.width - 18 : 0)
                    } animation: { _ in .easeInOut(duration: 1.1) }
                }
            }
        }
        .clipped()
    }
}

/// The party search, typing its own examples.
private struct TypingSearchPill: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var typed = ""
    private let examples = ["techno this weekend", "warehouse parties", "house in Mumbai", "your favourite DJ"]

    var body: some View {
        HStack(spacing: RvSpace.s) {
            Image(systemName: "magnifyingglass").foregroundStyle(Rv.textMuted)
            Text(typed.isEmpty ? " " : typed)
                .rvStyle(RvType.label).foregroundStyle(Rv.text)
                .lineLimit(1)
            Rectangle().fill(Rv.red).frame(width: 2, height: 16)
                .opacity(reduced ? 0 : 1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RvSpace.l)
        .frame(width: 250, height: 44)
        .glassEffect(RvGlass.standard, in: Capsule())
        .task(id: active) {
            if reduced { typed = examples[0]; return }
            guard active else { return }
            var n = 0
            while !Task.isCancelled {
                let word = examples[n % examples.count]
                for i in 0...word.count {
                    typed = String(word.prefix(i))
                    try? await Task.sleep(for: .milliseconds(55))
                    if Task.isCancelled { return }
                }
                try? await Task.sleep(for: .milliseconds(1300))
                while !typed.isEmpty && !Task.isCancelled {
                    typed.removeLast()
                    try? await Task.sleep(for: .milliseconds(22))
                }
                n += 1
            }
        }
    }
}

/// A glass label that bobs gently.
private struct FloatingChip: View {
    let icon: String
    let text: String
    let tint: Color
    let active: Bool
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let chip = HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).foregroundStyle(Rv.text)
        }
        .rvStyle(RvType.label)
        .padding(.horizontal, RvSpace.m)
        .frame(height: 34)
        .glassEffect(RvGlass.standard, in: Capsule())

        if reduced || !active {
            chip
        } else {
            chip.phaseAnimator([false, true]) { view, up in
                view.offset(y: up ? -7 : 5)
            } animation: { _ in .easeInOut(duration: 1.6).delay(delay) }
        }
    }
}

// MARK: - Page 2 hero: community

private struct CommunityOrbitHero: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var shown = false

    private let nodes: [(icon: String, text: String, tint: Color)] = [
        ("person.3.fill", "Crew · 6 going", Rv.redText),
        ("car.fill", "Carpool · 2 seats", Rv.success),
        ("ticket.fill", "Extra ticket", Rv.warning),
        ("bubble.left.and.bubble.right.fill", "Live chat", Color(hex: 0x7AA2FF)),
    ]

    private func orbitAngle(_ i: Int, t: Double) -> Double {
        Double(i) / Double(nodes.count) * 2 * Double.pi + t * 0.18 - Double.pi / 2
    }

    var body: some View {
        GeometryReader { geo in
            // Designed at 440 x 400 points; shrink to fit smaller phones.
            let scale = min(1, geo.size.height / 400, geo.size.width / 440)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced || !active)) { ctx in
                let t = reduced ? 0 : ctx.date.timeIntervalSinceReferenceDate
                ZStack {
                    PulseRings(active: active && !reduced)
                    Ellipse()
                        .stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [3, 6]))
                        .frame(width: 290, height: 310)

                    CrewCore()
                        .scaleEffect(shown ? 1 : 0.4)
                        .opacity(shown ? 1 : 0)

                    ForEach(0..<nodes.count, id: \.self) { i in
                        OrbitNode(icon: nodes[i].icon, text: nodes[i].text, tint: nodes[i].tint,
                                  angle: orbitAngle(i, t: t), shown: shown, delay: 0.15 + Double(i) * 0.06)
                    }
                }
                .frame(width: 440, height: 400)
            }
            .scaleEffect(scale)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
        .onChange(of: active, initial: true) { _, isActive in
            if reduced { shown = true; return }
            if isActive {
                shown = false
                withAnimation(.spring(duration: 0.7, bounce: 0.4).delay(0.1)) { shown = true }
            }
        }
    }
}

private struct OrbitNode: View {
    let icon: String
    let text: String
    let tint: Color
    let angle: Double
    let shown: Bool
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let x: CGFloat = shown ? CGFloat(cos(angle)) * 145 : 0
        let y: CGFloat = shown ? CGFloat(sin(angle)) * 155 : 0
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).foregroundStyle(Rv.text)
        }
        .rvStyle(RvType.label)
        .padding(.horizontal, RvSpace.m)
        .frame(height: 34)
        .glassEffect(RvGlass.standard, in: Capsule())
        .offset(x: x, y: y)
        .scaleEffect(shown ? 1 : 0.2)
        .opacity(shown ? 1 : 0)
        .animation(reduced ? nil : .spring(duration: 0.8, bounce: 0.35).delay(delay), value: shown)
    }
}

/// The centre: overlapping raver avatars and a live dot.
private struct CrewCore: View {
    private let initials = ["A", "K", "M"]
    private let colors: [Color] = [Rv.red, Color(hex: 0x7A1FF2), Color(hex: 0xF27A05)]

    var body: some View {
        VStack(spacing: RvSpace.s) {
            HStack(spacing: -14) {
                ForEach(0..<3, id: \.self) { i in
                    Text(initials[i])
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(LinearGradient(colors: [colors[i], colors[i].opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                        .overlay(Circle().stroke(Rv.background, lineWidth: 3))
                }
            }
            HStack(spacing: 6) {
                Circle().fill(Rv.success).frame(width: 7, height: 7)
                Text("LIVE").rvStyle(RvType.monoS).foregroundStyle(Rv.text)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Color.black.opacity(0.5), in: Capsule())
        }
    }
}

private struct PulseRings: View {
    let active: Bool

    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                if active {
                    Circle()
                        .stroke(Rv.red.opacity(0.5), lineWidth: 1.5)
                        .frame(width: 120, height: 120)
                        .phaseAnimator([false, true]) { view, out in
                            view.scaleEffect(out ? 2.3 : 0.9).opacity(out ? 0 : 0.9)
                        } animation: { out in
                            out ? .easeOut(duration: 2.4).delay(Double(i) * 0.8) : .linear(duration: 0)
                        }
                }
            }
            Circle()
                .fill(RadialGradient(colors: [Rv.red.opacity(0.45), .clear], center: .center, startRadius: 0, endRadius: 110))
                .frame(width: 220, height: 220)
        }
    }
}

#Preview {
    OnboardingView { }
}
