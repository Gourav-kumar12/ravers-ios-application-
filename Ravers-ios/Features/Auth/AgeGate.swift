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

/// The 18+ gate (Android AgeGate.kt AgeGateView): wordmark and a step header over the Signal background.
struct AgeGateView: View {
    let store: AgeGateStore
    let onSignOut: () -> Void

    var body: some View {
        ZStack {
            SignalBloomBackground(intensity: 0.8)
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.xl) {
                    AuthWordmark().padding(.bottom, RvSpace.xl)
                    content
                }
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, RvSpace.xl)
                .padding(.vertical, RvSpace.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .checking, .adult:
            RvLoader().frame(maxWidth: .infinity, minHeight: 200)
        case .error:
            AuthStepHeader(eyebrow: "CONNECTION", title: "SIGNAL\nLOST",
                           subtitle: "We couldn't check your account. Connect to the internet and try again.")
            RvButton("TRY AGAIN", symbol: "arrow.clockwise") { Task { await store.refresh() } }
            RvButton("Sign out", variant: .ghost, height: 48, action: onSignOut)
        case .underage:
            AuthStepHeader(eyebrow: "18+ ONLY", title: "SEE YOU\nSOON",
                           subtitle: "RAVERS.IN is only for adults aged 18 and over. Your account can't be used until then.")
            RvButton("Sign out", variant: .secondary, height: 48, action: onSignOut)
        case .needed:
            AgeBirthDateForm(store: store, onSignOut: onSignOut)
        }
    }
}

private struct AgeBirthDateForm: View {
    let store: AgeGateStore
    let onSignOut: () -> Void

    @State private var day = ""
    @State private var month = ""
    @State private var year = ""
    @FocusState private var field: Int?

    private var complete: Bool { !day.isEmpty && !month.isEmpty && year.count == 4 }

    var body: some View {
        AuthStepHeader(eyebrow: "18+ ONLY", title: "WHEN WERE\nYOU BORN?",
                       subtitle: "RAVERS.IN is for adults aged 18 and over. Your date of birth is saved once, can't be changed, and only your age is shown to matches.")
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Eyebrow("DATE OF BIRTH", color: Rv.textMuted)
            // Android weights 1 : 1 : 1.6.
            GeometryReader { geo in
                let unit = max(0, geo.size.width - RvSpace.s * 2) / 3.6
                HStack(spacing: RvSpace.s) {
                    dateBox("DD", text: $day, length: 2, label: "Day", tag: 0).frame(width: unit)
                    dateBox("MM", text: $month, length: 2, label: "Month", tag: 1).frame(width: unit)
                    dateBox("YYYY", text: $year, length: 4, label: "Year", tag: 2).frame(width: unit * 1.6)
                }
            }
            .frame(height: 56)
            AuthErrorText(message: store.errorMessage)
        }
        RvButton("CONTINUE", enabled: complete, loading: store.isSubmitting) {
            Task { await store.submit(day: day, month: month, year: year) }
        }
        Text("Signed in with the wrong account?")
            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        RvButton("Sign out", variant: .ghost, enabled: !store.isSubmitting, height: 48, action: onSignOut)
    }

    private func dateBox(_ placeholder: String, text: Binding<String>, length: Int, label: String, tag: Int) -> some View {
        TextField("", text: text, prompt: Text(placeholder).font(RvType.titleM.font).foregroundStyle(Rv.textDim))
            .keyboardType(.numberPad)
            .multilineTextAlignment(.center)
            .font(RvType.titleM.font)
            .foregroundStyle(Rv.text)
            .tint(Rv.red)
            .focused($field, equals: tag)
            .padding(.horizontal, RvSpace.m)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.borderStrong, lineWidth: 1))
            .accessibilityLabel(label)
            .onChange(of: text.wrappedValue) { _, v in
                let digits = String(v.filter(\.isNumber).prefix(length))
                if digits != v { text.wrappedValue = digits }
                // Android moves on with ImeAction.Next; here a full box hands focus to the next one.
                if digits.count == length, tag < 2 { field = tag + 1 }
            }
    }
}
