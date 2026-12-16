import Foundation
import Testing
@testable import Ravers_ios

@MainActor
struct CommunityTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = CommunityService.parseDate(text) else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: text)) }
            return date
        }
        return try d.decode(T.self, from: Data(json.utf8))
    }

    @Test func postgresTimestampsParse() {
        #expect(CommunityService.parseDate("2026-12-13T10:20:30.123456+00:00") != nil)
        #expect(CommunityService.parseDate("2026-12-13T10:20:30+05:30") != nil)
        #expect(CommunityService.parseDate("2026-12-13T10:20:30.5Z") != nil)
        #expect(CommunityService.parseDate("not a date") == nil)
    }

    @Test func feedRowDecodes() throws {
        let rows = try decode([CommunityPost].self, #"""
        [{"id":"9b0c","kind":"discussion","party_id":"void-frequency","party_name":"VOID","city":"Delhi","category":"venue",
          "body":"Parking?","created_at":"2026-12-13T10:20:30.123456+00:00",
          "author":{"id":"a1","name":"Asha","avatar_path":null},"is_mine":false,"likes":2,"liked":true}]
        """#)
        #expect(rows.first?.author.name == "Asha")
        #expect(rows.first?.likes == 2)
        #expect(rows.first?.author.avatarURL == nil)
    }

    @Test func rideAndListingDecode() throws {
        let ride = try decode(Ride.self, #"""
        {"id":"r1","party_id":"p","party_name":"VOID","venue":"Warehouse 7","city":"Delhi","mode":"car","from_area":"Hauz Khas",
         "depart_at":"2026-12-14T20:00:00+00:00","seats":3,"cost_share":200,"note":"","status":"open",
         "created_at":"2026-12-13T10:00:00+00:00","group_id":"g1","is_mine":false,
         "driver":{"id":"d","name":"Bilal","avatar_path":"d/1.jpg"},"taken":1,"pending":0,"my_request":null}
        """#)
        #expect(ride.seatsLeft == 2)
        #expect(ride.rideMode == .car)
        let listing = try decode(TicketListing.self, #"""
        {"id":"l1","party_id":"p","party_name":"VOID","venue":"W7","city":"Delhi","party_starts_at":"2026-12-14T20:00:00+00:00",
         "tier_name":"GA","quantity":2,"price_each":1500,"note":"","status":"active","created_at":"2026-12-13T10:00:00+00:00",
         "is_mine":true,"seller":{"id":"s","name":"Chen","avatar_path":null}}
        """#)
        #expect(listing.priceEach * listing.quantity == 3000)
    }

    @Test func serverCodesReadPlainly() {
        let full = CommunityResult(ok: false, code: "FULL", field: nil, id: nil, inviteCode: nil, groupId: nil, liked: nil)
        #expect(CommunityError.message(full) == "That's full now.")
        let seats = CommunityResult(ok: false, code: "BAD_REQUEST", field: "seats", id: nil, inviteCode: nil, groupId: nil, liked: nil)
        #expect(CommunityError.message(seats) == "Pick 1 to 8 seats.")
    }

    @Test func searchMatchesNamesArtistsVenuesAndCities() {
        let a = Event(id: "a", name: "VOID FREQUENCY", venue: "Warehouse 7", city: "Bengaluru", distanceKm: nil,
                      date: .now.addingTimeInterval(86_400), genres: ["Techno"], fromPrice: 799, imageName: "", passes: [],
                      lineup: [LineupSlot(time: "21:00", artist: "NULLPOINT")])
        let b = Event(id: "b", name: "Deep Café Night", venue: "Auro", city: "Delhi", distanceKm: nil,
                      date: .now.addingTimeInterval(3600), genres: ["Drum & Bass"], fromPrice: 0, imageName: "", passes: [])
        #expect(PartySearch.results("nullpoint", in: [a, b], city: nil).map(\.id) == ["a"])
        #expect(PartySearch.results("cafe", in: [a, b], city: nil).map(\.id) == ["b"])          // accents ignored
        #expect(PartySearch.results("drum and bass", in: [a, b], city: nil).map(\.id) == ["b"]) // & = and
        #expect(PartySearch.results("techno bengaluru", in: [a, b], city: nil).map(\.id) == ["a"])
        #expect(PartySearch.results("techno delhi", in: [a, b], city: nil).isEmpty)
        #expect(PartySearch.results("   ", in: [a, b], city: nil).isEmpty)
    }
}
