//
//  VenuePlan.swift
//  The room plan behind the event page's "VENUE MAP" (Android VenueZones.kt + StageCamera.kt).
//  x runs across the room (0 = centre of the stage), z runs away from the stage front (0 = stage lip,
//  negative = on stage), y is up. The map and the 3D view share it.
//

import Foundation
import Supabase
import SwiftUI

// MARK: - Model

struct VenueArea: Codable, Hashable {
    var x0: CGFloat, z0: CGFloat, x1: CGFloat, z1: CGFloat
    var cx: CGFloat { (x0 + x1) / 2 }
    var cz: CGFloat { (z0 + z1) / 2 }
}

struct VenueLandmark: Codable, Hashable {
    var label: String
    var x: CGFloat
    var z: CGFloat
}

/// A standing area sold as its own ticket. All facts are fixed properties of the room, never live data.
struct VenueZone: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    /// "#RRGGBB"
    var hex: String
    var area: VenueArea
    /// Floor height above the main floor, for raised decks.
    var elevation: CGFloat = 0
    var capacity: Int
    var view: String = ""
    var entry: String = ""
    var includes: [String] = []
    /// People per square metre when full, for the 3D crowd.
    var crowdDensity: CGFloat = 1.5

    init(_ id: String, _ name: String, _ hex: String, _ area: VenueArea, elevation: CGFloat = 0, capacity: Int,
         view: String = "", entry: String = "", includes: [String] = [], crowdDensity: CGFloat = 1.5) {
        self.id = id; self.name = name; self.hex = hex; self.area = area; self.elevation = elevation
        self.capacity = capacity; self.view = view; self.entry = entry; self.includes = includes
        self.crowdDensity = crowdDensity
    }

    enum CodingKeys: String, CodingKey {
        case id, name, area, elevation, capacity, view, entry, includes
        case hex = "color", crowdDensity = "crowd_density"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        hex = try c.decode(String.self, forKey: .hex)
        area = try c.decode(VenueArea.self, forKey: .area)
        elevation = try c.decodeIfPresent(CGFloat.self, forKey: .elevation) ?? 0
        capacity = Int(try c.decode(Double.self, forKey: .capacity))
        view = try c.decodeIfPresent(String.self, forKey: .view) ?? ""
        entry = try c.decodeIfPresent(String.self, forKey: .entry) ?? ""
        includes = try c.decodeIfPresent([String].self, forKey: .includes) ?? []
        crowdDensity = try c.decodeIfPresent(CGFloat.self, forKey: .crowdDensity) ?? 1.5
    }

    /// Android's `VenueZone` serializer: every field, defaults included.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(hex, forKey: .hex)
        try c.encode(area, forKey: .area)
        try c.encode(elevation, forKey: .elevation)
        try c.encode(capacity, forKey: .capacity)
        try c.encode(view, forKey: .view)
        try c.encode(entry, forKey: .entry)
        try c.encode(includes, forKey: .includes)
        try c.encode(crowdDensity, forKey: .crowdDensity)
    }

    var color: Color {
        let raw = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        return Color(hex: UInt32(raw, radix: 16) ?? 0xF2051F)
    }

    /// "1–8 M" from the stage lip.
    var distanceLabel: String {
        let near = max(0, Int(area.z0.rounded()))
        let far = Int(area.z1.rounded())
        return "\(near)–\(far) M"
    }

    /// The preview camera: at the back of the zone, raised above head height so the crowd reads as a field.
    var eye: V3 { V3(area.cx, elevation + 4.6, area.z1 - 1) }
}

struct VenuePlan: Codable, Hashable {
    var minX: CGFloat, maxX: CGFloat, minZ: CGFloat, maxZ: CGFloat
    var stage: VenueArea
    var zones: [VenueZone]
    var landmarks: [VenueLandmark] = []
    /// Ticket id → zone id. Not part of the stored plan: derived from each pass's `zone_id`.
    var passZones: [String: String] = [:]
    var defaultZone: String? = nil

    enum CodingKeys: String, CodingKey {
        case stage, zones, landmarks
        case minX = "min_x", maxX = "max_x", minZ = "min_z", maxZ = "max_z", defaultZone = "default_zone"
    }

