import Foundation
import Observation
import Supabase

/// An editable party, saved through `party_save(p)` (supabase/migrations/202611210010_parties.sql, shared
/// with Android). `venuePlan` nil is the built-in warehouse room; the Venue step edits the party's own plan
/// (VenueEditing.swift / VenueEditorView.swift, a port of Android's venue editor).
struct PartyDraft: Equatable {
    struct Slot: Equatable, Identifiable { var id = UUID(); var time = ""; var artist = ""; var isHeadline = false }
    struct Tier: Equatable, Identifiable {
        var id = UUID()
        var passID = ""
        var name = ""
        var price = ""
        var capacity = ""
        var perks = ""
        var zoneID: String?
    }

    var id = ""
    var name = ""
    var venue = ""
    var city = ""
    var address = ""
    var startsAt = Calendar.current.date(bySettingHour: 21, minute: 0, second: 0, of: .now.addingTimeInterval(7 * 86_400)) ?? .now
    var endsAt = Calendar.current.date(bySettingHour: 4, minute: 0, second: 0, of: .now.addingTimeInterval(8 * 86_400)) ?? .now
    var genres = ""
    var about = ""
    var aboutTitle = ""
    var posterPath = ""
    var lineup: [Slot] = []
    var passes: [Tier] = [Tier(passID: "p1", name: "Phase 1")]
    /// The party's own room plan; nil = the app's built-in warehouse room (saved as `venue_plan: null`).
    var venuePlan: VenuePlan? = nil
    /// A stored plan this app couldn't read: sent back untouched, and the Venue step says it can't be edited here.
    var unreadablePlan: Any? = nil

    static func == (a: PartyDraft, b: PartyDraft) -> Bool {
        a.id == b.id && a.name == b.name && a.venue == b.venue && a.city == b.city && a.address == b.address
            && a.startsAt == b.startsAt && a.endsAt == b.endsAt && a.genres == b.genres && a.about == b.about
            && a.aboutTitle == b.aboutTitle && a.posterPath == b.posterPath && a.lineup == b.lineup && a.passes == b.passes
            && a.venuePlan == b.venuePlan && (a.unreadablePlan == nil) == (b.unreadablePlan == nil)
    }

