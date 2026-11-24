import SwiftUI

/*
 * The party editor's Venue step, a port of Android features/organizer/VenueEditorView.kt: room size, a top-down
 * floor map with a 1 m grid where the selected zone is dragged and resized, a zone sheet, and a live 3D preview
 * (the party page's StageView). The geometry rules live in VenueEditing.swift; the map shows a gesture locally
 * and commits it to the draft when the finger lifts, so the 3D preview redraws once per gesture.
 */

private struct ZoneRef: Identifiable, Hashable { let id: String }

struct VenueStep: View {
    @Binding var draft: PartyDraft
    let enabled: Bool

    var body: some View {
        SectionHeader("Venue")
        if draft.unreadablePlan != nil {
            RvCard {
                VStack(alignment: .leading, spacing: RvSpace.s) {
                    Eyebrow("Custom venue plan")
                    Text("This party's plan can't be read by this version of the app. It's kept as is when you save.")
                        .rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                }
            }
        } else if draft.venuePlan == nil {
            BuiltInRoomCard(enabled: enabled) { draft.startCustomPlan() }
        } else {
            RoomSizeCard(draft: $draft, enabled: enabled)
            PlanEditor(draft: $draft, enabled: enabled)
        }
        let lines = draft.venueProblems.filter { $0.field != "passes.zone_id" }.map(draft.venueProblemLine)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            Text(line).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
        }
    }
}

// MARK: - Built-in room

private struct BuiltInRoomCard: View {
    let enabled: Bool
    let onStart: () -> Void

    var body: some View {
        RvCard {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                Eyebrow("Built-in warehouse room")
                Text("This party uses the standard 40 × 39 m warehouse: stage, front pit, main floor and a raised VIP deck. "
                     + "Start from it to change the room and its zones.")
                    .rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                if enabled {
                    RvButton("START FROM THE STANDARD WAREHOUSE ROOM", variant: .secondary, height: 48, action: onStart)
                        .minimumScaleFactor(0.7)
                }
            }
        }
    }
}

// MARK: - Room size

private struct RoomSizeCard: View {
    @Binding var draft: PartyDraft
    let enabled: Bool
    @State private var width = ""
    @State private var depth = ""
    @State private var confirm = false
    @State private var refusal: String?

    var body: some View {
        if let plan = draft.venuePlan {
            let wr = roomWidthRange(plan)
            let dr = roomDepthRange(plan)
            let w = CGFloat(Double(width) ?? .nan)
            let d = CGFloat(Double(depth) ?? .nan)
            let valid = w.isFinite && d.isFinite
            RvCard {
                VStack(alignment: .leading, spacing: RvSpace.m) {
                    Eyebrow("Room · \(venueMetres(plan.width)) × \(venueMetres(plan.depth)) m")
                    HStack(alignment: .top, spacing: RvSpace.m) {
                        OrgField(label: "Width (m)", text: decimal($width), placeholder: "40", keyboard: .decimalPad, enabled: enabled,
                                 hint: "\(venueMetres(wr.lowerBound)) to \(venueMetres(wr.upperBound))")
                        OrgField(label: "Depth (m)", text: decimal($depth), placeholder: "39", keyboard: .decimalPad, enabled: enabled,
                                 hint: "\(venueMetres(dr.lowerBound)) to \(venueMetres(dr.upperBound))")
                    }
                    if enabled {
                        RvButton("RESIZE ROOM", variant: .secondary, enabled: valid && (w != plan.width || d != plan.depth), height: 44) {
                            if valid { draft.editPlan { resizeRoom($0, width: w, depth: d) } }
                            seed()
                        }
                        Text("The stage stays where it is. Zones outside a smaller room are pulled back in.")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        TextAction("Use the built-in room instead") { refusal = nil; confirm = true }
                            .frame(minHeight: 44)
                        if let refusal { Text(refusal).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText) }
                    }
                }
            }
            .onAppear(perform: seed)
            .onChange(of: plan.width) { seed() }
            .onChange(of: plan.depth) { seed() }
            .alert("Use the built-in room?", isPresented: $confirm) {
                Button("USE BUILT-IN ROOM", role: .destructive) { refusal = draft.useBuiltInRoom() }
                Button("Keep this room", role: .cancel) {}
            } message: {
                Text("This party's own room and zones are discarded.")
            }
        }
    }

    /// The fields show the size actually applied (clamped) after every resize.
    private func seed() {
        guard let plan = draft.venuePlan else { return }
        width = venueMetres(plan.width)
        depth = venueMetres(plan.depth)
    }
}

