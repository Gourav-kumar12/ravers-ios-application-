import SwiftUI

private let hostMaxDetails = 1000

/// Tomorrow at 22:00: a sensible, publishable default.
private func defaultRaveDate() -> Date {
    let cal = Calendar.current
    let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now)) ?? .now
    return cal.date(bySettingHour: 22, minute: 0, second: 0, of: tomorrow) ?? tomorrow
}

/// Why PUBLISH is disabled, in the order the form reads. Empty when the draft can be published.
private func publishProblems(name: String, venue: String, date: Date, details: String) -> [String] {
    var out: [String] = []
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines).count
    let v = venue.trimmingCharacters(in: .whitespacesAndNewlines).count
    if n < 2 { out.append("Add a rave name (at least 2 characters).") }
    if n > 80 { out.append("Shorten the rave name to 80 characters or fewer.") }
    if v < 2 { out.append("Add the venue (at least 2 characters).") }
    if v > 120 { out.append("Shorten the venue to 120 characters or fewer.") }
    if date <= .now { out.append("Pick a date and time in the future.") }
    if details.trimmingCharacters(in: .whitespacesAndNewlines).count > hostMaxDetails { out.append("Keep the details to 1,000 characters or fewer.") }
    return out
}

/// Host a rave (Android HostRaveView.kt). Publishing puts the party in the Party feed.
struct HostRaveView: View {
    let model: ProfileViewModel

    var body: some View {
        Group {
            if let profile = model.profile {
                HostRaveForm(profile: profile, model: model)
            } else if let error = model.loadError, !model.isLoading {
                ProfileSubpage("Host a rave") {
                    RvErrorState(message: error, title: "Profile didn't load", onRetry: { Task { await model.load(forceRefresh: true) } })
                }
            } else {
                ProfileSubpage("Host a rave") {
                    RvSkeleton(radius: RvRadius.m).frame(height: 120)
                    ForEach(0..<3, id: \.self) { _ in RvSkeleton().frame(height: 52) }
                }
            }
        }
        .task { if model.profile == nil { await model.load() } }
    }
}

private struct HostRaveForm: View {
    let profile: UserProfile
    let model: ProfileViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var venue: String
    @State private var date: Date
    @State private var details: String
    @State private var publishing = false
    @State private var unpublishing = false
    @State private var confirmUnpublish = false
    @State private var saveError: String?
    @State private var picking: DatePickerComponents?

    init(profile: UserProfile, model: ProfileViewModel) {
        self.profile = profile
        self.model = model
        _name = State(initialValue: profile.hostedRaveName)
        _venue = State(initialValue: profile.hostedRaveVenue)
        _date = State(initialValue: !profile.hostedRaveName.isEmpty && profile.hostedRaveDate > .now ? profile.hostedRaveDate : defaultRaveDate())
        _details = State(initialValue: profile.hostedRaveDetails)
    }

    private var isLive: Bool { profile.isHostingRave }
    private var busy: Bool { publishing || unpublishing || model.isSaving }
    private var problems: [String] { publishProblems(name: name, venue: venue, date: date, details: details) }
    private var detailsCount: Int { details.trimmingCharacters(in: .whitespacesAndNewlines).count }

