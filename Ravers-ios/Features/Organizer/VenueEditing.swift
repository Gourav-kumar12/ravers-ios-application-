import Foundation

/*
 * Venue plan geometry for the party editor's Venue step, a port of Android features/organizer/VenueEditor.kt.
 * Pure functions, so the rules match Android exactly.
 *
 * Every function returns a plan the server accepts (wallet_private.party_problem: zones and landmarks inside the
 * room, room span <= 500 m, coordinates within ±500, 1-20 zones, default_zone a zone id). On top of that the
 * editor keeps zones at least `minZoneSide` a side and off the stage. The server lets zones overlap each other,
 * so the editor does too.
 */

enum VenueRules {
    /// The smallest side of a zone, in metres.
    static let minZoneSide: CGFloat = 2
    /// The server's zone limit.
    static let maxZones = 20
    /// The server's largest room span and coordinate, in metres.
    static let maxRoomSpan: CGFloat = 500
    static let maxCoord: CGFloat = 500
}

/// The side of a zone a resize moves. Front is the stage side (z0), Back the far side (z1).
enum ZoneEdge { case left, right, front, back }

/// What `removeZone` did.
enum ZoneRemoval {
    case removed(VenuePlan)
    /// Nothing removed: the reason says why (shown to the editor).
    case refused(String)
}

/// The zone colours offered in the editor, saved as `#RRGGBB`. The first three are the built-in room's.
let zoneColorPresets: [(label: String, hex: String)] = [
    ("Red", VenueZoneColors.pit), ("Cyan", VenueZoneColors.floor), ("Amber", VenueZoneColors.deck),
    ("Violet", "#A78BFA"), ("Green", "#4ADE80"), ("Pink", "#F472B6"),
]

/// Android `partySlug`: lower case, runs of anything but a-z / 0-9 become one dash, trimmed, at most `max` long.
func partySlug(_ name: String, max: Int = 64) -> String {
    let lowered = name.lowercased()
    var out = ""
    var dash = false
    for ch in lowered.unicodeScalars {
        if ("a"..."z").contains(ch) || ("0"..."9").contains(ch) {
            if dash && !out.isEmpty { out.append("-") }
            dash = false
            out.unicodeScalars.append(ch)
        } else {
            dash = true
        }
    }
    var cut = String(out.prefix(max))
    while cut.hasSuffix("-") { cut.removeLast() }
    return cut
}

extension VenueArea {
    var width: CGFloat { x1 - x0 }
    var depth: CGFloat { z1 - z0 }
}

/// A party with no plan starts the Venue step from a copy of the built-in warehouse room.
func startingPlan() -> VenuePlan {
    var p = VenuePlan.warehouseRoom
    p.passZones = [:]
    return p
}

/// Whether `a` covers part of `stage` (touching edges is fine).
func overlapsStage(_ a: VenueArea, _ stage: VenueArea) -> Bool {
    let acrossX: Bool = a.x0 < stage.x1 && a.x1 > stage.x0
    let acrossZ: Bool = a.z0 < stage.z1 && a.z1 > stage.z0
    return acrossX && acrossZ
}

private func inside(_ a: VenueArea, _ p: VenuePlan) -> Bool {
    let inX: Bool = a.x0 >= p.minX && a.x1 <= p.maxX
    let inZ: Bool = a.z0 >= p.minZ && a.z1 <= p.maxZ
    return inX && inZ
}