/// Digits and one decimal point, at most 5 characters (Android's filter).
private func decimal(_ b: Binding<String>) -> Binding<String> {
    Binding(get: { b.wrappedValue }, set: { b.wrappedValue = String($0.filter { $0.isNumber || $0 == "." }.prefix(5)) })
}

// MARK: - Plan editor

private struct PlanEditor: View {
    @Binding var draft: PartyDraft
    let enabled: Bool
    @State private var selectedID: String?
    @State private var sheet: ZoneRef?

    var body: some View {
        if let plan = draft.venuePlan {
            let selected = plan.zone(selectedID)?.id
            VStack(alignment: .leading, spacing: RvSpace.m) {
                Text(enabled
                     ? "Tap a zone to select and edit it. Then drag it to move it, or drag its corner handle to resize it. Grid lines are 1 m apart; the stage is at the top."
                     : "Tap a zone to see it. Grid lines are 1 m apart; the stage is at the top.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                ZoneMap(plan: plan, selected: selected, enabled: enabled,
                        onTap: { id in selectedID = id; sheet = id.map(ZoneRef.init) },
                        onDragStart: { selectedID = $0 },
                        onCommit: { next in draft.editPlan { _ in next } })
                ScrollView(.horizontal) {
                    HStack(spacing: RvSpace.s) {
                        ForEach(Array(plan.zones.enumerated()), id: \.element.id) { i, z in
                            let bad = draft.venueProblems.contains { $0.field.hasPrefix("venue_plan.zones.") && $0.index == i }
                            let name = z.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Zone \(i + 1)" : z.name
                            OrgSelectChip(bad ? "\(name) · fix" : name, selected: z.id == selected) {
                                selectedID = z.id
                                sheet = ZoneRef(id: z.id)
                            }
                            .accessibilityHint("Opens the zone's details")
                        }
                    }
                }
                .scrollIndicators(.hidden)
                if enabled && plan.zones.count < VenueRules.maxZones {
                    RvButton("ADD ZONE", variant: .ghost, symbol: "plus", height: 44) {
                        if let id = draft.addVenueZone() {
                            selectedID = id
                            sheet = ZoneRef(id: id)
                        }
                    }
                }
                Eyebrow("Passes with no zone stand in")
                ScrollView(.horizontal) {
                    HStack(spacing: RvSpace.s) {
                        ForEach(plan.zones) { z in
                            OrgSelectChip(z.name.isEmpty ? z.id : z.name, selected: (plan.defaultZone ?? plan.zones.first?.id) == z.id) {
                                if enabled { draft.setDefaultZone(z.id) }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                SectionHeader("3D preview")
                if let zone = plan.zone(selected) ?? plan.zone(plan.defaultZone) ?? plan.zones.first {
                    Text("The stage from \(zone.name.isEmpty ? "this zone" : zone.name). Pick another zone to move the camera.")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    StageView(plan: plan, zone: zone)
                }
            }
            .sheet(item: $sheet) { ref in
                ZoneSheet(draft: $draft, zoneID: ref.id, enabled: enabled,
                          onClose: { sheet = nil },
                          onRemoved: { sheet = nil; selectedID = nil })
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Rv.surface)
                    .preferredColorScheme(.dark)
            }
        }
    }
}

// MARK: - Zone sheet

private struct ZoneSheet: View {
    @Binding var draft: PartyDraft
    let zoneID: String
    let enabled: Bool
    let onClose: () -> Void
    let onRemoved: () -> Void
    @State private var capacity = ""
    @State private var height = ""
    @State private var density = ""
    @State private var includes = ""
    @State private var refusal: String?

    private var index: Int? { draft.venuePlan?.zones.firstIndex { $0.id == zoneID } }
    private var zone: VenueZone? { index.flatMap { draft.venuePlan?.zones[$0] } }

    private func err(_ field: String) -> String? {
        guard let index else { return nil }
        return draft.venueProblems.first { $0.field == field && $0.index == index }?.message
    }

    private func text(_ key: WritableKeyPath<VenueZone, String>) -> Binding<String> {
        Binding(get: { zone?[keyPath: key] ?? "" }, set: { v in draft.editZone(zoneID) { $0[keyPath: key] = v } })
    }

    var body: some View {
        ScrollView {
            if let zone {
                VStack(alignment: .leading, spacing: RvSpace.m) {
                    HStack {
                        Eyebrow("Zone · ID \(zone.id)")
                        Spacer(minLength: 0)
                        CircleIconButton("xmark", label: "Close", size: 32, iconSize: 14, action: onClose)
                    }
                    OrgField(label: "Name", text: text(\.name), placeholder: "MAIN FLOOR", capitalization: .characters,
                             enabled: enabled, error: err("venue_plan.zones.name"))
                    Eyebrow("Colour")
                    HStack(spacing: RvSpace.xs) {
                        ForEach(zoneColorPresets, id: \.hex) { preset in
                            Swatch(hex: preset.hex, label: preset.label, selected: zone.hex.uppercased() == preset.hex.uppercased(),
                                   enabled: enabled) { draft.editZone(zoneID) { $0.hex = preset.hex } }
                        }
                    }
                    if let e = err("venue_plan.zones.color") { errorText(e) }
                    HStack(alignment: .top, spacing: RvSpace.m) {
                        OrgField(label: "Capacity", text: Binding(get: { capacity }, set: { v in
                            capacity = String(v.filter(\.isNumber).prefix(6))
                            draft.editZone(zoneID) { $0.capacity = Int(capacity) ?? 0 }
                        }), placeholder: "150", keyboard: .numberPad, enabled: enabled, error: err("venue_plan.zones.capacity"))
                        OrgField(label: "Height (m)", text: Binding(get: { height }, set: { v in
                            height = String(v.filter { $0.isNumber || $0 == "." }.prefix(5))
                            draft.editZone(zoneID) { $0.elevation = CGFloat(Double(height) ?? 0) }
                        }), placeholder: "0", keyboard: .decimalPad, enabled: enabled,
                                 hint: "0 is the floor; a deck is raised", error: err("venue_plan.zones.elevation"))
                    }
                    OrgField(label: "View", text: text(\.view), placeholder: "Front centre", capitalization: .sentences,
                             enabled: enabled, error: err("venue_plan.zones.view"))
                    OrgField(label: "Entry", text: text(\.entry), placeholder: "Gate A", capitalization: .words,
                             enabled: enabled, error: err("venue_plan.zones.entry"))
                    OrgField(label: "Includes", text: Binding(get: { includes }, set: { v in
                        includes = v
                        draft.editZone(zoneID) {
                            $0.includes = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        }
                    }), placeholder: "Private bar, Seating", capitalization: .sentences, enabled: enabled,
                             hint: "Separate with commas", error: err("venue_plan.zones.includes"))
                    OrgField(label: "Crowd density (people per m²)", text: Binding(get: { density }, set: { v in
                        density = String(v.filter { $0.isNumber || $0 == "." }.prefix(4))
                        draft.editZone(zoneID) { $0.crowdDensity = CGFloat(Double(density) ?? 0) }
                    }), placeholder: "1.5", keyboard: .decimalPad, enabled: enabled,
                             hint: "How packed the 3D crowd looks when full", error: err("venue_plan.zones.crowd_density"))
                    let a = zone.area
                    Eyebrow("Place · \(venueMetres(a.width)) × \(venueMetres(a.depth)) m, \(zone.distanceLabel.lowercased()) from the stage")
                    if enabled { stepButtons }
                    if let e = err("venue_plan.zones.area") { errorText(e) }
                    if enabled {
                        if let refusal { errorText(refusal) }
                        RvButton("REMOVE ZONE", variant: .destructive, symbol: "trash", height: 44) {
                            refusal = draft.removeVenueZone(zoneID)
                            if refusal == nil { onRemoved() }
                        }
                    }
                }
                .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.xl).padding(.bottom, RvSpace.xl)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            guard let zone else { return }
            capacity = zone.capacity > 0 ? "\(zone.capacity)" : ""
            height = venueMetres(zone.elevation)
            density = venueMetres(zone.crowdDensity)
            includes = zone.includes.joined(separator: ", ")
        }
    }

    private func errorText(_ e: String) -> some View {
        Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
    }

    /// One-metre steps: the same rules as dragging, and reachable without it.
    private var stepButtons: some View {
        VStack(alignment: .leading, spacing: RvSpace.xs) {
            HStack(spacing: RvSpace.xxs) {
                Text("Move").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).frame(width: 44, alignment: .leading)
                step("chevron.left", "Move left 1 m") { moveZone($0, zoneID, dx: -1, dz: 0) }
                step("chevron.up", "Move 1 m towards the stage") { moveZone($0, zoneID, dx: 0, dz: -1) }
                step("chevron.down", "Move 1 m away from the stage") { moveZone($0, zoneID, dx: 0, dz: 1) }
                step("chevron.right", "Move right 1 m") { moveZone($0, zoneID, dx: 1, dz: 0) }
            }
            HStack(spacing: RvSpace.xxs) {
                Text("Size").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).frame(width: 44, alignment: .leading)
                step("minus", "1 m narrower") { resizeZone($0, zoneID, .right, -1) }
                step("plus", "1 m wider") { resizeZone($0, zoneID, .right, 1) }
                Text("W").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim).accessibilityHidden(true)
                Spacer().frame(width: RvSpace.s)
                step("minus", "1 m shallower") { resizeZone($0, zoneID, .back, -1) }
                step("plus", "1 m deeper") { resizeZone($0, zoneID, .back, 1) }
                Text("D").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim).accessibilityHidden(true)
            }
        }
    }

    private func step(_ symbol: String, _ label: String, _ change: @escaping (VenuePlan) -> VenuePlan) -> some View {
        CircleIconButton(symbol, label: label, size: 32, iconSize: 14) { draft.editPlan(change) }
    }
}

