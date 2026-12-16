import Foundation
import Supabase
import Testing
import UIKit
@testable import Ravers_ios

@MainActor
struct HostPartyTests {
    private func reply(_ json: String) throws -> HostPartyReply { try HostPartyReply.decode(Data(json.utf8)) }

    @Test func mineReplyDecodes() throws {
        let r = try reply(#"""
        {"ok":true,"requests":[{"id":"8C1B6A52-6E0B-4F65-9B3E-0D6F7E1A2B3C","user_id":"0B7D1E2F-1111-2222-3333-444455556666",
          "host_name":"Asha","email":"asha@example.com","phone":"+91 98765 43210","party_name":"Midnight Frequency",
          "description":"Warehouse techno","category":"Techno","city":"Pune","venue":"The Warehouse","address":"Plot 7, Baner",
          "starts_at":"2026-12-20T15:30:00.123456+00:00","ends_at":"2026-12-20T20:30:00+00:00",
          "image_paths":["0b7d1e2f-1111-2222-3333-444455556666/a.jpg"],
          "tiers":[{"name":"Early bird","price":499,"quantity":100},{"name":"VIP","price":1499.0,"quantity":"20"}],
          "extra_info":"","status":"rejected","review_note":"Venue license missing","party_id":null,
          "created_at":"2026-12-14T07:43:01.654321+00:00"}]}
        """#)
        #expect(r.ok)
        let req = try #require(r.requests.first)
        #expect(req.id == "8c1b6a52-6e0b-4f65-9b3e-0d6f7e1a2b3c")
        #expect(req.userID == "0b7d1e2f-1111-2222-3333-444455556666")
        #expect(req.status == .rejected)
        #expect(req.reviewNote == "Venue license missing")
        #expect(req.partyID == nil)
        #expect(req.startsAt != nil && req.endsAt != nil && req.createdAt != nil)
        #expect(req.tiers == [HostPartyTier(name: "Early bird", price: 499, quantity: 100), HostPartyTier(name: "VIP", price: 1499, quantity: 20)])
        #expect(req.ticketCount == 120)
        #expect(req.imagePaths.count == 1)
        #expect(req.organizerLabel == "Asha")
    }

    @Test func adminListKeepsGoodRowsAndExtraFields() throws {
        let r = try reply(#"""
        {"ok":true,"requests":[
          {"id":"a1","user_id":"u1","party_name":"Neon","status":"published","party_id":"neon-nights","party_status":"published",
           "organizer_display_name":"Rehan","tiers":[],"image_paths":[],"starts_at":"2026-12-20T15:30:00Z"},
          {"user_id":"broken-row-without-id"},
          {"id":"a2","user_id":"u2","party_name":"Glow","status":"approved","party_id":"glow-1","party_status":"draft",
           "review_note":"","email":"x@y.in"}]}
        """#)
        #expect(r.requests.map(\.id) == ["a1", "a2"])
        #expect(r.requests[0].status == .published)
        #expect(r.requests[0].partyStatus == "published")
        #expect(r.requests[0].organizerLabel == "Rehan")
        #expect(r.requests[1].reviewNote == nil)          // empty note reads as none
        #expect(r.requests[1].organizerLabel == "x@y.in")  // no names: falls back to the email
        #expect(r.requests[1].description.isEmpty)
    }

    @Test func unknownStatusReadsAsPending() throws {
        let r = try reply(#"{"ok":true,"requests":[{"id":"a","user_id":"u","status":"weird"}]}"#)
        #expect(r.requests.first?.status == .pending)
    }

    @Test func codesAndReviewReplies() throws {
        let bad = try reply(#"{"ok":false,"code":"BAD_REQUEST","field":"tiers"}"#)
        #expect(!bad.ok && bad.code == "BAD_REQUEST" && bad.field == "tiers")
        #expect(bad.requests.isEmpty && bad.organizers.isEmpty)
        #expect(try reply(#"{"ok":true,"party_id":"midnight-frequency"}"#).partyID == "midnight-frequency")
        #expect(try reply(#"{"ok":true,"party_id":42}"#).partyID == "42")
        #expect(try reply(#"{"ok":true,"id":"new-id"}"#).id == "new-id")
        #expect(try reply(#"{"ok":false,"code":"NOT_ADMIN"}"#).code == "NOT_ADMIN")
    }

    @Test func organizerTotalsDecode() throws {
        let r = try reply(#"""
        {"ok":true,"organizers":[{"user_id":"u1","name":"Asha","email":"asha@example.com","parties":[
          {"party_id":"midnight-frequency","name":"Midnight Frequency","starts_at":"2026-12-20T15:30:00.5+00:00",
           "status":"published","tickets_sold":120,"bookings":80,"ticket_revenue":59880.00,"token_collected":"12000",
           "receivers":[{"user_id":"ABC-1","email":"door@example.com","name":"Door","total":9000,"receipts":31,"is_organizer":true},
                        {"email":"bar@example.com","name":null,"total":3000.4,"receipts":12}]}]},
          {"user_id":"u2","name":"","email":"","parties":[]}]}
        """#)
        #expect(r.organizers.count == 2)
        let o = r.organizers[0]
        #expect(o.label == "Asha")
        let p = try #require(o.parties.first)
        #expect(p.ticketsSold == 120 && p.bookings == 80)
        #expect(p.ticketRevenue == 59_880 && p.tokenCollected == 12_000)
        #expect(p.startsAt != nil)
        #expect(p.receivers.map(\.total) == [9000, 3000])
        #expect(p.receivers[1].label == "bar@example.com")
        #expect(p.status == "published")
        #expect(p.receivers[0].isOrganizer && p.receivers[0].userID == "abc-1")
        #expect(!p.receivers[1].isOrganizer && p.receivers[1].userID == nil)
        #expect(o.ticketRevenue == 59_880 && o.tokenCollected == 12_000 && o.ticketsSold == 120)
        #expect(r.organizers[1].label == "Organizer")
    }

    // MARK: Draft

    private func validDraft() -> HostPartyDraft {
        var d = HostPartyDraft()
        d.partyName = "Midnight Frequency"
        d.category = "Techno"
        d.city = "Pune"
        d.venue = "The Warehouse"
        d.address = "Plot 7, Baner Road, Pune 411045"
        d.tiers = [.init(name: "Early bird", price: "499", quantity: "100")]
        d.hostName = "Asha"
        d.email = "asha@example.com"
        d.phone = "+91 98765 43210"
        return d
    }

    @Test func endPastMidnightMovesToNextDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        var d = validDraft()
        d.day = cal.date(from: DateComponents(year: 2026, month: 12, day: 20))!
        d.startTime = cal.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: 21))!
        d.endTime = cal.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: 3))!
        let start = d.startsAt(calendar: cal), end = d.endsAt(calendar: cal)
        #expect(cal.component(.day, from: start) == 20 && cal.component(.hour, from: start) == 21)
        #expect(cal.component(.day, from: end) == 21 && cal.component(.hour, from: end) == 3)

        d.endTime = cal.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: 23, minute: 30))!
        #expect(cal.component(.day, from: d.endsAt(calendar: cal)) == 20)
        d.endTime = d.startTime   // equal: also the next day
        #expect(d.endsAt(calendar: cal).timeIntervalSince(d.startsAt(calendar: cal)) == 86_400)
    }

    @Test func validationMirrorsServerLimits() {
        let ok = validDraft()
        #expect(ok.problems(imageCount: 0).isEmpty)
        #expect(ok.problems(imageCount: 6).isEmpty)
        #expect(!ok.problems(imageCount: 7).isEmpty)

        var d = ok; d.partyName = "A"
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Party name") })
        d = ok; d.partyName = String(repeating: "x", count: 81)
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Party name") })
        d = ok; d.description = String(repeating: "x", count: 2001)
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Description") })
        d = ok; d.address = String(repeating: "x", count: 201)
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Address") })
        d = ok; d.phone = "12345"
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Contact number") })
        d = ok; d.phone = String(repeating: "9", count: 21)
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Contact number") })
        d = ok; d.email = "not-an-email"
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Enter a valid contact email") })
        d = ok; d.category = ""
        #expect(d.problems(imageCount: 0).contains { $0 == "Pick a category." })

        d = ok; d.tiers = [.init(name: "Free", price: "0", quantity: "1")]
        #expect(d.problems(imageCount: 0).isEmpty)       // free entry is allowed
        d.tiers = [.init(name: "Big", price: "200001", quantity: "10")]
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Ticket 1: price") })
        d.tiers = [.init(name: "Big", price: "100", quantity: "10001")]
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Ticket 1: quantity") })
        d.tiers = []
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Add 1–6") })
        d.tiers = Array(repeating: .init(name: "T", price: "1", quantity: "1"), count: 7)
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Add 1–6") })

        d = ok; d.day = Calendar.current.startOfDay(for: .now.addingTimeInterval(-2 * 86_400))
        #expect(d.problems(imageCount: 0).contains { $0.hasPrefix("Pick a date") })
    }

    @Test func payloadCarriesEveryField() {
        let p = validDraft().payload(imagePaths: ["u/1.jpg", "u/2.jpg"])
        for key in ["host_name", "email", "phone", "party_name", "description", "category", "city", "venue", "address",
                    "starts_at", "ends_at", "image_paths", "tiers", "extra_info"] {
            #expect(p[key] != nil, "missing \(key)")
        }
        #expect(p["image_paths"] == .array([.string("u/1.jpg"), .string("u/2.jpg")]))
        #expect(p["tiers"] == .array([.object(["name": .string("Early bird"), "price": .integer(499), "quantity": .integer(100)])]))
    }

    @Test func errorsReadFriendly() {
        #expect(HostPartyError.server(code: "BAD_REQUEST", field: "phone").errorDescription?.contains("contact number") == true)
        #expect(HostPartyError.server(code: "BAD_REQUEST", field: "tiers.2.price").errorDescription?.contains("ticket categories") == true)
        #expect(HostPartyError.server(code: "ALREADY_REVIEWED", field: nil).errorDescription?.contains("already reviewed") == true)
        #expect(HostPartyError.server(code: "TOO_MANY_RECEIVERS", field: nil).errorDescription?.contains("4") == true)
        struct PGError: Error, CustomStringConvertible { var description: String }
        #expect(HostPartyError.from(PGError(description: "P0001: rate limit exceeded for host requests")) == .rateLimited)
        #expect(HostPartyError.from(PGError(description: "PostgrestError(code: \"54000\", hint: \"RATE_LIMITED\")")) == .rateLimited)
        #expect(HostPartyError.rateLimited.errorDescription == "You've sent 5 requests today. Try again tomorrow.")
        #expect(HostPartyError.from(URLError(.notConnectedToInternet)) == .network)
    }

    @Test func compressCapsLongSide() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1500), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f
        }()).image { ctx in UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 3000, height: 1500)) }
        let png = try #require(big.pngData())
        let jpeg = try #require(HostPartyService.compress(png))
        let out = try #require(UIImage(data: jpeg))
        #expect(out.size.width * out.scale == 2000)
        #expect(out.size.height * out.scale == 1000)
    }
}