    /// `venue_plan` as sent to `party_save`: the plan's JSON (Android's VenuePlan serialization), or null.
    var venuePlanJSON: Any {
        if let plan = venuePlan,
           let data = try? JSONEncoder().encode(plan),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            return obj
        }
        return unreadablePlan ?? NSNull()
    }

    /// A URL-safe id from the name ("Void Frequency 2" → "void-frequency-2").
    static func slug(_ name: String) -> String {
        let lowered = name.lowercased().folding(options: .diacriticInsensitive, locale: .current)
        let mapped = lowered.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        let collapsed = mapped.split(separator: "-").joined(separator: "-")
        return String(collapsed.prefix(64))
    }

    /// The same first checks as the server, so most mistakes show before sending.
    var problems: [String] {
        var out: [String] = []
        if id.range(of: "^[a-z0-9-]{3,64}$", options: .regularExpression) == nil { out.append("Page id: 3–64 lowercase letters, numbers or dashes.") }
        if name.trimmingCharacters(in: .whitespaces).isEmpty || name.count > 80 { out.append("Name: 1–80 characters.") }
        if venue.trimmingCharacters(in: .whitespaces).isEmpty || venue.count > 120 { out.append("Venue: 1–120 characters.") }
        if city.trimmingCharacters(in: .whitespaces).isEmpty || city.count > 60 { out.append("City: 1–60 characters.") }
        if address.count > 200 { out.append("Address: 200 characters or fewer.") }
        if endsAt <= startsAt { out.append("Ends must be after starts.") }
        if passes.isEmpty || passes.count > 20 { out.append("Add 1–20 passes.") }
        var seen = Set<String>()
        for (i, p) in passes.enumerated() {
            if p.passID.range(of: "^[a-z0-9-]{1,32}$", options: .regularExpression) == nil || !seen.insert(p.passID).inserted {
                out.append("Pass \(i + 1): a unique short id (letters, numbers, dashes).")
            }
            if p.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Pass \(i + 1): add a name.") }
            if Int(p.price) == 0 {
                // Host a Party requests may ask for free tickets; the server only publishes priced passes.
                out.append("Pass \(i + 1): free tickets can't be published yet. Set a price of at least ₹1.")
            } else if !(1...1_000_000).contains(Int(p.price) ?? 0) {
                out.append("Pass \(i + 1): price ₹1–₹10,00,000.")
            }
            if !(1...100_000).contains(Int(p.capacity) ?? 0) { out.append("Pass \(i + 1): capacity 1–1,00,000.") }
        }
        for (i, s) in lineup.enumerated() where s.time.trimmingCharacters(in: .whitespaces).isEmpty || s.artist.trimmingCharacters(in: .whitespaces).isEmpty {
            out.append("Lineup slot \(i + 1): add a time and an artist.")
        }
        out.append(contentsOf: venueProblems.map(venueProblemLine))
        return out
    }

    func body(isNew: Bool) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        var p: [String: Any] = [
            "id": id, "name": name, "venue": venue, "city": city, "address": address,
            "starts_at": iso.string(from: startsAt), "ends_at": iso.string(from: endsAt),
            "genres": genres.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            "about": about, "about_title": aboutTitle, "poster_path": posterPath,
            "lineup": lineup.map { ["time": $0.time, "artist": $0.artist, "is_headline": $0.isHeadline] as [String: Any] },
            "passes": passes.map { t -> [String: Any] in
                var d: [String: Any] = [
                    "id": t.passID, "name": t.name, "price": Int(t.price) ?? 0, "capacity": Int(t.capacity) ?? 0,
                    "perks": t.perks.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                ]
                d["zone_id"] = t.zoneID ?? NSNull()
                return d
            },
            "venue_plan": venuePlanJSON,
        ]
        if isNew { p["is_new"] = true }
        return p
    }

    init() {}

    /// From a raw `public.parties` row.
    init(row: [String: Any]) {
        id = row["id"] as? String ?? ""
        name = row["name"] as? String ?? ""
        venue = row["venue"] as? String ?? ""
        city = row["city"] as? String ?? ""
        address = row["address"] as? String ?? ""
        if let s = row["starts_at"] as? String, let d = PartyRow.date(s) { startsAt = d }
        if let s = row["ends_at"] as? String, let d = PartyRow.date(s) { endsAt = d }
        genres = (row["genres"] as? [String] ?? []).joined(separator: ", ")
        about = row["about"] as? String ?? ""
        aboutTitle = row["about_title"] as? String ?? ""
        posterPath = row["poster_path"] as? String ?? ""
        lineup = (row["lineup"] as? [[String: Any]] ?? []).map {
            Slot(time: $0["time"] as? String ?? "", artist: $0["artist"] as? String ?? "", isHeadline: $0["is_headline"] as? Bool ?? false)
        }
        passes = (row["passes"] as? [[String: Any]] ?? []).map {
            Tier(passID: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "",
                 price: ($0["price"] as? NSNumber).map { "\($0.intValue)" } ?? "",
                 capacity: ($0["capacity"] as? NSNumber).map { "\($0.intValue)" } ?? "",
                 perks: ($0["perks"] as? [String] ?? []).joined(separator: ", "),
                 zoneID: $0["zone_id"] as? String)
        }
        if let plan = row["venue_plan"], !(plan is NSNull) {
            if let data = try? JSONSerialization.data(withJSONObject: plan),
               let typed = try? JSONDecoder().decode(VenuePlan.self, from: data) {
                venuePlan = typed
            } else {
                unreadablePlan = plan
            }
        }
    }
}

/// One row in the super admin's party pages list.
struct PartyPage: Identifiable, Hashable {
    let id: String
    let name: String
    let venue: String
    let city: String
    let status: String
    var startsAt: Date? = nil
    var statusLabel: String { status == "published" ? "Live" : (status == "cancelled" ? "Cancelled" : "Draft") }
}

@MainActor
@Observable
final class PartyEditorStore {
    private(set) var pages: [PartyPage] = []
    private(set) var rows: [String: [String: Any]] = [:]
    private(set) var listError: String?
    private(set) var busy = false
    /// True once the first page list load has finished (loaded or failed).
    private(set) var loadedOnce = false