    var body: some View {
        ProfileSubpage("Host a rave") {
            ProfileIntroCard(
                status: isLive ? "LIVE IN PARTY" : nil, eyebrow: "NEW RAVE",
                title: isLive ? "YOUR RAVE IS LIVE" : "BRING YOUR CROWD TOGETHER",
                message: isLive ? "Update the details and publish again, or unpublish to take it down."
                    : "Publish your party for ravers to discover in the Party tab."
            )
            ProfileField(label: "RAVE NAME", text: $name, placeholder: "e.g. Midnight Frequency", capitalization: .words, enabled: !busy)
            ProfileField(label: "VENUE", text: $venue, placeholder: "Venue and neighbourhood", symbol: "mappin",
                         capitalization: .words, enabled: !busy)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow("DATE AND TIME", color: Rv.textMuted)
                HStack(spacing: RvSpace.s) {
                    pickerChip("calendar", Fmt.dateBadge(date).components(separatedBy: " · ").first ?? "",
                               label: "Change date, \(date.formatted(date: .long, time: .omitted))") { picking = .date }
                    pickerChip("clock", profileDatePattern(date, "HH:mm"),
                               label: "Change time, \(date.formatted(date: .omitted, time: .shortened))") { picking = .hourAndMinute }
                }
            }
            ProfileField(label: "ABOUT THE RAVE", text: $details, placeholder: "Tell ravers what to expect",
                         capitalization: .sentences, multiline: true, enabled: !busy,
                         hint: "\(detailsCount) / 1,000",
                         error: detailsCount > hostMaxDetails ? "\(detailsCount) / 1,000. Trim it down to publish." : nil)
            VStack(spacing: RvSpace.m) {
                RvButton(isLive ? "PUBLISH CHANGES" : "PUBLISH RAVE", enabled: problems.isEmpty && !busy, loading: publishing,
                         symbol: "megaphone") { publish() }
                ProfileProblemList(title: "TO PUBLISH", problems: problems)
                if isLive {
                    RvButton("UNPUBLISH", variant: .destructive, enabled: !busy, loading: unpublishing, height: 52) { confirmUnpublish = true }
                        .padding(.top, RvSpace.s)
                }
            }
        }
        .sheet(item: Binding(get: { picking.map(PickerMode.init) }, set: { picking = $0?.components })) { mode in
            VStack(spacing: RvSpace.l) {
                Eyebrow(mode.components == .date ? "DATE" : "START TIME", color: Rv.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if mode.components == .date {
                    DatePicker("Date", selection: $date, in: Date()..., displayedComponents: .date)
                        .labelsHidden().datePickerStyle(.graphical).tint(Rv.red)
                } else {
                    DatePicker("Start time", selection: $date, displayedComponents: .hourAndMinute)
                        .labelsHidden().datePickerStyle(.wheel)
                }
                RvButton("DONE", height: 48) { picking = nil }
            }
            .padding(RvSpace.xl)
            .presentationDetents([mode.components == .date ? .large : .medium])
            .presentationBackground(Rv.surface)
        }
        .alert("Unpublish rave?", isPresented: $confirmUnpublish) {
            Button("Cancel", role: .cancel) {}
            Button("Unpublish", role: .destructive) { unpublish() }
        } message: {
            Text("\"\(profile.hostedRaveName)\" will disappear from the Party tab straight away. Your details stay here so you can publish again later.")
        }
        .profileAlert("Couldn't update your rave", message: $saveError)
    }

    private func pickerChip(_ symbol: String, _ text: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: RvSpace.s) {
                Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Rv.red)
                Text(text).rvStyle(RvType.price).foregroundStyle(Rv.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, RvSpace.l)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.98))
        .disabled(busy)
        .accessibilityLabel(label)
    }

    private func publish() {
        guard problems.isEmpty, !busy else { return }
        publishing = true
        var updated = profile
        updated.isHostingRave = true
        updated.hostedRaveName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.hostedRaveVenue = venue.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.hostedRaveDate = date
        updated.hostedRaveDetails = details.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { publishing = false }
            if await model.saveHostedRave(updated) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                saveError = model.errorMessage ?? "Please check your connection and try again."
                model.errorMessage = nil
            }
        }
    }

    private func unpublish() {
        guard !busy else { return }
        unpublishing = true
        var updated = profile   // the server copy, so only the flag changes
        updated.isHostingRave = false
        Task {
            defer { unpublishing = false }
            if await model.saveHostedRave(updated) {
                dismiss()
            } else {
                saveError = model.errorMessage ?? "Please check your connection and try again."
                model.errorMessage = nil
            }
        }
    }
}

private struct PickerMode: Identifiable {
    let components: DatePickerComponents
    var id: UInt { components.rawValue }
}
