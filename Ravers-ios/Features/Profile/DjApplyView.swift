//
//  DjApplyView.swift
//  "Apply as a DJ" (Android features/profile/DjApplyView.kt): showcase on RAVERS.IN and get considered for sets.
//

import SwiftUI

private let djMaxBio = 600
private let djMaxGenres = 6

/// Sounds a DJ can pick: the Party tab's genres (minus "All").
private let djGenres = ["Techno", "Melodic Techno", "House", "Deep House", "Tech House", "Progressive", "Trance",
                        "Drum & Bass", "Afro House", "Minimal", "Hardgroove", "Disco", "Hip-Hop", "Bollywood"]

/// Why SEND is disabled, in form order. Empty when the application can be sent.
func djApplicationProblems(name: String, city: String, genres: Set<String>, years: String, mix: String, bio: String) -> [String] {
    var out: [String] = []
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines).count
    if n < 2 { out.append("Add your artist name.") }
    if n > 60 { out.append("Shorten your artist name to 60 characters.") }
    if city.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 { out.append("Add the city you play from.") }
    if genres.isEmpty { out.append("Pick at least one sound.") }
    if genres.count > djMaxGenres { out.append("Pick up to \(djMaxGenres) sounds.") }
    let y = years.trimmingCharacters(in: .whitespaces)
    if !y.isEmpty, !(0...60).contains(Int(y) ?? -1) { out.append("Years playing should be a number from 0 to 60.") }
    let link = mix.trimmingCharacters(in: .whitespacesAndNewlines)
    if link.isEmpty {
        out.append("Add a link to a mix or set.")
    } else if link.range(of: "^https?://\\S+$", options: [.regularExpression, .caseInsensitive]) == nil || link.count > 300 {
        out.append("The mix link should start with https://")
    }
    if bio.trimmingCharacters(in: .whitespacesAndNewlines).count > djMaxBio { out.append("Keep your bio to \(djMaxBio) characters.") }
    return out
}

struct DjApplyView: View {
    let model: ProfileViewModel
    @State private var loading = true
    @State private var loadError: String?
    @State private var existing: DjApplication?

    var body: some View {
        Group {
            if loading {
                ProfileSubpage("Apply as a DJ") {
                    RvSkeleton(radius: RvRadius.m).frame(height: 120)
                    ForEach(0..<4, id: \.self) { _ in RvSkeleton().frame(height: 52) }
                }
            } else if let loadError {
                ProfileSubpage("Apply as a DJ") {
                    RvErrorState(message: loadError, title: "Couldn't load", onRetry: { Task { await load() } })
                }
            } else {
                DjApplyForm(existing: existing, profile: model.profile)
            }
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        loadError = nil
        do { existing = try await DjApplicationService.shared.mine() } catch {
            loadError = "We couldn't load your application. Check your connection and try again."
        }
        loading = false
    }
}

private struct DjApplyForm: View {
    let existing: DjApplication?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var city: String
    @State private var genres: Set<String>
    @State private var years: String
    @State private var mix: String
    @State private var instagram: String
    @State private var bio: String
    @State private var sending = false
    @State private var withdrawing = false
    @State private var confirmWithdraw = false
    @State private var error: String?

    init(existing: DjApplication?, profile: UserProfile?) {
        self.existing = existing
        _name = State(initialValue: existing?.artistName ?? profile?.displayName ?? "")
        _city = State(initialValue: existing?.city ?? profile?.city ?? "")
        _genres = State(initialValue: Set(existing?.genres ?? []))
        _years = State(initialValue: existing?.yearsPlaying.map(String.init) ?? "")
        _mix = State(initialValue: existing?.mixUrl ?? "")
        _instagram = State(initialValue: existing?.instagram ?? "")
        _bio = State(initialValue: existing?.bio ?? "")
    }

    private var editable: Bool { existing == nil || existing?.isPending == true }
    private var busy: Bool { sending || withdrawing }
    private var problems: [String] { djApplicationProblems(name: name, city: city, genres: genres, years: years, mix: mix, bio: bio) }
    private var bioCount: Int { bio.trimmingCharacters(in: .whitespacesAndNewlines).count }