private struct Swatch: View {
    let hex: String
    let label: String
    let selected: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(hex: UInt32(hex.dropFirst(), radix: 16) ?? 0))
                .frame(width: 32, height: 32)
                .overlay(Circle().stroke(selected ? Rv.text : Rv.border, lineWidth: selected ? 3 : 1))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.9))
        .disabled(!enabled)
        .accessibilityLabel("\(label) (\(hex))")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// MARK: - Floor map

/// Room metres ↔ map points (x across, z down the map; the stage is at the top). Metres are square unless the room
/// is so wide and shallow that the map needs stretching down to stay usable (Android `mapGeo`).
struct VenueMapGeo {
    let minX: CGFloat, minZ: CGFloat
    let scaleX: CGFloat, scaleZ: CGFloat
    let left: CGFloat, top: CGFloat
    /// The map height, padding included.
    let height: CGFloat

    init(plan: VenuePlan, width: CGFloat, pad: CGFloat, minHeight: CGFloat) {
        let inner = max(width - 2 * pad, 1)
        let scale = min(inner / plan.width, inner * 1.3 / plan.depth)
        minX = plan.minX
        minZ = plan.minZ
        scaleX = scale
        scaleZ = max(scale, minHeight / plan.depth)
        left = pad + (inner - plan.width * scale) / 2
        top = pad
        height = plan.depth * scaleZ + 2 * pad
    }

