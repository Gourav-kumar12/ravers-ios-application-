//
//  VenuePreview.swift
//  "VENUE MAP" (Android VenuePreview.kt): a floor plan where each ticket zone is a tile; picking one opens a
//  3D view of the stage from where that ticket stands, with the zone's fixed facts and a BOOK button.
//

import SwiftUI

struct VenueSection: View {
    let plan: VenuePlan
    let passes: [Pass]
    let heldZoneID: String?
    let selectedZoneID: String?
    let onSelect: (String) -> Void
    /// nil when the raver can't book from here (holds a pass, or sales closed).
    let onBook: ((Pass) -> Void)?

    /// The cheapest open ticket for each zone is the one BOOK opens.
    private var offers: [String: Pass] {
        Dictionary(grouping: passes.filter { ($0.remaining ?? 1) > 0 }) { plan.zoneFor($0).id }
            .compactMapValues { $0.min { $0.price < $1.price } }
    }

    private var left: [String: Int?] {
        Dictionary(grouping: passes) { plan.zoneFor($0).id }.mapValues { list -> Int? in
            list.contains { $0.remaining == nil } ? nil : list.reduce(0) { $0 + ($1.remaining ?? 0) }
        }
    }

    var body: some View {
        let offers = offers
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Venue map")
            Text(selectedZoneID == nil ? "Tap a zone to see the stage from there." : "Drag the view to look around.")
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            VenueMap(plan: plan, offers: offers, left: left, selectedZoneID: selectedZoneID,
                     heldZoneID: heldZoneID, onSelect: onSelect)
            if let zone = plan.zone(selectedZoneID) {
                VStack(alignment: .leading, spacing: RvSpace.m) {
                    StageView(plan: plan, zone: zone)
                    ZoneFacts(zone: zone)
                    let offer = offers[zone.id]
                    if zone.id == heldZoneID {
                        RvButton("YOUR SPOT", variant: .secondary, enabled: false, symbol: "checkmark") {}
                    } else if let onBook {
                        if let offer {
                            RvButton("BOOK \(zone.name) · \(Fmt.rupees(offer.price))", symbol: "ticket.fill") { onBook(offer) }
                        } else {
                            RvButton("\(zone.name) SOLD OUT", variant: .secondary, enabled: false) {}
                        }
                    }
                }
                .id(zone.id)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.22), value: selectedZoneID)
    }
}

// MARK: - Floor plan

private struct VenueMap: View {
    let plan: VenuePlan
    let offers: [String: Pass]
    let left: [String: Int?]
    let selectedZoneID: String?
    let heldZoneID: String?
    let onSelect: (String) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.m)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let px: (CGFloat) -> CGFloat = { w * (($0 - plan.minX) / plan.width) }
            let pz: (CGFloat) -> CGFloat = { h * (($0 - plan.minZ) / plan.depth) }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in drawPlanBackdrop(&ctx, size, plan, plan.zone(selectedZoneID)) }
                    .accessibilityHidden(true)
                Text("GRID 5 M").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                    .offset(x: RvSpace.m, y: RvSpace.m).accessibilityHidden(true)
                // Stage label, centred on the stage block.
                Text("STAGE").rvStyle(RvType.eyebrow).foregroundStyle(Rv.text)
                    .frame(width: px(plan.stage.x1) - px(plan.stage.x0), height: pz(plan.stage.z1) - pz(plan.stage.z0))
                    .offset(x: px(plan.stage.x0), y: pz(plan.stage.z0))
                    .accessibilityHidden(true)
                ForEach(plan.landmarks, id: \.self) { mark in
                    Text("+" + mark.label).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                        .lineLimit(1).fixedSize()
                        .frame(width: 44)
                        .offset(x: px(mark.x) - 22, y: pz(mark.z) - 7)
                        .accessibilityHidden(true)
                }
                ForEach(plan.zones) { zone in
                    let a = zone.area
                    ZoneTile(zone: zone, offer: offers[zone.id], left: left[zone.id] ?? nil,
                             selected: zone.id == selectedZoneID,
                             dimmed: selectedZoneID != nil && zone.id != selectedZoneID,
                             held: zone.id == heldZoneID) { onSelect(zone.id) }
                        .frame(width: px(a.x1) - px(a.x0), height: pz(a.z1) - pz(a.z0))
                        .offset(x: px(a.x0), y: pz(a.z0))
                }
            }
        }
        .aspectRatio(plan.width / plan.depth, contentMode: .fit)
        .background(Color(hex: 0x0A0B0E))
        .clipShape(shape)
        .overlay(shape.stroke(Rv.border))
    }
}

