//
//  DjApplicationService.swift
//  The signed-in user's own DJ application (table `dj_applications`, one row per user; RLS keeps it to
//  their own row). Mirrors Android services/DjApplicationService.kt.
//

import Foundation
import Supabase

struct DjApplication: Codable, Equatable {
    var artistName: String
    var city: String
    var genres: [String]
    var yearsPlaying: Int?
    var mixUrl: String
    var instagram: String?
    var bio: String?
    var status: String = DjApplication.statusPending

    static let statusPending = "pending"
    var isPending: Bool { status == Self.statusPending }

    enum CodingKeys: String, CodingKey {
        case city, genres, instagram, bio, status
        case artistName = "artist_name", yearsPlaying = "years_playing", mixUrl = "mix_url"
    }

    init(artistName: String, city: String, genres: [String], yearsPlaying: Int?, mixUrl: String,
         instagram: String?, bio: String?, status: String = DjApplication.statusPending) {
        self.artistName = artistName; self.city = city; self.genres = genres; self.yearsPlaying = yearsPlaying
        self.mixUrl = mixUrl; self.instagram = instagram; self.bio = bio; self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artistName = try c.decode(String.self, forKey: .artistName)
        city = try c.decode(String.self, forKey: .city)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        yearsPlaying = try c.decodeIfPresent(Int.self, forKey: .yearsPlaying)
        mixUrl = try c.decode(String.self, forKey: .mixUrl)
        instagram = try c.decodeIfPresent(String.self, forKey: .instagram)
        bio = try c.decodeIfPresent(String.self, forKey: .bio)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? Self.statusPending
    }
}

private struct DjApplicationWrite: Encodable {
    let userId: String
    let artistName: String
    let city: String
    let genres: [String]
    let yearsPlaying: Int?
    let mixUrl: String
    let instagram: String?
    let bio: String?

    enum CodingKeys: String, CodingKey {
        case city, genres, instagram, bio
        case userId = "user_id", artistName = "artist_name", yearsPlaying = "years_playing", mixUrl = "mix_url"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(userId, forKey: .userId)
        try c.encode(artistName, forKey: .artistName)
        try c.encode(city, forKey: .city)
        try c.encode(genres, forKey: .genres)
        try c.encode(yearsPlaying, forKey: .yearsPlaying)   // explicit null clears an old value
        try c.encode(mixUrl, forKey: .mixUrl)
        try c.encode(instagram, forKey: .instagram)
        try c.encode(bio, forKey: .bio)
    }
}

struct DjApplicationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Reads and writes the signed-in user's own DJ application.
@MainActor
@Observable
final class DjApplicationService {
    static let shared = DjApplicationService()

    /// Last known application for the Profile card; nil with `known` = true means "not applied".
    private(set) var current: DjApplication?
    private(set) var known = false

    /// Clears the cache (sign-out / account switch).
    func reset() { current = nil; known = false }

    private func session() throws -> (SupabaseClient, String) {
        let client = try SupabaseManager.shared.makeClient()
        guard let user = client.auth.currentUser, AuthService.isVerifiedEmailUser(user) else {
            throw DjApplicationError(message: "Sign in again to apply.")
        }
        return (client, user.id.uuidString)
    }

    /// The user's application, or nil when they haven't applied.
    @discardableResult
    func mine() async throws -> DjApplication? {
        let (client, uid) = try session()
        let rows: [DjApplication] = try await client.from("dj_applications").select()
            .eq("user_id", value: uid).limit(1).execute().value
        current = rows.first
        known = true
        return rows.first
    }

    /// Creates the application, or updates it while it is still pending.
    func submit(_ app: DjApplication) async throws -> DjApplication {
        let (client, uid) = try session()
        let row = DjApplicationWrite(userId: uid, artistName: app.artistName, city: app.city, genres: app.genres,
                                     yearsPlaying: app.yearsPlaying, mixUrl: app.mixUrl, instagram: app.instagram, bio: app.bio)
        try await client.from("dj_applications").upsert(row, onConflict: "user_id").execute()
        guard let saved = try await mine() else {
            throw DjApplicationError(message: "We couldn't save your application. Please try again.")
        }
        return saved
    }

    /// Withdraws a pending application.
    func withdraw() async throws {
        let (client, uid) = try session()
        try await client.from("dj_applications").delete().eq("user_id", value: uid).execute()
        current = nil
        known = true
    }
}

// MARK: - Account deletion (Android ProfileService.deleteAccount)

enum ProfileAccountDeletion {
    struct Unavailable: Error {}

    /// 1. collect the user's `profile-images` paths, 2. call `delete_my_account` (deletes the auth user and
    /// cascades every user-owned row), 3. remove the files best-effort, 4. sign out locally.
    /// Throws `Unavailable` when the RPC isn't deployed, before anything has been deleted.
    static func deleteAccount() async throws {
        let client = try SupabaseManager.shared.makeClient()
        guard let user = client.auth.currentUser else { throw ProfileServiceError.notAuthenticated }
        let folder = user.id.uuidString.lowercased()
        let storage = client.storage.from("profile-images")
        let paths = ((try? await storage.list(path: folder)) ?? []).map { "\(folder)/\($0.name)" }
        do {
            try await client.rpc("delete_my_account").execute()
        } catch {
            if isMissingFunction(error) { throw Unavailable() }
            throw error
        }
        if !paths.isEmpty { _ = try? await storage.remove(paths: paths) }
        try? await client.auth.signOut(scope: .local)
    }

    private static func isMissingFunction(_ error: Error) -> Bool {
        if let e = error as? PostgrestError, e.code == "PGRST202" { return true }
        let text = "\(error) \(error.localizedDescription)".lowercased()
        return text.contains("pgrst202") || text.contains("could not find the function")
    }
}