/// `a0`..`a1` kept at least `minZoneSide` long (as the room allows) and moved inside `lo`..`hi`.
private func span(_ a0: CGFloat, _ a1: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> (CGFloat, CGFloat) {
    let len = min(max(a1 - a0, VenueRules.minZoneSide), hi - lo)
    var s0 = a0
    var s1 = len == a1 - a0 ? a1 : a0 + len
    if s0 < lo { s0 = lo; s1 = lo + len }
    if s1 > hi { s1 = hi; s0 = hi - len }
    return (max(s0, lo), min(s1, hi))
}

/// `a` made legal in `p`: at least 2 m a side, inside the room, and off the stage (moved the shortest way out
/// that stays in the room; if none does, squeezed into the space in front of the stage).
func fitArea(_ a: VenueArea, _ p: VenuePlan) -> VenueArea {
    let (x0, x1) = span(a.x0, a.x1, p.minX, p.maxX)
    let (z0, z1) = span(a.z0, a.z1, p.minZ, p.maxZ)
    let r = VenueArea(x0: x0, z0: z0, x1: x1, z1: z1)
    let st = p.stage
    if !overlapsStage(r, st) { return r }
    let w = x1 - x0
    let d = z1 - z0
    // Split into small steps: as one chained expression it timed out Swift's type checker.
    let candidates: [VenueArea] = [
        VenueArea(x0: x0, z0: st.z1, x1: x1, z1: st.z1 + d),       // in front of the stage
        VenueArea(x0: st.x1, z0: z0, x1: st.x1 + w, z1: z1),       // to its right
        VenueArea(x0: st.x0 - w, z0: z0, x1: st.x0, z1: z1),       // to its left
        VenueArea(x0: x0, z0: st.z0 - d, x1: x1, z1: st.z0),       // behind it
    ]
    func moved(_ c: VenueArea) -> CGFloat {
        let dx: CGFloat = abs(c.x0 - x0)
        let dz: CGFloat = abs(c.z0 - z0)
        return dx + dz
    }
    let legal: [VenueArea] = candidates.filter { inside($0, p) && !overlapsStage($0, st) }
    let out: VenueArea? = legal.min { moved($0) < moved($1) }
    if let out { return out }
    if p.maxZ <= st.z1 { return r } // no floor in front of the stage at all; the room bounds rule this out
    let (f0, f1) = span(st.z1, st.z1 + d, st.z1, p.maxZ)
    return VenueArea(x0: x0, z0: f0, x1: x1, z1: f1)
}

private extension VenuePlan {
    func withArea(_ id: String, _ area: VenueArea) -> VenuePlan {
        var p = self
        p.zones = zones.map { z in
            guard z.id == id else { return z }
            var c = z
            c.area = area
            return c
        }
        return p
    }
}

/// Moves zone `id` by `dx`, `dz` metres, kept inside the room and off the stage.
func moveZone(_ plan: VenuePlan, _ id: String, dx: CGFloat, dz: CGFloat) -> VenuePlan {
    guard let z = plan.zone(id), dx.isFinite, dz.isFinite else { return plan }
    let a = z.area
    let moved = VenueArea(x0: a.x0 + dx, z0: a.z0 + dz, x1: a.x1 + dx, z1: a.z1 + dz)
    return plan.withArea(id, fitArea(moved, plan))
}

/// Moves `edge` of zone `id` by `d` metres (positive = towards +x / away from the stage). The zone keeps at least
/// 2 m a side, stays inside the room, and an edge pulled onto the stage stops at the stage.
func resizeZone(_ plan: VenuePlan, _ id: String, _ edge: ZoneEdge, _ d: CGFloat) -> VenuePlan {
    guard let z = plan.zone(id), d.isFinite else { return plan }
    let a = z.area
    let st = plan.stage
    let m = VenueRules.minZoneSide
    var r = a
    switch edge {
    case .left: r.x0 = max(min(a.x0 + d, a.x1 - m), plan.minX)
    case .right: r.x1 = min(max(a.x1 + d, a.x0 + m), plan.maxX)
    case .front: r.z0 = max(min(a.z0 + d, a.z1 - m), plan.minZ)
    case .back: r.z1 = min(max(a.z1 + d, a.z0 + m), plan.maxZ)
    }
    if overlapsStage(r, st) && !overlapsStage(a, st) {
        switch edge {
        case .left: r.x0 = st.x1
        case .right: r.x1 = st.x0
        case .front: r.z0 = st.z1
        case .back: r.z1 = st.z0
        }
    }
    return plan.withArea(id, fitArea(r, plan))
}

private func uniqueZoneID(_ base: String, _ taken: Set<String>) -> String {
    if !taken.contains(base) { return base }
    var n = 2
    while true {
        let suffix = "-\(n)"
        var stem = String(base.prefix(32 - suffix.count))
        while stem.hasSuffix("-") { stem.removeLast() }
        let id = stem + suffix
        if !taken.contains(id) { return id }
        n += 1
    }
}

/// The first whole-metre spot for a `w` × `d` zone that covers no zone and not the stage: the row nearest the
/// stage (1 m back from its lip first), then the spot nearest the stage's centre line.
private func freeSpot(_ plan: VenuePlan, _ w: CGFloat, _ d: CGFloat) -> VenueArea? {
    let st = plan.stage
    let blocked = plan.zones.map(\.area) + [st]
    func free(_ a: VenueArea) -> Bool {
        inside(a, plan) && !blocked.contains { b in a.x0 < b.x1 && a.x1 > b.x0 && a.z0 < b.z1 && a.z1 > b.z0 }
    }
    let xLo = Int(ceil(plan.minX)), xHi = Int(floor(plan.maxX - w))
    guard xLo <= xHi else { return nil }
    for start in [Int(ceil(st.z1 + 1)), Int(ceil(plan.minZ))] {
        var z = start
        while CGFloat(z) + d <= plan.maxZ {
            let best = (xLo...xHi).map { x in VenueArea(x0: CGFloat(x), z0: CGFloat(z), x1: CGFloat(x) + w, z1: CGFloat(z) + d) }
                .filter(free)
                .min { abs($0.cx - st.cx) < abs($1.cx - st.cx) }
            if let best { return best }
            z += 1
        }
    }
    return nil
}

/// Adds a 6 × 4 m zone called `name` (upper case; "ZONE n" when blank) in the first free spot in front of the
/// stage, in a colour no zone uses yet. At `maxZones` the plan is returned unchanged.
func addZone(_ plan: VenuePlan, name: String) -> VenuePlan {
    guard plan.zones.count < VenueRules.maxZones else { return plan }
    let n = plan.zones.count + 1
    let trimmed = String(name.trimmingCharacters(in: .whitespaces).uppercased().prefix(40))
    let label = trimmed.isEmpty ? "ZONE \(n)" : trimmed
    let taken = Set(plan.zones.map(\.id))
    let slug = partySlug(name, max: 32)
    let id = uniqueZoneID(slug.isEmpty ? "zone-\(n)" : slug, taken)
    let w = min(6, plan.width)
    let d = min(4, plan.depth)
    let st = plan.stage
    let area = freeSpot(plan, w, d) ?? fitArea(
        VenueArea(x0: st.cx - w / 2, z0: st.z1 + 1, x1: st.cx + w / 2, z1: st.z1 + 1 + d), plan
    )
    let used = Set(plan.zones.map { $0.hex.uppercased() })
    let hex = zoneColorPresets.map(\.hex).first { !used.contains($0.uppercased()) }
        ?? zoneColorPresets[plan.zones.count % zoneColorPresets.count].hex
    let zone = VenueZone(id, label, hex, area, capacity: max(Int(w * d * 1.5), 1))
    var p = plan
    p.zones.append(zone)
    return p
}

/// Removes zone `id` unless one of `passes` stands in it (the reason names them) or it is the last zone (the
/// server needs one). A removed default zone hands over to the first zone left.
func removeZone(_ plan: VenuePlan, _ id: String, passes: [PartyDraft.Tier]) -> ZoneRemoval {
    guard let zone = plan.zone(id) else { return .refused("That zone is already gone.") }
    let users = passes.filter { $0.zoneID == id }.map { $0.name.trimmingCharacters(in: .whitespaces).isEmpty ? $0.passID : $0.name }
    if !users.isEmpty {
        let who = users.count == 1 ? "\(users[0]) uses" : "\(users.dropLast().joined(separator: ", ")) and \(users.last!) use"
        return .refused("\(who) \(zone.name). Pick another zone for it on the Passes step first.")
    }
    if plan.zones.count <= 1 { return .refused("A room needs at least one zone.") }
    var p = plan
    p.zones = plan.zones.filter { $0.id != id }
    if plan.defaultZone == id { p.defaultZone = p.zones[0].id }
    return .removed(p)
}

private extension VenuePlan {
    var centreX: CGFloat { (minX + maxX) / 2 }
}

/// The smallest and largest room width: wide enough for the stage (the room stays centred), at most 500 m.
private func widthBounds(_ plan: VenuePlan) -> (CGFloat, CGFloat) {
    let cx = plan.centreX
    let st = plan.stage
    let lo = max(2 * max(cx - st.x0, st.x1 - cx), VenueRules.minZoneSide)
    return (lo, min(VenueRules.maxRoomSpan, 2 * (VenueRules.maxCoord - abs(cx))))
}

/// The smallest and largest room depth: the stage plus 2 m of floor in front of it, at most 500 m.
private func depthBounds(_ plan: VenuePlan) -> (CGFloat, CGFloat) {
    (plan.stage.z1 + VenueRules.minZoneSide - plan.minZ, min(VenueRules.maxRoomSpan, VenueRules.maxCoord - plan.minZ))
}

/// The widths the room may take (for the hint). An imported plan where no width fits both rules gets just its own.
func roomWidthRange(_ plan: VenuePlan) -> ClosedRange<CGFloat> {
    let (lo, hi) = widthBounds(plan)
    return lo > hi ? plan.width...plan.width : lo...hi
}

/// The depths the room may take (for the hint); as `roomWidthRange`.
func roomDepthRange(_ plan: VenuePlan) -> ClosedRange<CGFloat> {
    let (lo, hi) = depthBounds(plan)
    return lo > hi ? plan.depth...plan.depth : lo...hi
}

/// The room resized to `width` × `depth` metres (clamped to the ranges above). It stays centred across and keeps
/// its front wall; zones and landmarks are pulled back inside (zones also stay off the stage).
func resizeRoom(_ plan: VenuePlan, width: CGFloat, depth: CGFloat) -> VenuePlan {
    guard width.isFinite, depth.isFinite else { return plan }
    let cx = plan.centreX
    let st = plan.stage
    let (wMin, wMax) = widthBounds(plan)
    let (dMin, dMax) = depthBounds(plan)
    var room = plan
    if wMin <= wMax {
        let w = min(max(width, wMin), wMax)
        room.minX = max(min(cx - w / 2, st.x0), -VenueRules.maxCoord)
        room.maxX = min(max(cx + w / 2, st.x1), VenueRules.maxCoord)
    }
    if dMin <= dMax {
        room.maxZ = min(max(plan.minZ + min(max(depth, dMin), dMax), st.z1), VenueRules.maxCoord)
    }
    let fitted = room
    room.zones = fitted.zones.map { z in var c = z; c.area = fitArea(z.area, fitted); return c }
    room.landmarks = fitted.landmarks.map { l in
        var c = l
        c.x = min(max(l.x, fitted.minX), fitted.maxX)
        c.z = min(max(l.z, fitted.minZ), fitted.maxZ)
        return c
    }
    return room
}

/// "40" or "24.5".
func venueMetres(_ v: CGFloat) -> String {
    v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", locale: Locale(identifier: "en_US"), Double(v))
}

// MARK: - Validation (Android validateParty's venue part, wallet_private.party_problem)

/// A venue rule the draft breaks: the server's field name, the 0-based position, and the message to show.
struct VenueProblem: Equatable {
    let field: String
    let index: Int?
    let message: String
}

/// Android `PartyEditorStore.problemMessage` for the venue fields.
func venueProblemMessage(_ field: String) -> String {
    switch field {
    case "passes.zone_id": "Pick a zone from the venue plan."
    case "venue_plan": "The room is 1 to 500 m each way."
    case "venue_plan.stage": "The stage must sit inside the room."
    case "venue_plan.zones": "Add 1 to 20 zones."
    case "venue_plan.zones.id": "Each zone needs its own ID."
    case "venue_plan.zones.name": "Name this zone (up to 40 characters)."
    case "venue_plan.zones.color": "Pick a colour."
    case "venue_plan.zones.area": "Keep this zone inside the room."
    case "venue_plan.zones.elevation": "Height is 0 to 20 m."
    case "venue_plan.zones.capacity": "Capacity is 1 to 1,00,000."
    case "venue_plan.zones.view": "Keep the view under 60 characters."
    case "venue_plan.zones.entry": "Keep the entry under 60 characters."
    case "venue_plan.zones.includes": "Up to 10 items, each up to 60 characters."
    case "venue_plan.zones.crowd_density": "Crowd density is above 0 and at most 10 per m²."
    case "venue_plan.landmarks": "Landmarks need a label (up to 20 characters) and must sit inside the room."
    case "venue_plan.default_zone": "Pick where passes with no zone stand."
    default: field.hasPrefix("venue_plan") ? "The venue plan has a problem." : "Check this and try again."
    }
}

/// Trimmed length >= lo and raw length <= hi, in code points (the server's `party_str`).
private func strOk(_ s: String, _ lo: Int, _ hi: Int) -> Bool {
    s.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count >= lo && s.unicodeScalars.count <= hi
}

private let subIDRule = /^[a-z0-9-]{1,32}$/
private let hexRule = /^#[0-9A-Fa-f]{6}$/

private func areaOk(_ a: VenueArea, _ p: VenuePlan) -> Bool {
    let finite: Bool = [a.x0, a.z0, a.x1, a.z1].allSatisfy(\.isFinite)
    let ordered: Bool = a.x0 < a.x1 && a.z0 < a.z1
    return finite && ordered && inside(a, p)
}

extension PartyDraft {
    /// The venue plan rules and each pass's `zone_id`, in the server's order and with its field names.
    var venueProblems: [VenueProblem] {
        var out: [VenueProblem] = []
        func bad(_ field: String, _ index: Int? = nil) {
            out.append(VenueProblem(field: field, index: index, message: venueProblemMessage(field)))
        }
        var zoneIDs: [String] = []
        if let plan = venuePlan {
            let coords = [plan.minX, plan.maxX, plan.minZ, plan.maxZ]
            let limit: CGFloat = 500
            let inRange: Bool = coords.allSatisfy { $0.isFinite && abs($0) <= limit }
            let ordered: Bool = plan.minX < plan.maxX && plan.minZ < plan.maxZ
            let width: CGFloat = plan.maxX - plan.minX
            let depth: CGFloat = plan.maxZ - plan.minZ
            let roomOk = inRange && ordered && width <= limit && depth <= limit
            if !roomOk {
                bad("venue_plan")
            } else {
                if !areaOk(plan.stage, plan) { bad("venue_plan.stage") }
                if !(1...20).contains(plan.zones.count) { bad("venue_plan.zones") }
                for (i, z) in plan.zones.enumerated() {
                    if z.id.wholeMatch(of: subIDRule) == nil || zoneIDs.contains(z.id) { bad("venue_plan.zones.id", i) }
                    zoneIDs.append(z.id)
                    if !strOk(z.name, 1, 40) { bad("venue_plan.zones.name", i) }
                    if z.hex.wholeMatch(of: hexRule) == nil { bad("venue_plan.zones.color", i) }
                    if !areaOk(z.area, plan) { bad("venue_plan.zones.area", i) }
                    if !(z.elevation.isFinite && (0...20).contains(z.elevation)) { bad("venue_plan.zones.elevation", i) }
                    if !(1...100_000).contains(z.capacity) { bad("venue_plan.zones.capacity", i) }
                    if !strOk(z.view, 0, 60) { bad("venue_plan.zones.view", i) }
                    if !strOk(z.entry, 0, 60) { bad("venue_plan.zones.entry", i) }
                    if z.includes.count > 10 || z.includes.contains(where: { !strOk($0, 1, 60) }) { bad("venue_plan.zones.includes", i) }
                    if !(z.crowdDensity.isFinite && z.crowdDensity > 0 && z.crowdDensity <= 10) { bad("venue_plan.zones.crowd_density", i) }
                }
                if plan.landmarks.count > 20 {
                    bad("venue_plan.landmarks")
                } else {
                    for (i, l) in plan.landmarks.enumerated() {
                        let isIn = l.x.isFinite && l.z.isFinite && (plan.minX...plan.maxX).contains(l.x) && (plan.minZ...plan.maxZ).contains(l.z)
                        if !strOk(l.label, 1, 20) || !isIn { bad("venue_plan.landmarks", i) }
                    }
                }
                if let d = plan.defaultZone, !zoneIDs.contains(d) { bad("venue_plan.default_zone") }
            }
        }
        for (i, p) in passes.enumerated() {
            if let z = p.zoneID, !zoneIDs.contains(z) { bad("passes.zone_id", i) }
        }
        return out
    }

    /// A venue problem as one line: "Pass 2: …" for a pass, the zone's name first when it is about one zone.
    func venueProblemLine(_ p: VenueProblem) -> String {
        if p.field == "passes.zone_id", let i = p.index { return "Pass \(i + 1): \(p.message)" }
        if p.field.hasPrefix("venue_plan.zones."), let i = p.index, let z = venuePlan?.zones[safe: i] {
            let name = z.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Zone \(i + 1)" : z.name
            return "\(name): \(p.message)"
        }
        return p.message
    }

    // MARK: Venue edits (Android PartyEditorStore's Venue section)

    /// Gives the party its own plan, a copy of the built-in warehouse room. Passes with no zone keep the zone the
    /// built-in room gave them (their `zone_id` is set), so nobody's spot moves.
    mutating func startCustomPlan() {
        guard venuePlan == nil else { return }
        venuePlan = startingPlan()
        for i in passes.indices where passes[i].zoneID == nil {
            passes[i].zoneID = VenuePlan.warehouseRoom.passZones[passes[i].passID]
        }
    }

    /// Drops the party's own plan for the built-in room. Refused (the reason is returned) while a pass stands in a
    /// zone the built-in room wouldn't put it in; a pass the built-in room places the same way loses its `zone_id`.
    mutating func useBuiltInRoom() -> String? {
        guard venuePlan != nil else { return nil }
        let stuck = passes.filter { $0.zoneID != nil && $0.zoneID != VenuePlan.warehouseRoom.passZones[$0.passID] }
        if !stuck.isEmpty {
            let names = stuck.map { $0.name.trimmingCharacters(in: .whitespaces).isEmpty ? $0.passID : $0.name }
            return "\(names.joined(separator: ", ")): set the zone to None on the Passes step first."
        }
        venuePlan = nil
        for i in passes.indices { passes[i].zoneID = nil }
        return nil
    }

    mutating func editPlan(_ change: (VenuePlan) -> VenuePlan) {
        guard let plan = venuePlan else { return }
        venuePlan = change(plan)
    }

    mutating func editZone(_ id: String, _ change: (inout VenueZone) -> Void) {
        guard let i = venuePlan?.zones.firstIndex(where: { $0.id == id }) else { return }
        change(&venuePlan!.zones[i])
    }

    /// Adds a zone and returns its id, or nil at the 20-zone limit.
    mutating func addVenueZone() -> String? {
        guard let plan = venuePlan, plan.zones.count < VenueRules.maxZones else { return nil }
        let next = addZone(plan, name: "")
        venuePlan = next
        return next.zones.last?.id
    }

    /// Removes zone `id`; returns why not when a pass uses it or it's the last one.
    mutating func removeVenueZone(_ id: String) -> String? {
        guard let plan = venuePlan else { return nil }
        switch removeZone(plan, id, passes: passes) {
        case .refused(let reason): return reason
        case .removed(let p): venuePlan = p; return nil
        }
    }

    /// Where passes with no zone stand.
    mutating func setDefaultZone(_ id: String) {
        editPlan { p in
            guard p.zone(id) != nil else { return p }
            var c = p
            c.defaultZone = id
            return c
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