private func drawPlanBackdrop(_ ctx: inout GraphicsContext, _ size: CGSize, _ plan: VenuePlan, _ selected: VenueZone?) {
    let sx = size.width / plan.width, sz = size.height / plan.depth
    func x(_ m: CGFloat) -> CGFloat { (m - plan.minX) * sx }
    func z(_ m: CGFloat) -> CGFloat { (m - plan.minZ) * sz }
    func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ w: CGFloat) {
        var p = Path(); p.move(to: a); p.addLine(to: b)
        ctx.stroke(p, with: .color(color), lineWidth: w)
    }
    // 5 m grid.
    let grid = Color.white.opacity(0.05)
    var gx = (plan.minX / 5).rounded(.towardZero) * 5
    while gx <= plan.maxX { line(CGPoint(x: x(gx), y: 0), CGPoint(x: x(gx), y: size.height), grid, 1); gx += 5 }
    var gz = (plan.minZ / 5).rounded(.towardZero) * 5
    while gz <= plan.maxZ { line(CGPoint(x: 0, y: z(gz)), CGPoint(x: size.width, y: z(gz)), grid, 1); gz += 5 }
    // Stage: red slab with a soft wash spilling onto the floor.
    let st = plan.stage
    ctx.fill(Path(CGRect(origin: .zero, size: size)),
             with: .radialGradient(Gradient(colors: [Rv.red.opacity(0.28), .clear]),
                                   center: CGPoint(x: x(st.cx), y: z(st.z1)), startRadius: 0, endRadius: size.width * 0.45))
    var slab = ctx
    slab.opacity = 0.85
    slab.fill(Path(CGRect(x: x(st.x0), y: z(st.z0), width: x(st.x1) - x(st.x0), height: z(st.z1) - z(st.z0))),
              with: .linearGradient(Gradient(colors: [Rv.redDeep, Rv.red]),
                                    startPoint: CGPoint(x: 0, y: z(st.z0)), endPoint: CGPoint(x: 0, y: z(st.z1))))
    // Sightline from the chosen zone to the stage lip.
    if let zone = selected {
        let from = CGPoint(x: x(zone.area.cx), y: z(zone.area.cz))
        var wash = Path()
        wash.move(to: from)
        wash.addLine(to: CGPoint(x: x(st.x0), y: z(st.z1)))
        wash.addLine(to: CGPoint(x: x(st.x1), y: z(st.z1)))
        wash.closeSubpath()
        ctx.fill(wash, with: .linearGradient(Gradient(colors: [zone.color.opacity(0.22), zone.color.opacity(0.04)]),
                                             startPoint: CGPoint(x: 0, y: z(st.z1)), endPoint: CGPoint(x: 0, y: from.y)))
    }
    // Corner brackets.
    let b: CGFloat = 14, inset: CGFloat = 6
    let corners: [(CGPoint, CGPoint)] = [
        (CGPoint(x: inset, y: inset), CGPoint(x: 1, y: 1)),
        (CGPoint(x: size.width - inset, y: inset), CGPoint(x: -1, y: 1)),
        (CGPoint(x: inset, y: size.height - inset), CGPoint(x: 1, y: -1)),
        (CGPoint(x: size.width - inset, y: size.height - inset), CGPoint(x: -1, y: -1)),
    ]
    for (p, d) in corners {
        line(p, CGPoint(x: p.x + b * d.x, y: p.y), Rv.borderStrong, 1.5)
        line(p, CGPoint(x: p.x, y: p.y + b * d.y), Rv.borderStrong, 1.5)
    }
}