    func x(_ m: CGFloat) -> CGFloat { left + (m - minX) * scaleX }
    func z(_ m: CGFloat) -> CGFloat { top + (m - minZ) * scaleZ }
    func rect(_ a: VenueArea) -> CGRect { CGRect(x: x(a.x0), y: z(a.z0), width: (a.x1 - a.x0) * scaleX, height: (a.z1 - a.z0) * scaleZ) }
    func corner(_ a: VenueArea) -> CGPoint { CGPoint(x: x(a.x1), y: z(a.z1)) }
}

private struct ZoneMap: View {
    let plan: VenuePlan
    let selected: String?
    let enabled: Bool
    let onTap: (String?) -> Void
    let onDragStart: (String) -> Void
    let onCommit: (VenuePlan) -> Void

    /// The plan while a finger is down; committed (and the 3D preview redrawn) when it lifts.
    @State private var live: VenuePlan?
    /// The plan the current gesture started from.
    @State private var start: VenuePlan?
    @State private var width: CGFloat = 340

    private let pad: CGFloat = 14
    private let handleR: CGFloat = 10

    var body: some View {
        let geo = VenueMapGeo(plan: plan, width: width, pad: pad, minHeight: 160)
        let shown = live ?? plan
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in draw(&ctx, shown, geo) }
                .frame(height: geo.height)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { pos in onTap(hitZone(shown, geo, pos)?.id) }
            if enabled, let zone = shown.zone(selected) {
                let r = geo.rect(zone.area)
                // The selected zone's body: drag to move (the rest of the map scrolls the page, as on Android).
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: max(r.width, 1), height: max(r.height, 1))
                    .position(x: r.midX, y: r.midY)
                    .onTapGesture { onTap(zone.id) }
                    .gesture(drag(zone.id, resizing: false, geo))
                    .accessibilityHidden(true)
                // Its far-corner handle: drag to resize.
                Color.clear
                    .contentShape(Circle())
                    .frame(width: 44, height: 44)
                    .position(geo.corner(zone.area))
                    .gesture(drag(zone.id, resizing: true, geo))
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(.named("venueMap"))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: geo.height)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Floor map, \(venueMetres(plan.width)) by \(venueMetres(plan.depth)) metres, \(plan.zones.count) zones: "
                            + plan.zones.map(\.name).joined(separator: ", ") + ". Use the zone buttons below to edit.")
    }

    private func drag(_ id: String, resizing: Bool, _ geo: VenueMapGeo) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("venueMap"))
            .onChanged { v in
                let base = start ?? plan
                if start == nil { start = plan; onDragStart(id) }
                guard let a = base.zone(id)?.area else { return }
                let dx = v.translation.width / geo.scaleX
                let dz = v.translation.height / geo.scaleZ
                // Snap the dragged edges to the 1 m grid.
                if resizing {
                    let p = resizeZone(base, id, .right, (a.x1 + dx).rounded() - a.x1)
                    live = resizeZone(p, id, .back, (a.z1 + dz).rounded() - a.z1)
                } else {
                    live = moveZone(base, id, dx: (a.x0 + dx).rounded() - a.x0, dz: (a.z0 + dz).rounded() - a.z0)
                }
            }
            .onEnded { _ in
                let result = live
                let base = start
                live = nil
                start = nil
                if let result, result != base { onCommit(result) }
            }
    }

    /// The zone under `pos`: the selected one first, then the top-most (last drawn).
    private func hitZone(_ plan: VenuePlan, _ geo: VenueMapGeo, _ pos: CGPoint) -> VenueZone? {
        let order = [plan.zone(selected)].compactMap { $0 } + plan.zones.reversed().filter { $0.id != selected }
        return order.first { geo.rect($0.area).contains(pos) }
    }

    private func draw(_ ctx: inout GraphicsContext, _ plan: VenuePlan, _ g: VenueMapGeo) {
        let room = CGRect(x: g.x(plan.minX), y: g.z(plan.minZ), width: plan.width * g.scaleX, height: plan.depth * g.scaleZ)
        ctx.fill(Path(room), with: .color(Rv.surface))

        // The grid: every metre when the squares are big enough to see, else every 5 or 10 m.
        func step(_ scale: CGFloat) -> Int { scale >= 5 ? 1 : (scale * 5 >= 5 ? 5 : 10) }
        let minor = Color.white.opacity(0.05), major = Color.white.opacity(0.11)
        let sx = step(g.scaleX), sz = step(g.scaleZ)
        for m in Int(ceil(plan.minX))...Int(floor(plan.maxX)) where m % sx == 0 {
            var p = Path(); p.move(to: CGPoint(x: g.x(CGFloat(m)), y: room.minY)); p.addLine(to: CGPoint(x: g.x(CGFloat(m)), y: room.maxY))
            ctx.stroke(p, with: .color(m % 5 == 0 ? major : minor), lineWidth: 1)
        }
        for m in Int(ceil(plan.minZ))...Int(floor(plan.maxZ)) where m % sz == 0 {
            var p = Path(); p.move(to: CGPoint(x: room.minX, y: g.z(CGFloat(m)))); p.addLine(to: CGPoint(x: room.maxX, y: g.z(CGFloat(m))))
            ctx.stroke(p, with: .color(m % 5 == 0 ? major : minor), lineWidth: 1)
        }

        // The stage, its lip in red.
        let st = g.rect(plan.stage)
        ctx.fill(Path(st), with: .color(Color(hex: 0x1B1B22)))
        var lip = Path(); lip.move(to: CGPoint(x: st.minX, y: st.maxY)); lip.addLine(to: CGPoint(x: st.maxX, y: st.maxY))
        ctx.stroke(lip, with: .color(Rv.red), lineWidth: 2)
        label(&ctx, "STAGE", st, Rv.textMuted, centred: true)

        for l in plan.landmarks {
            let c = CGPoint(x: g.x(l.x), y: g.z(l.z))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)), with: .color(Rv.textDim))
        }

        // Zones, the selected one on top with its resize handle.
        let ordered = plan.zones.filter { $0.id != selected } + [plan.zone(selected)].compactMap { $0 }
        for z in ordered {
            let r = g.rect(z.area)
            let isSel = z.id == selected
            ctx.fill(Path(r), with: .color(z.color.opacity(isSel ? 0.34 : 0.2)))
            ctx.stroke(Path(r), with: .color(z.color), lineWidth: isSel ? 2.5 : 1)
            label(&ctx, z.name, r, Rv.text, centred: false)
            if isSel && enabled {
                let c = g.corner(z.area)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - handleR, y: c.y - handleR, width: handleR * 2, height: handleR * 2)), with: .color(Rv.text))
                let ir = handleR - 3
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - ir, y: c.y - ir, width: ir * 2, height: ir * 2)), with: .color(z.color))
            }
        }
        ctx.stroke(Path(room), with: .color(Rv.borderStrong), lineWidth: 1)
    }

    /// `text` inside `r` (top-left or centred), one line; skipped when `r` is too small.
    private func label(_ ctx: inout GraphicsContext, _ text: String, _ r: CGRect, _ color: Color, centred: Bool) {
        let inset: CGFloat = 4
        let maxW = r.width - 2 * inset
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, maxW >= 16, r.height >= 16 else { return }
        let resolved = ctx.resolve(Text(text).font(RvType.monoS.font).foregroundColor(color))
        let size = resolved.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 20))
        let w = min(size.width, maxW)
        let origin = centred ? CGPoint(x: r.midX - w / 2, y: r.midY - size.height / 2) : CGPoint(x: r.minX + inset, y: r.minY + inset)
        var clipped = ctx
        clipped.clip(to: Path(CGRect(x: origin.x, y: origin.y, width: w, height: size.height)))
        clipped.draw(resolved, at: origin, anchor: .topLeading)
    }
}
