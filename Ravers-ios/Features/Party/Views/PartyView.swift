//
//  PartyView.swift
//  Raverse-ios
//
//  The Party feed, matching Android's redesign: hero with city picker, sticky genre chips, DJ circles,
//  Today / Tomorrow / This weekend tiles and full-width party cards. iOS keeps its Liquid Glass surfaces.
//
import SwiftUI

struct PartyView: View {
    @Environment(ProfileViewModel.self) private var profileModel
    @State private var model = PartyViewModel()
    @AppStorage("raverse.party.saved") private var savedRaw = ""
    @State private var city: String?
    @State private var when: PartyWhen?
    @State private var openDj: Dj?
    @State private var openEvent: Event?

    private var savedIDs: Set<String> { Set(savedRaw.split(separator: ",").map(String.init)) }
    private var cities: [String] { Array(Set(model.events.map(\.city))).sorted() }
    /// Parties for the genre and city (DJs follow this, not the date filter).
    private var inCity: [Event] { publishedEvents.filter { city == nil || $0.city == city } }
    private var shown: [Event] { inCity.filter { e in when.map { $0.contains(e.date) } ?? true } }
    private var djs: [Dj] { Dj.from(inCity.filter { !$0.id.hasPrefix("hosted-rave-") }) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                PartyHero { cityPicker }
                Section {
                    if !djs.isEmpty {
                        DjRow(djs: djs) { openDj = $0 }
                    }
                    WhenTiles(selected: $when)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                    content
                } header: {
                    genreChips
                }
            }
            .padding(.bottom, 28)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color.rvBackground.ignoresSafeArea())
        .refreshable { await model.load() }
        .task { await model.load() }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $openEvent) { EventDetailView(event: $0) }
        .sheet(item: $openDj) { dj in
            DjProfileView(dj: dj) { event in
                openDj = nil
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    openEvent = event
                }
            }
        }
    }

    // MARK: - Pieces

    private var cityPicker: some View {
        Menu {
            Picker("City", selection: $city) {
                Text("All cities").tag(String?.none)
                ForEach(cities, id: \.self) { Text($0).tag(String?.some($0)) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "mappin").foregroundStyle(Color.rvRed)
                Text(city ?? "All cities").foregroundStyle(Color.rvText).lineLimit(1)
                Image(systemName: "chevron.down").font(.brand(.caption)).foregroundStyle(Color.rvTextMuted)
            }
            .font(.brand(size: 14, weight: .semibold))
            .padding(.horizontal, 14).frame(minHeight: 44)
            .glassEffect(.regular.interactive(), in: Capsule())
        }
        .accessibilityLabel("City, \(city ?? "All cities"). Change city")
    }

    private var genreChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer {
                HStack(spacing: 8) {
                    ForEach(model.genres, id: \.self) { genre in
                        GenreChip(genre: genre, selected: model.selectedGenre == genre) {
                            withAnimation(.snappy) { model.selectedGenre = genre }
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
            }
        }
        .background(Color.rvBackground)
    }

    @ViewBuilder private var content: some View {
        if let error = model.errorMessage, model.events.isEmpty {
            emptyState(title: "Signal lost", message: error, action: "Try again") { Task { await model.load() } }
        } else if !model.loaded && model.isLoading && shown.isEmpty {
            ProgressView().tint(.rvRed).frame(maxWidth: .infinity).padding(.vertical, 40)
        } else if shown.isEmpty {
            emptyState(
                title: when.map { "No parties \($0.label.lowercased())" }
                    ?? (city != nil && model.selectedGenre == "All" ? "No nights in \(city!) yet" : "No \(model.selectedGenre) nights yet"),
                message: when != nil ? "Nothing on for that date yet. Browse every upcoming party instead."
                    : "Nothing on the calendar for this sound right now. Check back soon or browse every party.",
                action: "Show all"
            ) {
                withAnimation { model.selectedGenre = "All"; city = nil; when = nil }
            }
        } else {
            LazyVStack(spacing: 14) {
                ForEach(shown) { event in
                    Button { openEvent = event } label: {
                        PartyRowCard(event: event, isSaved: savedIDs.contains(event.id)) { toggleSave(event) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the party")
                }
            }
            .padding(.horizontal, 18).padding(.top, 4)
        }
    }

    private func emptyState(title: String, message: String, action: String, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform").font(.brand(size: 34)).foregroundStyle(Color.rvRed)
            Text(title).font(.brand(size: 20, weight: .black)).foregroundStyle(Color.rvText)
            Text(message).font(.brand(size: 15)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center)
            Button(action, action: perform)
                .font(.brand(size: 15, weight: .semibold)).foregroundStyle(Color.rvText)
                .padding(.horizontal, 18).frame(minHeight: 44)
                .glassEffect(.regular.interactive(), in: Capsule())
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 32).padding(.vertical, 40)
    }

    private func toggleSave(_ event: Event) {
        var ids = savedIDs
        if ids.contains(event.id) { ids.remove(event.id) } else { ids.insert(event.id) }
        savedRaw = ids.sorted().joined(separator: ",")
    }

    /// A rave shared from Edit Profile appears at the top of the Party feed.
    private var publishedEvents: [Event] {
        guard let profile = profileModel.profile,
              profile.isHostingRave,
              !profile.hostedRaveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !profile.hostedRaveVenue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return model.filteredEvents
        }

        let hostEvent = Event(
            id: "hosted-rave-\(profile.id)",
            name: profile.hostedRaveName.uppercased(),
            venue: profile.hostedRaveVenue,
            city: profile.city,
            distanceKm: nil,
            date: profile.hostedRaveDate,
            genres: profile.genres.isEmpty ? ["House"] : profile.genres,
            fromPrice: 0,
            imageName: "party-1",
            passes: [],
            about: profile.hostedRaveDetails.isEmpty ? "Hosted by \(profile.displayName)." : profile.hostedRaveDetails,
            aboutTitle: "HOSTED RAVE"
        )

        guard model.selectedGenre == "All" || hostEvent.genres.contains(model.selectedGenre) else {
            return model.filteredEvents
        }
        return [hostEvent] + model.filteredEvents
    }
}

#Preview {
    NavigationStack {
        PartyView()
    }
    .environment(ProfileViewModel())
}