private struct ZoneTile: View {
    let zone: VenueZone
    let offer: Pass?
    let left: Int?
    let selected: Bool
    let dimmed: Bool
    let held: Bool
    let onTap: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        let price = offer.map { Fmt.rupees($0.price) } ?? "SOLD OUT"
        Button(action: onTap) {
            VStack(spacing: 0) {
                HStack(spacing: RvSpace.xs) {
                    Text(zone.name).rvStyle(RvType.monoS).foregroundStyle(zone.color).lineLimit(1)
                        .truncationMode(.tail).layoutPriority(0)
                    Spacer(minLength: 0)
                    Text(price).rvStyle(RvType.monoS).foregroundStyle(Rv.text).lineLimit(1).layoutPriority(1)
                }
                Spacer(minLength: 0)
                HStack(spacing: RvSpace.xs) {
                    if held {
                        Text("YOU").rvStyle(RvType.monoS).foregroundStyle(Rv.background)
                            .padding(.horizontal, RvSpace.xs)
                            .background(RoundedRectangle(cornerRadius: 2).fill(zone.color))
                    } else {
                        Text(zone.distanceLabel).rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let left {
                        Text("\(left) LEFT").rvStyle(RvType.monoS)
                            .foregroundStyle(left <= 20 ? Rv.warning : Rv.textDim).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, RvSpace.s).padding(.vertical, RvSpace.xs)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(zone.color.opacity(selected ? 0.20 : 0.08)))
            .overlay(shape.stroke(zone.color.opacity(selected ? 1 : 0.8), lineWidth: selected ? 2 : 1.5))
            .contentShape(shape)
        }
        .buttonStyle(RvPressStyle())
        .opacity(dimmed ? 0.45 : 1)
        .animation(.easeOut(duration: 0.22), value: dimmed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(zone.name.capitalized), \(price)" + (held ? ", your ticket" : "")
                            + ", \(zone.distanceLabel.lowercased()) from the stage")
        .accessibilityValue(selected ? "Showing view" : "Tap to see the view")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - 3D view

private let stageHeight: CGFloat = 1.2
private let screenColorTop = Color(hex: 0xFF2D55)
private let screenColorBottom = Color(hex: 0x3A0610)

/// A seeded crowd, so the room looks the same every time it opens.
private struct CrowdDot { let x: CGFloat, y: CGFloat, z: CGFloat, phase: CGFloat, heat: CGFloat }

/// Small deterministic generator (the crowd must not shuffle between renders).
private struct SeededRandom {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) & 0xFFFFFF) / CGFloat(0x1000000)
    }
}

private func crowdFor(_ plan: VenuePlan) -> [CrowdDot] {
    var rnd = SeededRandom(7)
    var dots: [CrowdDot] = []
    dots.reserveCapacity(1100)
    func fill(_ count: Int, _ x0: CGFloat, _ x1: CGFloat, _ z0: CGFloat, _ z1: CGFloat, _ floorY: CGFloat) {
        guard count > 0 else { return }
        for _ in 0..<count {
            let x = x0 + rnd.next() * (x1 - x0)
            let z = z0 + rnd.next() * (z1 - z0)
            let heat = min(max((13 - z) / 12, 0), 1) * (1 - abs(x) / 30)
            dots.append(CrowdDot(x: x, y: floorY + 1.45 + rnd.next() * 0.25, z: z,
                                 phase: rnd.next() * 6.28, heat: min(max(heat, 0), 1)))
        }
    }
    for zone in plan.zones {
        let a = zone.area
        let count = min(Int((a.x1 - a.x0) * (a.z1 - a.z0) * zone.crowdDensity), 700)
        fill(count, a.x0 + 0.4, a.x1 - 0.4, a.z0 + 0.3, a.z1 - 0.3, zone.elevation)
    }
    // Stragglers between zones, 8-24 m out; in a shallower room, spread over the floor in front of the stage.
    let front = min(plan.stage.z1, plan.maxZ)
    var near = min(max(8, front), plan.maxZ)
    let far = min(max(24, front), plan.maxZ)
    if far - near < 4 { near = max(front, far - 4) }
    fill(60, plan.minX + 2, plan.maxX - 2, near, far, 0)
    return dots
}