    init(minX: CGFloat, maxX: CGFloat, minZ: CGFloat, maxZ: CGFloat, stage: VenueArea, zones: [VenueZone],
         landmarks: [VenueLandmark] = [], passZones: [String: String] = [:], defaultZone: String? = nil) {
        self.minX = minX; self.maxX = maxX; self.minZ = minZ; self.maxZ = maxZ; self.stage = stage
        self.zones = zones; self.landmarks = landmarks; self.passZones = passZones; self.defaultZone = defaultZone
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minX = try c.decode(CGFloat.self, forKey: .minX)
        maxX = try c.decode(CGFloat.self, forKey: .maxX)
        minZ = try c.decode(CGFloat.self, forKey: .minZ)
        maxZ = try c.decode(CGFloat.self, forKey: .maxZ)
        stage = try c.decode(VenueArea.self, forKey: .stage)
        zones = try c.decode([VenueZone].self, forKey: .zones)
        landmarks = try c.decodeIfPresent([VenueLandmark].self, forKey: .landmarks) ?? []
        defaultZone = try c.decodeIfPresent(String.self, forKey: .defaultZone)
        if zones.isEmpty { throw DecodingError.dataCorruptedError(forKey: .zones, in: c, debugDescription: "No zones") }
    }

    /// Android's `VenuePlan` serializer: `passZones` is never stored, a null `default_zone` is left out.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(minX, forKey: .minX)
        try c.encode(maxX, forKey: .maxX)
        try c.encode(minZ, forKey: .minZ)
        try c.encode(maxZ, forKey: .maxZ)
        try c.encode(stage, forKey: .stage)
        try c.encode(zones, forKey: .zones)
        try c.encode(landmarks, forKey: .landmarks)
        try c.encodeIfPresent(defaultZone, forKey: .defaultZone)
    }

    var width: CGFloat { maxX - minX }
    var depth: CGFloat { maxZ - minZ }
    func zone(_ id: String?) -> VenueZone? { zones.first { $0.id == id } }
    /// The zone a ticket tier stands in.
    func zoneFor(_ pass: Pass) -> VenueZone { zone(passZones[pass.id]) ?? zone(defaultZone) ?? zones[0] }
}

// MARK: - The built-in room

enum VenueZoneColors {
    static let pit = "#F2051F"
    static let floor = "#5CE1E6"
    static let deck = "#FFC34D"
}

extension VenuePlan {
    /// One warehouse-style room: stage, front pit, main floor, raised VIP deck. The plan for a party that has none.
    static let warehouseRoom = VenuePlan(
        minX: -20, maxX: 20, minZ: -7, maxZ: 32,
        stage: VenueArea(x0: -9, z0: -6, x1: 9, z1: 0),
        zones: [
            VenueZone("pit", "FRONT PIT", VenueZoneColors.pit, VenueArea(x0: -9, z0: 1, x1: 9, z1: 8),
                      capacity: 150, view: "Front centre", entry: "Gate A",
                      includes: ["Barrier access", "Re-entry wristband"], crowdDensity: 2.4),
            VenueZone("floor", "MAIN FLOOR", VenueZoneColors.floor, VenueArea(x0: -16, z0: 10, x1: 16, z1: 22),
                      capacity: 600, view: "Centre floor", entry: "Gate A", includes: ["Main floor", "All bars"]),
            VenueZone("deck", "VIP DECK", VenueZoneColors.deck, VenueArea(x0: -8, z0: 24.5, x1: 8, z1: 30.5), elevation: 2.4,
                      capacity: 60, view: "Above crowd", entry: "Gate B",
                      includes: ["Private bar", "Seating", "Own toilets"], crowdDensity: 0.6),
        ],
        landmarks: [
            VenueLandmark(label: "BAR", x: -17.5, z: 16),
            VenueLandmark(label: "WATER", x: 17.5, z: 9),
            VenueLandmark(label: "MEDIC", x: 17.5, z: 27),
            VenueLandmark(label: "EXIT", x: -15, z: 30.5),
        ],
        passZones: ["p1": "floor", "p2": "floor", "general": "floor", "pit": "pit", "deck": "deck"],
        defaultZone: "floor"
    )
}

// MARK: - Fetch (PartyRow on iOS doesn't carry venue_plan)

