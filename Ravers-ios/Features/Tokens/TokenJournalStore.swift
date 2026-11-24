import Foundation
import Security

@MainActor
protocol TokenJournalPersisting {
    func load(userID: String) throws -> TokenJournal?
    func save(_ journal: TokenJournal) throws
}

@MainActor
final class TokenJournalStore: TokenJournalPersisting {
    private let directory: URL
    private let anchors: String
    init(directory: URL? = nil, namespace: String = "") {
        anchors = "app.ravers.token-journal.v1" + namespace
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Raverse/TokenJournal", isDirectory: true)
    }
    func load(userID: String) throws -> TokenJournal? {
        let url = file(userID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            if SecItemCopyMatching(anchor(userID) as CFDictionary, nil) == errSecSuccess {
                throw TokenError.message("Saved token records are missing. Offline sending is locked to protect pending transfers. Contact support before resetting this device.")
            }
            return nil
        }
        let journal = try JSONDecoder().decode(TokenJournal.self, from: Data(contentsOf: url))
        guard journal.userID == userID else { throw TokenError.message("Saved wallet belongs to another account.") }
        for entry in journal.transfers {
            let payment = try entry.packet.payment()
            guard entry.id == payment.id, payment.sender_id == userID || payment.recipient_id == userID else {
                throw TokenError.message("Saved token records could not be verified.")
            }
        }
        return journal
    }
    func save(_ journal: TokenJournal) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let data = try JSONEncoder().encode(journal)
        #if os(iOS)
        try data.write(to: file(journal.userID), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file(journal.userID), options: .atomic)
        #endif
        var query = anchor(journal.userID)
        query[kSecValueData as String] = Data([1])
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let result = SecItemAdd(query as CFDictionary, nil)
        guard result == errSecSuccess || result == errSecDuplicateItem else { throw TokenError.message("Couldn't protect the token journal. Try again after unlocking your device.") }
    }
    private func file(_ user: String) -> URL { directory.appendingPathComponent(user).appendingPathExtension("json") }
    private func anchor(_ user: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: anchors, kSecAttrAccount as String: user]
    }
}