/// The 3D view of `plan`'s stage from `zone`.
struct StageView: View {
    let plan: VenuePlan
    let zone: VenueZone

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var look: CGFloat = 0
    @State private var dragStart: CGFloat?
    @State private var crowd: [CrowdDot] = []

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.m)
        VStack(spacing: RvSpace.s) {
            GeometryReader { geo in
                TimelineView(.animation(paused: reduced)) { tl in
                    let t: CGFloat = reduced ? 1.3
                        : CGFloat(tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 24) / 24) * 2 * .pi * 4
                    Canvas(rendersAsynchronously: true) { ctx, size in
                        drawStage(&ctx, size, plan, zone, look, t, crowd)
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { v in
                            guard abs(v.translation.width) > abs(v.translation.height) || dragStart != nil else { return }
                            let start = dragStart ?? look
                            dragStart = start
                            look = min(max(start - v.translation.width / max(geo.size.width, 1) * 1.4, -StageCamera.maxLook), StageCamera.maxLook)
                        }
                        .onEnded { _ in dragStart = nil }
                )
            }
            .aspectRatio(0.86, contentMode: .fit)
            .background(Color(hex: 0x07070A))
            .overlay(alignment: .topLeading) {
                Text("VIEW FROM \(zone.name)").rvStyle(RvType.monoS).foregroundStyle(zone.color)
                    .padding(.horizontal, RvSpace.s).padding(.vertical, RvSpace.xxs)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Rv.background.opacity(0.7)))
                    .padding(RvSpace.m)
                    .accessibilityHidden(true)
            }
            .clipShape(shape)
            .overlay(shape.stroke(zone.color.opacity(0.85), lineWidth: 1.5))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("3D view of the stage from \(zone.name.lowercased()): \(zone.view.lowercased()), \(zone.distanceLabel.lowercased()) from the stage")
            .accessibilityAdjustableAction { dir in
                switch dir {
                case .increment: turn(0.3)
                case .decrement: turn(-0.3)
                @unknown default: break
                }
            }

            HStack(spacing: RvSpace.s) {
                CircleIconButton("chevron.left", label: "Look left", background: Rv.surface2) { turn(-0.3) }
                LookTrack(look: look)
                CircleIconButton("chevron.right", label: "Look right", background: Rv.surface2) { turn(0.3) }
            }
        }
        .onAppear { if crowd.isEmpty { crowd = crowdFor(plan) } }
        .onChange(of: zone.id) { look = 0 }
        .onChange(of: plan) { crowd = crowdFor(plan) }
    }

    private func turn(_ by: CGFloat) {
        let next = min(max(look + by, -StageCamera.maxLook), StageCamera.maxLook)
        if reduced { look = next } else { withAnimation(.easeInOut(duration: 0.32)) { look = next } }
    }
}

