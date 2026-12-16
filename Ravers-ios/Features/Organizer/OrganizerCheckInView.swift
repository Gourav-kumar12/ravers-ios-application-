import SwiftUI
import Supabase

/// `ticket_check_in(p_code, p_eid)` / `party_check_in_stats(p_eid)` replies (202611260021, shared with Android).
struct CheckInReply: Decodable {
    let ok: Bool
    let code: String?
    let quantity: Int?
    let pass: String?
    let holder: String?
    let usedAt: String?
    let party: String?
    /// People checked in so far at the party.
    let admitted: Int?
    /// People on paid passes of the party.
    let expected: Int?

    enum CodingKeys: String, CodingKey {
        case ok, code, quantity, pass, holder, party, admitted, expected
        case usedAt = "used_at"
    }

    init(ok: Bool, code: String?) {
        self.ok = ok; self.code = code
        quantity = nil; pass = nil; holder = nil; usedAt = nil; party = nil; admitted = nil; expected = nil
    }
}

/// What the door sees after a scan.
enum CheckInLook: Equatable {
    case admit(people: Int, pass: String?, holder: String?)
    case refuse(title: String, detail: String?)

    static func people(_ n: Int) -> String { n == 1 ? "1 PERSON" : "\(n) PEOPLE" }

    init(_ r: CheckInReply) {
        if r.ok { self = .admit(people: r.quantity ?? 1, pass: r.pass, holder: r.holder); return }
        let who = [r.pass, r.quantity.map { "admits \(Self.people($0).lowercased())" }].compactMap { $0 }.joined(separator: " · ")
        switch r.code {
        case "ALREADY_USED":
            let when = r.usedAt.flatMap { PartyRow.date($0) }.map { "Scanned in at \($0.formatted(date: .omitted, time: .shortened))" }
            let detail = [when, who.isEmpty ? nil : who].compactMap { $0 }.joined(separator: " · ")
            self = .refuse(title: "ALREADY USED", detail: detail.isEmpty ? nil : detail)
        case "WRONG_PARTY": self = .refuse(title: "WRONG PARTY", detail: r.party.map { "This pass is for \($0)." })
        case "NOT_PAID": self = .refuse(title: "NOT PAID", detail: "This booking hasn't been paid. Don't let them in on it.")
        case "CANCELLED": self = .refuse(title: "CANCELLED", detail: "This pass was cancelled and refunded.")
        case "NOT_FOUND": self = .refuse(title: "NOT A PASS", detail: "That code isn't a RAVERS pass.")
        case "NOT_ADMIN": self = .refuse(title: "NOT ALLOWED", detail: "Only this party's organizers can check guests in.")
        default: self = .refuse(title: "TRY AGAIN", detail: "Something went wrong. Scan again.")
        }
    }
}

/// Scan guests' pass QRs at party `eid`; each pass works once and lets in its quantity of people.
struct OrganizerCheckInView: View {
    let eid: Int
    let partyName: String?
    @Environment(\.dismiss) private var dismiss
    @State private var look: CheckInLook?
    @State private var busy = false
    @State private var admitted: Int?
    @State private var expected: Int?

    var body: some View {
        ZStack(alignment: .top) {
            Rv.background.ignoresSafeArea()
            if let look {
                result(look)
            } else {
                TokenScannerCamera(onScan: { code in
                    guard !busy else { return false }
                    busy = true
                    Task { await checkIn(code) }
                    return true
                }, onError: { _ in })
                .ignoresSafeArea()
                .accessibilityLabel("Pass QR scanner")
                if busy { RvLoader(barWidth: 5, height: 36).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            HStack(spacing: RvSpace.m) {
                CircleIconButton("xmark", label: "Close check-in", background: .black.opacity(0.45)) { dismiss() }
                VStack(alignment: .leading, spacing: 2) {
                    Text("CHECK IN").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                    if let partyName { Text(partyName).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1) }
                }
                Spacer()
                if let admitted {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(expected.map { "\(admitted) / \($0)" } ?? "\(admitted)").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                        Eyebrow("Inside", color: Rv.textMuted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(RvSpace.gutter)
        }
        .overlay(alignment: .bottom) {
            if look != nil {
                RvButton("SCAN NEXT", symbol: "qrcode") { look = nil }.padding(RvSpace.gutter)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { await loadStats() }
    }

    @ViewBuilder private func result(_ look: CheckInLook) -> some View {
        let admit: Bool = { if case .admit = look { return true }; return false }()
        let tint = admit ? Rv.success : Rv.red
        VStack(spacing: RvSpace.m) {
            Spacer()
            Image(systemName: admit ? "checkmark" : "xmark").font(.system(size: 44, weight: .bold))
                .foregroundStyle(Rv.background).frame(width: 96, height: 96).background(Circle().fill(tint))
            switch look {
            case let .admit(people, pass, holder):
                Eyebrow("Let in", color: tint)
                Text(CheckInLook.people(people)).rvStyle(RvType.displayXL).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                let who = [holder, pass].compactMap { $0 }.joined(separator: " · ")
                if !who.isEmpty { Text(who).rvStyle(RvType.titleS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center) }
            case let .refuse(title, detail):
                Eyebrow("Don't let in", color: tint)
                Text(title).rvStyle(RvType.displayL).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                if let detail { Text(detail).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center) }
            }
            Spacer()
            Color.clear.frame(height: 100)
        }
        .padding(.horizontal, RvSpace.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tint.opacity(0.14).ignoresSafeArea())
        .accessibilityElement(children: .combine)
    }

    private func checkIn(_ code: String) async {
        struct Params: Encodable { let p_code: String; let p_eid: Int }
        let next: CheckInLook
        do {
            let r: CheckInReply = try await SupabaseManager.shared.makeClient()
                .rpc("ticket_check_in", params: Params(p_code: code, p_eid: eid)).execute().value
            if let a = r.admitted { admitted = a }
            if let e = r.expected { expected = e }
            next = CheckInLook(r)
        } catch {
            next = .refuse(title: "TRY AGAIN", detail: "Couldn't reach RAVERS. Check the connection and scan again.")
        }
        if case .admit = next {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
        look = next
        busy = false
    }

    private func loadStats() async {
        struct Params: Encodable { let p_eid: Int }
        guard let r: CheckInReply = try? await SupabaseManager.shared.makeClient()
            .rpc("party_check_in_stats", params: Params(p_eid: eid)).execute().value, r.ok else { return }
        admitted = r.admitted
        expected = r.expected
    }
}
