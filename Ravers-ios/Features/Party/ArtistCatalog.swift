//
//  ArtistCatalog.swift
//  Raverse-ios
//
//  Profile details for the DJs on the party lineups: photo, home city, bio and music links. Lineups
//  only carry a name, so everything else lives here until artists have their own table.
//
//  To add a real photo: put it in Assets.xcassets named "dj-<name>" (e.g. "dj-nullpoint",
//  "dj-tremor-kaur"), or set `photo` to an https URL. Until then a placeholder is drawn.
//  To add music: set `spotifyArtistID` (the id in open.spotify.com/artist/<id>) and/or
//  `soundcloud` (track or playlist URLs). Instagram: the handle without "@".
//
import Foundation
import Observation
import UserNotifications

struct ArtistInfo {
    var origin: String
    var sound: String
    var bio: String
    var photo: String? = nil
    var instagram: String? = nil
    var spotifyArtistID: String? = nil
    var soundcloud: [String] = []
    var isNew = false
    var featured = false

    var instagramURL: URL? { instagram.flatMap { URL(string: "https://instagram.com/\($0)") } }
    var spotifyEmbedURL: URL? {
        spotifyArtistID.flatMap { URL(string: "https://open.spotify.com/embed/artist/\($0)?theme=0") }
    }
}

enum ArtistCatalog {
    /// Keyed by `Dj.id` (the lower-cased lineup name).
    private static let sample: [String: ArtistInfo] = [
        "nullpoint": ArtistInfo(
            origin: "Bengaluru, India", sound: "Hypnotic Techno",
            bio: "NULLPOINT is a Bengaluru warehouse resident known for hypnotic, stripped-back techno that builds for hours. Long sets, low light, no breaks.",
            isNew: true, featured: true),
        "tremor kaur": ArtistInfo(
            origin: "New Delhi, India", sound: "Peak Time Techno",
            bio: "Tremor Kaur plays peak-time techno with industrial edges. Known across Delhi's warehouse circuit for long, relentless closing sets."),
        "arka": ArtistInfo(
            origin: "Bengaluru, India", sound: "Driving Techno",
            bio: "ARKA brings driving, percussive techno and usually closes the night, often back to back with NULLPOINT."),
        "kaali hertz": ArtistInfo(
            origin: "Mumbai, India", sound: "Drum & Bass",
            bio: "Kaali Hertz plays rolling drum & bass straight out of Mumbai's basement scene."),
        "subtxt": ArtistInfo(
            origin: "Mumbai, India", sound: "Minimal Bass",
            bio: "SUBTXT is all heavy, minimal bass pressure, and the regular headliner of Bassment nights."),
        "mira sol": ArtistInfo(
            origin: "Goa, India", sound: "Deep House",
            bio: "Mira Sol plays warm, deep house warm-ups that set the room's pace before the peak."),
        "deep kavya": ArtistInfo(
            origin: "New Delhi, India", sound: "House & Garage",
            bio: "Deep Kavya is a late-night house and garage selector from Delhi."),
    ]

    /// The artist's details; artists not listed get a profile built from their lineups.
    static func info(for dj: Dj) -> ArtistInfo {
        if let known = sample[dj.id] { return known }
        return ArtistInfo(origin: dj.cities.first.map { "\($0), India" } ?? "India",
                          sound: dj.genres.first ?? "Electronic",
                          bio: dj.bio ?? "\(dj.name) plays \(dj.genres.prefix(2).joined(separator: " and ").lowercased()) nights on RAVERS.IN.")
    }

    /// The asset name a real photo would use, e.g. "dj-tremor-kaur".
    static func assetName(for dj: Dj) -> String {
        "dj-" + dj.id.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
    }
}

/// Artists the user asked to be told about. Each followed artist gets a local reminder the day before
/// each of their parties (kept on this phone).
@MainActor
@Observable
final class ArtistFollows {
    static let shared = ArtistFollows()

    private(set) var ids: Set<String>
    private let key = "raverse.artists.notify"
    private let center = UNUserNotificationCenter.current()

    private init() {
        ids = Set((UserDefaults.standard.string(forKey: key) ?? "").split(separator: ",").map(String.init))
    }

    func isFollowing(_ dj: Dj) -> Bool { ids.contains(dj.id) }

    /// Turns reminders on or off. Returns false when notifications are turned off for the app.
    @discardableResult
    func toggle(_ dj: Dj) async -> Bool {
        if ids.contains(dj.id) {
            ids.remove(dj.id)
            save()
            await clearReminders(for: dj.id)
            return true
        }
        let allowed = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        ids.insert(dj.id)
        save()
        if allowed { await schedule(dj) }
        return allowed
    }

    /// Re-plans reminders for followed artists, so parties added later are covered too.
    func refresh(_ djs: [Dj]) async {
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        for dj in djs where ids.contains(dj.id) { await schedule(dj) }
    }

    private func schedule(_ dj: Dj) async {
        await clearReminders(for: dj.id)
        let calendar = Calendar.current
        for sets in dj.parties {
            let event = sets[0].event
            // Noon the day before; skip nights already that close.
            guard let dayBefore = calendar.date(byAdding: .day, value: -1, to: event.date),
                  let fireAt = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: dayBefore),
                  fireAt > .now else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(dj.name) plays tomorrow"
            content.body = "\(event.name) · \(event.venue), \(event.city). Set at \(sets[0].time)."
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fireAt), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "artist.\(dj.id).\(event.id)",
                                                        content: content, trigger: trigger))
        }
    }

    private func clearReminders(for id: String) async {
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier)
            .filter { $0.hasPrefix("artist.\(id).") })
    }

    private func save() { UserDefaults.standard.set(ids.sorted().joined(separator: ","), forKey: key) }
}
