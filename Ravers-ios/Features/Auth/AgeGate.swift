import Foundation
import Observation
import Supabase
import SwiftUI

/// Server side of the 18+ gate (`my_age_status`, `confirm_adult`; migration 202611240014).
/// Shared with Android.
struct AgeStatus: Decodable { var set = false; var adult = false }
struct AgeResult: Decodable { var ok = false; var adult = false; var code: String? }

@MainActor
protocol AgeServicing {
    func status() async throws -> AgeStatus
    func confirm(_ birthDate: DateComponents) async throws -> AgeResult
}

@MainActor
struct AgeService: AgeServicing {
    func status() async throws -> AgeStatus {
        try await SupabaseManager.shared.makeClient().rpc("my_age_status").execute().value
    }

    func confirm(_ birthDate: DateComponents) async throws -> AgeResult {
        let iso = String(format: "%04d-%02d-%02d", birthDate.year ?? 0, birthDate.month ?? 0, birthDate.day ?? 0)
        return try await SupabaseManager.shared.makeClient()
            .rpc("confirm_adult", params: ["p_birth_date": iso]).execute().value
    }
}

/// The 18+ gate shown once after sign-in. A confirmed adult is remembered on this device so the
/// app opens offline; the server is asked on every start and wins if it disagrees.
@MainActor
@Observable
final class AgeGateStore {
    enum State { case checking, needed, adult, underage, error }

    private(set) var state: State
    private(set) var isSubmitting = false
    private(set) var errorMessage: String?

    private let service: AgeServicing
    private let key: String
    private let defaults: UserDefaults
    private let today: () -> Date

    init(userID: UUID, service: AgeServicing? = nil, defaults: UserDefaults = .standard, today: @escaping () -> Date = Date.init) {
        self.service = service ?? AgeService()
        self.defaults = defaults
        self.today = today
        key = "raverse.adult.\(userID.uuidString.lowercased())"
        state = defaults.bool(forKey: key) ? .adult : .checking
    }

    func refresh() async {
        if state != .adult { state = .checking }
        do {
            let s = try await service.status()
            apply(set: s.set, adult: s.adult)
        } catch {
            // Offline: a remembered adult keeps the app open; anyone else gets a retry.
            if state != .adult { state = .error }
        }
    }

    func submit(day: String, month: String, year: String) async {
        guard let date = parse(day: day, month: month, year: year) else {
            errorMessage = "Enter a real date of birth (DD MM YYYY)."
            return
        }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            let r = try await service.confirm(date)
            if r.ok || r.code == "ALREADY_SET" {
                apply(set: true, adult: r.adult)
            } else {
                errorMessage = "Enter a real date of birth (DD MM YYYY)."
            }
        } catch {
            errorMessage = "Couldn't save that. Check your connection and try again."
        }
    }

    private func apply(set: Bool, adult: Bool) {
        state = !set ? .needed : (adult ? .adult : .underage)
        if state == .adult { defaults.set(true, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// A real calendar date between 1900 and today, or nil.
    func parse(day: String, month: String, year: String) -> DateComponents? {
        guard let d = Int(day.trimmingCharacters(in: .whitespaces)),
              let m = Int(month.trimmingCharacters(in: .whitespaces)),
              let y = Int(year.trimmingCharacters(in: .whitespaces)), y >= 1900 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let comps = DateComponents(year: y, month: m, day: d)
        guard comps.isValidDate(in: calendar), let date = calendar.date(from: comps),
              date <= today() else { return nil }
        return comps
    }
}

struct AgeGateView: View {
    let store: AgeGateStore
    let onSignOut: () -> Void

    @State private var day = ""
    @State private var month = ""
    @State private var year = ""

    var body: some View {
        ZStack {
            LinearGradient(colors: [.black, Color(red: 0.25, green: 0.02, blue: 0.04), .black],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Image("subscription-logo")
                        .resizable().scaledToFill()
                        .frame(width: 180, height: 48).clipped()
                        .accessibilityLabel("RAVERS.IN")
                        .padding(.bottom, 24)
                    content
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 48)
                .frame(maxWidth: 480, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .checking, .adult:
            ProgressView().tint(.rvRed).frame(maxWidth: .infinity, minHeight: 200)
        case .error:
            header("CONNECTION", "SIGNAL\nLOST", "We couldn't check your account. Connect to the internet and try again.")
            PrimaryButton(title: "TRY AGAIN") { Task { await store.refresh() } }
            signOutButton
        case .underage:
            header("18+ ONLY", "SEE YOU\nSOON", "RAVERS.IN is only for adults aged 18 and over. Your account can't be used until then.")
            signOutButton
        case .needed:
            header("18+ ONLY", "WHEN WERE\nYOU BORN?",
                   "RAVERS.IN is for adults aged 18 and over. Your date of birth is saved once, can't be changed, and only your age is shown to matches.")
            Text("DATE OF BIRTH").font(.rvMono(12)).foregroundStyle(Color.rvTextMuted)
            HStack(spacing: 10) {
                dateBox("DD", text: $day, length: 2, label: "Day")
                dateBox("MM", text: $month, length: 2, label: "Month")
                dateBox("YYYY", text: $year, length: 4, label: "Year").frame(maxWidth: .infinity)
            }
            if let message = store.errorMessage {
                Text(message).font(.rvBody(14)).foregroundStyle(Color.rvRed)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            PrimaryButton(title: store.isSubmitting ? "SAVING…" : "CONTINUE") {
                Task { await store.submit(day: day, month: month, year: year) }
            }
            .disabled(store.isSubmitting || day.isEmpty || month.isEmpty || year.count != 4)
            .opacity(day.isEmpty || month.isEmpty || year.count != 4 ? 0.5 : 1)
            signOutButton
        }
    }

    private func header(_ eyebrow: String, _ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(eyebrow).font(.rvMono(12)).foregroundStyle(Color.rvRed)
            Text(title).font(.system(size: 46, weight: .black)).foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.rvBody(18)).foregroundStyle(.white.opacity(0.8))
        }
    }

    private var signOutButton: some View {
        Button("Sign out", action: onSignOut)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.rvTextMuted)
            .frame(maxWidth: .infinity, minHeight: 48)
            .disabled(store.isSubmitting)
    }

    private func dateBox(_ placeholder: String, text: Binding<String>, length: Int, label: String) -> some View {
        TextField(placeholder, text: text)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.center)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(minWidth: 64, minHeight: 56)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.rvBorder))
            .accessibilityLabel(label)
            .onChange(of: text.wrappedValue) { _, v in
                let digits = String(v.filter(\.isNumber).prefix(length))
                if digits != v { text.wrappedValue = digits }
            }
    }
}