@MainActor
enum VenuePlanLoader {
    private struct Row: Decodable {
        struct PassRow: Decodable {
            let id: String
            let zoneId: String?
            enum CodingKeys: String, CodingKey { case id, zoneId = "zone_id" }
        }
        let venuePlan: VenuePlan?
        let passes: [PassRow]?
        enum CodingKeys: String, CodingKey { case venuePlan = "venue_plan", passes }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            venuePlan = try? c.decodeIfPresent(VenuePlan.self, forKey: .venuePlan)
            passes = try? c.decodeIfPresent([PassRow].self, forKey: .passes)
        }
    }

    private static var cache: [String: VenuePlan] = [:]

    /// What the page shows before (or without) the server's answer.
    static func cached(_ eventID: String) -> VenuePlan { cache[eventID] ?? .warehouseRoom }

    /// The party's room plan with pass → zone from each pass's `zone_id`; the warehouse room when it has none.
    static func load(_ eventID: String) async -> VenuePlan {
        if let hit = cache[eventID] { return hit }
        guard UUID(uuidString: eventID) != nil, let client = try? SupabaseManager.shared.makeClient() else {
            return .warehouseRoom
        }
        do {
            let data = try await client.from("parties").select("venue_plan,passes")
                .eq("id", value: eventID).single().execute().data
            let row = try JSONDecoder().decode(Row.self, from: data)
            let derived = Dictionary((row.passes ?? []).compactMap { p in p.zoneId.map { (p.id, $0) } },
                                     uniquingKeysWith: { a, _ in a })
            var plan: VenuePlan
            if var own = row.venuePlan {
                own.passZones = derived
                plan = own
            } else {
                plan = .warehouseRoom
                plan.passZones.merge(derived) { _, new in new }
            }
            cache[eventID] = plan
            return plan
        } catch {
            return .warehouseRoom
        }
    }
}

// MARK: - Camera (Android StageCamera.kt)

/// A point in room metres.
struct V3: Hashable {
    var x: CGFloat, y: CGFloat, z: CGFloat
    init(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) { self.x = x; self.y = y; self.z = z }
}

/// A projected point: screen position plus camera depth (metres) for sizing and draw order.
struct Projected {
    let x: CGFloat, y: CGFloat, depth: CGFloat
    var point: CGPoint { CGPoint(x: x, y: y) }
}

/// A pinhole camera standing at `eye`, facing the stage at `target`, turned by `yawOffset` radians.
struct StageCamera {
    static let near: CGFloat = 0.3
    /// How far a raver can turn either way, in radians.
    static let maxLook: CGFloat = 0.75

    private let ex: CGFloat, ey: CGFloat, ez: CGFloat
    private let cy: CGFloat, sy: CGFloat, cp: CGFloat, sp: CGFloat
    private let width: CGFloat, height: CGFloat
    private let focal: CGFloat

    init(eye: V3, target: V3, yawOffset: CGFloat, width: CGFloat, height: CGFloat, fovDegrees: CGFloat = 68) {
        ex = eye.x; ey = eye.y; ez = eye.z
        self.width = width; self.height = height
        focal = (width / 2) / tan(fovDegrees / 2 * .pi / 180)
        let dx = target.x - eye.x, dy = target.y - eye.y, dz = target.z - eye.z
        let flat = (dx * dx + dz * dz).squareRoot()
        // Facing -z is yaw 0; positive yaw turns right.
        let yaw = atan2(dx, -dz) + yawOffset
        let pitch = atan2(dy, flat)
        cy = cos(yaw); sy = sin(yaw); cp = cos(pitch); sp = sin(pitch)
    }

    /// Camera-space (right, up, forward).
    func toCamera(_ p: V3) -> V3 {
        let dx = p.x - ex, dy = p.y - ey, dz = p.z - ez
        let right = dx * cy + dz * sy
        let fwdFlat = dx * sy - dz * cy
        let forward = fwdFlat * cp + dy * sp
        let up = dy * cp - fwdFlat * sp
        return V3(right, up, forward)
    }

    func projectCamera(_ c: V3) -> Projected? {
        guard c.z >= Self.near else { return nil }
        return Projected(x: width / 2 + focal * c.x / c.z, y: height / 2 - focal * c.y / c.z, depth: c.z)
    }

    func project(_ p: V3) -> Projected? { projectCamera(toCamera(p)) }

    /// Projects a segment, clipped at the near plane; nil when it is wholly behind the camera.
    func segment(_ a: V3, _ b: V3) -> (Projected, Projected)? {
        var ca = toCamera(a), cb = toCamera(b)
        if ca.z < Self.near && cb.z < Self.near { return nil }
        if ca.z < Self.near { ca = clip(cb, ca) }
        if cb.z < Self.near { cb = clip(ca, cb) }
        guard let pa = projectCamera(ca), let pb = projectCamera(cb) else { return nil }
        return (pa, pb)
    }

    /// World-space size of `metres` at `depth`, in points.
    func scale(_ metres: CGFloat, _ depth: CGFloat) -> CGFloat { focal * metres / depth }

    private func clip(_ inside: V3, _ outside: V3) -> V3 {
        let t = (inside.z - Self.near) / (inside.z - outside.z)
        return V3(inside.x + (outside.x - inside.x) * t, inside.y + (outside.y - inside.y) * t, Self.near)
    }
}