    var body: some View {
        ProfileSubpage("Apply as a DJ") {
            ProfileIntroCard(
                status: existing?.status.uppercased(), statusDim: existing?.status == "declined",
                title: existing == nil ? "PLAY FOR THE COMMUNITY" : "YOUR DJ APPLICATION",
                message: existing.map { djStatusLine($0.status) }
                    ?? "Get your profile showcased on RAVERS.IN and be considered for sets at our parties. Share your sound and a mix we can listen to."
            )
            ProfileField(label: "ARTIST NAME", text: $name, placeholder: "The name you play under",
                         capitalization: .words, enabled: editable && !busy)
            ProfileField(label: "CITY", text: $city, placeholder: "Where you're based", symbol: "mappin",
                         capitalization: .words, enabled: editable && !busy)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow("YOUR SOUND", color: Rv.textMuted)
                ProfileFlowLayout {
                    ForEach(djGenres, id: \.self) { g in
                        ProfileSelectChip(text: g, selected: genres.contains(g), enabled: editable && !busy) {
                            if genres.contains(g) { genres.remove(g) } else { genres.insert(g) }
                        }
                    }
                }
            }
            ProfileField(label: "YEARS PLAYING", text: Binding(get: { years }, set: { years = String($0.filter(\.isNumber).prefix(2)) }),
                         placeholder: "e.g. 3", keyboard: .numberPad, enabled: editable && !busy)
            ProfileField(label: "MIX OR SET LINK", text: $mix, placeholder: "https://soundcloud.com/…", keyboard: .URL,
                         enabled: editable && !busy, hint: "SoundCloud, Mixcloud, YouTube or any link we can play")
            ProfileField(label: "INSTAGRAM", text: $instagram, placeholder: "@yourhandle", enabled: editable && !busy, hint: "Optional")
            ProfileField(label: "ABOUT YOU", text: $bio, placeholder: "Your sound, residencies, gigs you've played",
                         capitalization: .sentences, multiline: true, enabled: editable && !busy,
                         hint: "\(bioCount) / \(djMaxBio)",
                         error: bioCount > djMaxBio ? "\(bioCount) / \(djMaxBio). Trim it down to send." : nil)
            if editable {
                VStack(spacing: RvSpace.m) {
                    RvButton(existing == nil ? "SEND APPLICATION" : "UPDATE APPLICATION", enabled: problems.isEmpty && !busy,
                             loading: sending, symbol: "paperplane.fill") { submit() }
                    ProfileProblemList(title: "TO SEND", problems: problems)
                    if existing != nil {
                        RvButton("WITHDRAW APPLICATION", variant: .destructive, enabled: !busy, loading: withdrawing, height: 52) {
                            confirmWithdraw = true
                        }
                        .padding(.top, RvSpace.s)
                    }
                }
            }
        }
        .alert("Withdraw application?", isPresented: $confirmWithdraw) {
            Button("Cancel", role: .cancel) {}
            Button("Withdraw", role: .destructive) { withdraw() }
        } message: {
            Text("Your application will be removed. You can apply again any time.")
        }
        .profileAlert("Something went wrong", message: $error)
    }

    private func submit() {
        guard problems.isEmpty, !busy, editable else { return }
        sending = true
        let handle = instagram.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let about = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = DjApplication(
            artistName: name.trimmingCharacters(in: .whitespacesAndNewlines),
            city: city.trimmingCharacters(in: .whitespacesAndNewlines),
            genres: djGenres.filter { genres.contains($0) },
            yearsPlaying: Int(years.trimmingCharacters(in: .whitespaces)),
            mixUrl: mix.trimmingCharacters(in: .whitespacesAndNewlines),
            instagram: handle.isEmpty ? nil : handle,
            bio: about.isEmpty ? nil : about
        )
        Task {
            defer { sending = false }
            do {
                _ = try await DjApplicationService.shared.submit(app)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                self.error = "We couldn't send your application. Check your connection and try again."
            }
        }
    }

    private func withdraw() {
        guard !busy else { return }
        withdrawing = true
        Task {
            defer { withdrawing = false }
            do {
                try await DjApplicationService.shared.withdraw()
                dismiss()
            } catch {
                self.error = "We couldn't withdraw your application. Please try again."
            }
        }
    }
}
