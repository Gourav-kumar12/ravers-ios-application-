//
//  SquadService.swift
//  Server calls for Offline Groups. All writes go through SECURITY DEFINER functions; photos live in the
//  private group-media bucket, readable only by members (202612150002_offline_groups.sql).
//

import Foundation
import Supabase

@MainActor
protocol SquadServicing {
    func mySquads() async throws -> [Squad]
    func create(name: String) async throws -> String
    func join(code: String) async throws -> String
    func leave(_ groupID: String) async throws
    func messages(_ groupID: String, me: String) async throws -> [SquadMessage]
    func send(_ message: SquadMessage) async throws
    func upload(photo: Data, path: String) async throws
    func download(path: String) async throws -> Data
    func registerKey(_ publicKey: String) async throws
    func keys(_ users: [String]) async throws -> [String: [String]]
}

enum SquadError: LocalizedError {
    case server(String)
    var errorDescription: String? { if case .server(let m) = self { m } else { nil } }

    static func message(_ code: String?, field: String? = nil) -> String {
        switch code {
        case "NOT_FOUND": "No group has that code. Check it with the person who shared it."
        case "FULL": "That group is full (30 people)."
        case "PARTY_CLOSED": "That party is over."
        case "NOT_MEMBER": "You're not in this group any more."
        case "BAD_REQUEST": field == "name" ? "Give the group a name." : "That message couldn't be sent."
        default: "Something went wrong. Please try again."
        }
    }
}

@MainActor
final class SquadService: SquadServicing {
    private struct Result: Decodable { let ok: Bool; let code: String?; let field: String?; let id: String? }

    private let social = SocialService()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = CommunityService.parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return d
    }()

    private func client() throws -> SupabaseClient { try SupabaseManager.shared.makeClient() }

    private func call<T: Decodable>(_ fn: String, _ params: [String: AnyJSON] = [:]) async throws -> T {
        let data = try await client().rpc(fn, params: params).execute().data
        return try Self.decoder.decode(T.self, from: data)
    }

    @discardableResult
    private func write(_ fn: String, _ params: [String: AnyJSON]) async throws -> Result {
        let result: Result = try await call(fn, params)
        guard result.ok else { throw SquadError.server(SquadError.message(result.code, field: result.field)) }
        return result
    }

    func mySquads() async throws -> [Squad] {
        let groups: [MyGroup] = try await call("community_my_groups")
        var out: [Squad] = []
        for g in groups where g.kind == "squad" {
            struct Answer: Decodable { let ok: Bool; let group: GroupDetail? }
            let answer: Answer = try await call("community_group", ["p_group": .string(g.id)])
            guard answer.ok, let d = answer.group else { continue }
            out.append(Squad(id: g.id.lowercased(), name: d.name, inviteCode: d.inviteCode, partyName: d.partyName,
                             isOwner: d.isOwner,
                             members: d.members.map { SquadMember(id: $0.id.lowercased(), name: $0.name,
                                                                  avatarPath: $0.avatarPath, role: $0.role) },
                             lastMessageAt: g.lastMessageAt, lastMessage: g.lastMessage))
        }
        return out
    }

    func create(name: String) async throws -> String {
        try await write("community_create_squad", ["p_name": .string(name), "p_party": .null]).id?.lowercased() ?? ""
    }

    func join(code: String) async throws -> String {
        try await write("community_join_group", ["p_code": .string(code), "p_group": .null]).id?.lowercased() ?? ""
    }

    func leave(_ groupID: String) async throws {
        try await write("community_leave_group", ["p_group": .string(groupID)])
    }

    func messages(_ groupID: String, me: String) async throws -> [SquadMessage] {
        struct Row: Decodable {
            let id: String; let body: String; let createdAt: Date; let sentAt: Date?; let sender: CommunityPerson
            let kind: String?; let mediaPath: String?; let sticker: String?; let lat: Double?; let lng: Double?
            let pk: String?; let sig: String?
        }
        let rows: [Row] = try await call("community_group_messages", ["p_group": .string(groupID), "p_before": .null])
        return rows.compactMap { r in
            guard let kind = SquadMessageKind(rawValue: r.kind ?? "text") else { return nil }
            return SquadMessage(id: r.id.lowercased(), groupID: groupID, senderID: r.sender.id.lowercased(),
                                senderName: r.sender.name, kind: kind, body: r.body, mediaPath: r.mediaPath,
                                sticker: r.sticker, lat: r.lat, lng: r.lng, sentAt: r.sentAt ?? r.createdAt,
                                delivery: .server, pk: r.pk, sig: r.sig)
        }
    }

    func send(_ m: SquadMessage) async throws {
        func num(_ v: Double?) -> AnyJSON { v.map { .double($0) } ?? .null }
        try await write("community_send_item", [
            "p_group": .string(m.groupID), "p_id": .string(m.id), "p_kind": .string(m.kind.rawValue),
            "p_body": .string(m.body), "p_media_path": m.mediaPath.map { .string($0) } ?? .null,
            "p_sticker": m.sticker.map { .string($0) } ?? .null, "p_lat": num(m.lat), "p_lng": num(m.lng),
            "p_sent_at": .string(ISO8601DateFormatter().string(from: m.sentAt)),
            "p_pk": m.pk.map { .string($0) } ?? .null, "p_sig": m.sig.map { .string($0) } ?? .null,
        ])
    }

    func upload(photo: Data, path: String) async throws {
        do {
            try await client().storage.from("group-media")
                .upload(path, data: photo, options: FileOptions(contentType: "image/jpeg", upsert: false))
        } catch {
            // Already uploaded by an earlier try that lost its answer: that's fine.
            if "\(error)".localizedCaseInsensitiveContains("exists") || "\(error)".contains("409") { return }
            throw error
        }
    }

    func download(path: String) async throws -> Data {
        try await client().storage.from("group-media").download(path: path)
    }

    func registerKey(_ publicKey: String) async throws { try await social.registerNearbyKey(publicKey) }
    func keys(_ users: [String]) async throws -> [String: [String]] { try await social.nearbyKeys(users) }
}