private struct LookTrack: View {
    let look: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.s)
        ZStack(alignment: .top) {
            Text("DRAG TO LOOK AROUND").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim).padding(.top, RvSpace.xs)
            Canvas { ctx, size in
                let y = size.height - 8
                for i in 0...24 {
                    let x = size.width * CGFloat(i) / 24
                    var p = Path(); p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y - (i % 6 == 0 ? 6 : 3)))
                    ctx.stroke(p, with: .color(Rv.border), lineWidth: 1)
                }
                let t = (look / StageCamera.maxLook + 1) / 2
                let mx = size.width * t
                var m = Path(); m.move(to: CGPoint(x: mx, y: y + 2)); m.addLine(to: CGPoint(x: mx, y: y - 12))
                ctx.stroke(m, with: .color(Rv.red), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            .padding(.horizontal, RvSpace.m)
        }
        .frame(maxWidth: .infinity).frame(height: 40)
        .background(shape.fill(Rv.surface))
        .clipShape(shape)
        .overlay(shape.stroke(Rv.hairline))
        .accessibilityHidden(true)
    }
}

private func lerp(_ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat), _ t: CGFloat, alpha: CGFloat) -> Color {
    Color(.sRGB, red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t, opacity: alpha)
}

private func drawStage(_ ctx: inout GraphicsContext, _ size: CGSize, _ plan: VenuePlan, _ zone: VenueZone,
                       _ look: CGFloat, _ t: CGFloat, _ crowd: [CrowdDot]) {
    let eye = zone.eye
    let cam = StageCamera(eye: eye, target: V3(0, 3.4, -2), yawOffset: look, width: size.width, height: size.height)
    let st = plan.stage
    let full = Path(CGRect(origin: .zero, size: size))
    func vgrad(_ colors: [Color], _ y0: CGFloat = 0, _ y1: CGFloat? = nil) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: 0, y: y0), endPoint: CGPoint(x: 0, y: y1 ?? size.height))
    }
    func dgrad(_ colors: [Color]) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height))
    }
    func line(_ a: V3, _ b: V3, _ color: Color, _ w: CGFloat) {
        guard let (pa, pb) = cam.segment(a, b) else { return }
        var p = Path(); p.move(to: pa.point); p.addLine(to: pb.point)
        ctx.stroke(p, with: .color(color), lineWidth: w)
    }
    func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ shading: GraphicsContext.Shading, alpha: Double = 1) {
        guard let pa = cam.project(a), let pb = cam.project(b), let pc = cam.project(c), let pd = cam.project(d) else { return }
        var p = Path(); p.move(to: pa.point); p.addLine(to: pb.point); p.addLine(to: pc.point); p.addLine(to: pd.point); p.closeSubpath()
        if alpha < 1 {
            var c2 = ctx; c2.opacity = alpha; c2.fill(p, with: shading)
        } else {
            ctx.fill(p, with: shading)
        }
    }

    // Haze behind the rig.
    ctx.fill(full, with: vgrad([Color(hex: 0x1A0408), Color(hex: 0x07070A)], 0, size.height * 0.75))
    // Floor grid.
    let grid = Color.white.opacity(0.06)
    var gx = plan.minX
    while gx <= plan.maxX { line(V3(gx, 0, st.z1), V3(gx, 0, plan.maxZ), grid, 1); gx += 2.5 }
    var gz: CGFloat = 0
    while gz <= plan.maxZ { line(V3(plan.minX, 0, gz), V3(plan.maxX, 0, gz), grid, 1); gz += 2.5 }
    // Stage deck.
    quad(V3(st.x0, stageHeight, st.z0), V3(st.x1, stageHeight, st.z0), V3(st.x1, stageHeight, st.z1), V3(st.x0, stageHeight, st.z1),
         dgrad([Color(hex: 0x1B1B22), Color(hex: 0x101015)]))
    quad(V3(st.x0, 0, st.z1), V3(st.x1, 0, st.z1), V3(st.x1, stageHeight, st.z1), V3(st.x0, stageHeight, st.z1),
         vgrad([Color(hex: 0x17171C), Color(hex: 0x060608)]))
    line(V3(st.x0, stageHeight, st.z1), V3(st.x1, stageHeight, st.z1), Rv.red, 2)
    // LED wall with moving equaliser bars.
    let sx0: CGFloat = -7, sx1: CGFloat = 7, sy0: CGFloat = 2.4, sy1: CGFloat = 8.2
    let sz = st.z0 + 0.6
    quad(V3(sx0, sy1, sz), V3(sx1, sy1, sz), V3(sx1, sy0, sz), V3(sx0, sy0, sz),
         vgrad([screenColorTop.opacity(0.55), screenColorBottom]))
    let bars = 22
    for i in 0..<bars {
        let fi = CGFloat(i)
        let bx0 = sx0 + (sx1 - sx0) * fi / CGFloat(bars) + 0.08
        let bx1 = sx0 + (sx1 - sx0) * (fi + 1) / CGFloat(bars) - 0.08
        let level = 0.25 + 0.6 * ((sin(t * 1.7 + fi * 0.55) + 1) / 2) * ((cos(t * 0.9 - fi * 0.3) + 1.4) / 2.4)
        let top = sy0 + (sy1 - sy0) * min(max(level, 0.1), 0.95)
        quad(V3(bx0, top, sz - 0.01), V3(bx1, top, sz - 0.01), V3(bx1, sy0 + 0.1, sz - 0.01), V3(bx0, sy0 + 0.1, sz - 0.01),
             vgrad([Color(hex: 0xFFD1D8), Rv.red]), alpha: 0.55)
    }
    // Scanlines.
    var ly = sy0
    while ly <= sy1 { line(V3(sx0, ly, sz - 0.02), V3(sx1, ly, sz - 0.02), Color.black.opacity(0.35), 1); ly += 0.35 }
    // Wall frame.
    line(V3(sx0, sy0, sz), V3(sx1, sy0, sz), Rv.borderStrong, 1.5)
    line(V3(sx0, sy1, sz), V3(sx1, sy1, sz), Rv.borderStrong, 1.5)
    // Truss: two towers and a header, drawn as lattice.
    let truss = Color(hex: 0xB9B4C2).opacity(0.75)
    let tz0 = st.z1 - 0.8, tz1 = st.z1 - 0.2
    let top: CGFloat = 10
    for tx: CGFloat in [-9.5, 9.5] {
        for dx: CGFloat in [-0.3, 0.3] { for dz in [tz0, tz1] { line(V3(tx + dx, 0, dz), V3(tx + dx, top, dz), truss, 1.5) } }
        var y: CGFloat = 0
        while y < top { line(V3(tx - 0.3, y, tz1), V3(tx + 0.3, y + 0.6, tz1), truss, 1); y += 0.6 }
    }
    for dy in [top - 0.6, top] { for dz in [tz0, tz1] { line(V3(-9.8, dy, dz), V3(9.8, dy, dz), truss, 1.5) } }
    var hx: CGFloat = -9.5
    while hx < 9.5 { line(V3(hx, top - 0.6, tz1), V3(hx + 0.6, top, tz1), truss, 1); hx += 0.6 }
    // Moving heads: beams from the header into the crowd.
    let heads = 6
    for i in 0..<heads {
        let fi = CGFloat(i)
        let lx = -8 + 16 * fi / CGFloat(heads - 1)
        let src = V3(lx, top - 0.8, tz1)
        let sweep = sin(t * 0.8 + fi * 1.3)
        let tgt = V3(lx * 0.6 + sweep * 7, 0, 9 + cos(t * 0.6 + fi) * 6)
        guard let p0 = cam.project(src), let pa = cam.project(V3(tgt.x - 1.4, tgt.y, tgt.z)),
              let pb = cam.project(V3(tgt.x + 1.4, tgt.y, tgt.z)) else { continue }
        let beam = i % 2 == 0 ? Rv.red : Color(hex: 0xFF8FA3)
        var path = Path(); path.move(to: p0.point); path.addLine(to: pa.point); path.addLine(to: pb.point); path.closeSubpath()
        ctx.fill(path, with: .linearGradient(Gradient(colors: [beam.opacity(0.42), beam.opacity(0)]),
                                             startPoint: p0.point, endPoint: CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)))
        ctx.fill(Path(ellipseIn: CGRect(x: p0.x - 3, y: p0.y - 3, width: 6, height: 6)), with: .color(.white))
    }
    // Raised deck platform.
    for z in plan.zones where z.elevation > 0 {
        let a = z.area
        quad(V3(a.x0, z.elevation, a.z0), V3(a.x1, z.elevation, a.z0), V3(a.x1, z.elevation, a.z1), V3(a.x0, z.elevation, a.z1),
             dgrad([Color(hex: 0x15151B), Color(hex: 0x0E0E13)]))
        line(V3(a.x0, z.elevation, a.z0), V3(a.x1, z.elevation, a.z0), z.color.opacity(0.7), 2)
        line(V3(a.x0, z.elevation + 1.1, a.z0), V3(a.x1, z.elevation + 1.1, a.z0), z.color.opacity(0.4), 1.5)
    }
    // Crowd: far first so near heads cover far ones.
    var pts: [(Projected, CrowdDot)] = []
    pts.reserveCapacity(crowd.count)
    for d in crowd {
        let dx = d.x - eye.x, dz = d.z - eye.z
        if dx * dx + dz * dz < 2.2 { continue } // the raver's own spot
        let bob = sin(t * 3.2 + d.phase) * 0.07
        guard let p = cam.project(V3(d.x, d.y + bob, d.z)) else { continue }
        if p.x < -20 || p.x > size.width + 20 || p.y < -20 || p.y > size.height + 20 { continue }
        pts.append((p, d))
    }
    pts.sort { $0.0.depth > $1.0.depth }
    let cool: (CGFloat, CGFloat, CGFloat) = (0x4A / 255.0, 0x57 / 255.0, 0xC9 / 255.0)
    let warm: (CGFloat, CGFloat, CGFloat) = (0xFF / 255.0, 0x5A / 255.0, 0x6E / 255.0)
    for (p, d) in pts {
        let r = min(max(cam.scale(0.2, p.depth), 1.2), 11)
        let fog = min(max(1 - p.depth / 45, 0.35), 1)
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                 with: .color(lerp(cool, warm, d.heat, alpha: fog)))
    }
    // Vignette.
    ctx.fill(full, with: .radialGradient(Gradient(colors: [.clear, .black.opacity(0.55)]),
                                         center: CGPoint(x: size.width / 2, y: size.height / 2),
                                         startRadius: 0, endRadius: max(size.width, size.height) * 0.75))
}

// MARK: - Facts

private struct ZoneFacts: View {
    let zone: VenueZone
    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            HStack(spacing: RvSpace.s) {
                FactTile(label: "To stage", value: zone.distanceLabel, accent: zone.color)
                FactTile(label: "View", value: zone.view.uppercased())
            }
            HStack(spacing: RvSpace.s) {
                FactTile(label: "Capacity", value: "\(zone.capacity)")
                FactTile(label: "Entry", value: zone.entry.uppercased())
            }
            HStack(spacing: RvSpace.s) {
                Rectangle().fill(zone.color).frame(width: 3, height: 16)
                Text("Includes: " + zone.includes.joined(separator: " · ")).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct FactTile: View {
    let label: String
    let value: String
    var accent: Color = Rv.text
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RvRadius.s)
        VStack(alignment: .leading, spacing: RvSpace.xs) {
            Eyebrow(label)
            Text(value).rvStyle(RvType.readoutM).foregroundStyle(accent).lineLimit(1)
        }
        .padding(RvSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(Rv.surface))
        .clipShape(shape)
        .overlay(shape.stroke(Rv.hairline))
        .accessibilityElement(children: .combine)
    }
}