    /// Every party the caller may read (a super admin's RLS includes drafts).
    func loadPages() async {
        defer { loadedOnce = true }
        do {
            let data = try await SupabaseManager.shared.makeClient().from("parties").select()
                .order("starts_at", ascending: false).execute().data
            let list = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
            rows = Dictionary(list.compactMap { r in (r["id"] as? String).map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
            pages = list.compactMap { r in
                guard let id = r["id"] as? String else { return nil }
                return PartyPage(id: id, name: r["name"] as? String ?? id, venue: r["venue"] as? String ?? "",
                                 city: r["city"] as? String ?? "", status: r["status"] as? String ?? "draft",
                                 startsAt: (r["starts_at"] as? String).flatMap(PartyRow.date))
            }
            listError = nil
        } catch {
            listError = "Couldn't load party pages. Check your connection."
        }
    }

    func draft(for id: String) -> PartyDraft? { rows[id].map(PartyDraft.init(row:)) }
    func status(for id: String) -> String? { rows[id]?["status"] as? String }

    /// `party_save(p)`. Nil when saved, else the message to show.
    func save(_ draft: PartyDraft, isNew: Bool) async -> String? {
        if let first = draft.problems.first { return first }
        busy = true
        defer { busy = false }
        do {
            let client = try SupabaseManager.shared.makeClient()
            let json = try JSONSerialization.data(withJSONObject: ["p": draft.body(isNew: isNew)])
            let params = try JSONDecoder().decode(AnyJSON.self, from: json)
            let r: RPCReply = try await client.rpc("party_save", params: params).execute().value
            if r.ok { await loadPages(); return nil }
            return saveMessage(r)
        } catch {
            return "Couldn't save. Check your connection and try again."
        }
    }

    /// `party_set_status(p_id, p_status)`: draft, published or cancelled. Nil when done.
    func setStatus(_ id: String, _ status: String) async -> String? {
        busy = true
        defer { busy = false }
        do {
            let r: RPCReply = try await SupabaseManager.shared.makeClient()
                .rpc("party_set_status", params: ["p_id": id, "p_status": status]).execute().value
            if r.ok { await loadPages(); return nil }
            return saveMessage(r)
        } catch {
            return "Couldn't update. Check your connection and try again."
        }
    }

    /// `party_delete(p_id)` (super admins): removes the party page. Nil when done, else the message.
    func delete(_ id: String) async -> String? {
        busy = true
        defer { busy = false }
        do {
            let r: RPCReply = try await SupabaseManager.shared.makeClient()
                .rpc("party_delete", params: ["p_id": id]).execute().value
            if r.ok { await loadPages(); return nil }
            if r.code == "HAS_SALES" { return "This party has paid passes. Cancel it first (that refunds everyone), then delete it." }
            return saveMessage(r)
        } catch {
            return "Couldn't delete. Check your connection and try again."
        }
    }

    /// Uploads a JPEG poster to `party-posters/<party id>/<uuid>.jpg`. Returns the path, or throws.
    func uploadPoster(partyID: String, jpeg: Data) async throws -> String {
        let path = "\(partyID)/\(UUID().uuidString.lowercased()).jpg"
        try await SupabaseManager.shared.makeClient().storage.from("party-posters")
            .upload(path, data: jpeg, options: FileOptions(contentType: "image/jpeg", upsert: false))
        return path
    }

    private func saveMessage(_ r: RPCReply) -> String {
        switch r.code {
        case "NOT_ADMIN": return "You can't edit this party. Ask the RAVERS.IN team to make you its admin."
        case "NO_PASS": return "Your party pass was taken back. Ask the RAVERS.IN team for a new one."
        case "PASS_SOLD": return "A pass that has sales can't be removed, repriced or cut below what's sold."
        case "BAD_REQUEST":
            if r.field == "id" { return "That page id can't be used (it may already exist). Pick another." }
            if r.field == "passes.price" {
                return "Free tickets can't be published yet; set a price of at least ₹1 on every pass" + (r.index.map { " (pass #\($0 + 1))" } ?? "") + "."
            }
            if r.field == "address" { return "Shorten the address to 200 characters or fewer, then publish." }
            if let field = r.field, field.hasPrefix("venue_plan") || field == "passes.zone_id" {
                return venueProblemMessage(field) + (r.index.map { " (#\($0 + 1))" } ?? "")
            }
            if let field = r.field { return "Check \(field.replacingOccurrences(of: "_", with: " "))\(r.index.map { " #\($0 + 1)" } ?? "")." }
            return "Check the details and try again."
        default: return OrganizerMessages.forCode(r.code)
        }
    }
}
