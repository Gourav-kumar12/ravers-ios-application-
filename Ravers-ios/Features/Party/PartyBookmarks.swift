import Foundation
import Observation

/// Saved parties, shared by the party list and the party page and kept on this phone per account
/// (Android features/party/BookmarkStore.kt).
@MainActor
@Observable
final class PartyBookmarks {
    static let shared = PartyBookmarks()

    private(set) var ids: Set<String> = []
    private var key = "raverse.party.saved"
    private let defaults = UserDefaults.standard

    private init() { ids = Self.read(defaults.string(forKey: key)) }

    /// Switches to the signed-in account's list. The old shared list is moved over once.
    func use(userID: UUID) {
        let newKey = "raverse.party.saved.\(userID.uuidString.lowercased())"
        guard newKey != key else { return }
        if defaults.string(forKey: newKey) == nil, let legacy = defaults.string(forKey: "raverse.party.saved") {
            defaults.set(legacy, forKey: newKey)
            defaults.removeObject(forKey: "raverse.party.saved")
        }
        key = newKey
        ids = Self.read(defaults.string(forKey: key))
    }

    func isSaved(_ eventID: String) -> Bool { ids.contains(eventID) }

    func toggle(_ eventID: String) {
        if ids.contains(eventID) { ids.remove(eventID) } else { ids.insert(eventID) }
        defaults.set(ids.sorted().joined(separator: ","), forKey: key)
    }

    private static func read(_ raw: String?) -> Set<String> {
        Set((raw ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }
}
