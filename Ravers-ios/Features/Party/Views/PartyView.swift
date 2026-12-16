//
//  PartyView.swift
//  Raverse-ios
//
//  The Party feed, matching Android's redesign: hero with city picker, sticky genre chips, DJ circles,
//  Today / Tomorrow / This weekend tiles and full-width party cards. iOS keeps its Liquid Glass surfaces.
//
import SwiftUI
import UIKit

struct PartyView: View {
    @State private var model = PartyViewModel()
    private var bookmarks: PartyBookmarks { PartyBookmarks.shared }
    /// The picked city, kept between launches ("" = every city).
    @AppStorage("party.city") private var savedCity = ""
    @State private var showCityPicker = false
    @State private var showMap = false
    @State private var when: PartyWhen?
    @State private var openDj: Dj?
    @State private var showAllArtists = false
    @State private var openEvent: Event?
    @State private var searchText = ""
    /// Going / discussion counts on the cards, kept live while the list is on screen.
    @State private var cardSocial: [String: PartyCardSocial] = [:]
    @State private var cardLive = CommunityLive()
    @FocusState private var searchFocused: Bool
    private var searching: Bool { searchFocused || !searchText.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Search looks at every party (any genre, city or date), plus a hosted rave.
    private var searchPool: [Event] { model.events }
    private var searchHints: [String] {
        var hints = ["techno", city.map(CityCatalog.canonical) ?? "Bengaluru"]
        hints += Dj.from(model.events).prefix(2).map(\.name)
        hints += model.events.prefix(2).map(\.venue)
        hints += ["house", "this weekend's parties"]
        return hints
    }

    private var savedIDs: Set<String> { bookmarks.ids }
    private var city: String? {
        get { savedCity.isEmpty ? nil : savedCity }
        nonmutating set { savedCity = newValue ?? "" }
    }
    /// Upcoming parties per city, for the picker's counts.
    private var partyCounts: [String: Int] {
        Dictionary(grouping: model.events, by: { CityCatalog.canonical($0.city) }).mapValues(\.count)
    }
    /// Parties for the genre and city (DJs follow this, not the date filter).
    private var inCity: [Event] { publishedEvents.filter { e in city.map { CityCatalog.matches(e.city, $0) } ?? true } }
    private var shown: [Event] { inCity.filter { e in when.map { $0.contains(e.date) } ?? true } }
    /// The map shows parties in every city for the genre and date picked; it opens on the picked city.
    private var mapEvents: [Event] { publishedEvents.filter { e in when.map { $0.contains(e.date) } ?? true } }
    private var djs: [Dj] { Dj.from(inCity.filter { !$0.id.hasPrefix("hosted-rave-") }) }
    /// The flagged artist of the week when they play here, else the top headliner.
    private var artistOfWeek: Dj? { djs.first { ArtistCatalog.info(for: $0).featured } ?? djs.first }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                PartyHero {
                    HStack(spacing: 8) {
                        mapButton
                        cityPicker
                    }
                }
                Section {
                    if searching {
                        PartySearchResults(query: searchText, events: searchPool, djs: Dj.from(model.events), city: city,
                                           savedIDs: savedIDs, genres: model.genres,
                                           onPick: { searchText = $0 },
                                           onOpen: { openEvent = $0 },
                                           onOpenDj: { openDj = $0 },
                                           onSave: toggleSave)
                            .padding(.bottom, 40)
                    } else {
                    if let artistOfWeek {
                        ArtistOfWeekCard(dj: artistOfWeek) { openDj = artistOfWeek }
                            .padding(.horizontal, 18).padding(.top, 4)
                    }
                    if !djs.isEmpty {
                        TrendingDjRow(djs: djs, onOpen: { openDj = $0 }, onSeeAll: { showAllArtists = true })
                    }
                    WhenTiles(selected: $when)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                    content
                    }
                } header: {
                    VStack(spacing: 0) {
                        HStack(spacing: RvSpace.s) {
                            PartySearchBar(text: $searchText, focused: $searchFocused, hints: searchHints)
                            if searching {
                                Button("Cancel") {
                                    withAnimation(.snappy) { searchText = ""; searchFocused = false }
                                }
                                .font(.brand(size: 15, weight: .semibold)).foregroundStyle(Color.rvText)
                                .frame(minHeight: 44)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, searching ? 10 : 2)
                        .animation(.snappy, value: searching)
                        if !searching { genreChips }
                    }
                    .background(Color.rvBackground)
                }
            }
            .padding(.bottom, 28)
            .frame(maxWidth: 560)
            .scrollDismissesKeyboard(.immediately)
            .frame(maxWidth: .infinity)
        }
        .background(Color.rvBackground.ignoresSafeArea())
        .refreshable { await model.load() }
        .task {
            await model.load()
            await ArtistFollows.shared.refresh(Dj.from(model.events))
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $openEvent) { EventDetailView(event: $0) }
        .navigationDestination(item: $openDj) { ArtistProfileView(dj: $0) }
        .navigationDestination(isPresented: $showAllArtists) { AllArtistsView(djs: djs) }
        .fullScreenCover(isPresented: $showMap) {
            PartyMapView(events: mapEvents, focusCity: city, savedIDs: savedIDs, onSave: toggleSave) { event in
                showMap = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    openEvent = event
                }
            }
        }
        .fullScreenCover(isPresented: $showCityPicker) {
            CityPickerView(current: city, partyCounts: partyCounts) { picked in
                withAnimation(.snappy) { city = picked }
            }
        }
    }

    // MARK: - Pieces

    private var cityPicker: some View {
        Button { showCityPicker = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "mappin").foregroundStyle(Color.rvRed)
                Text(city.map(CityCatalog.canonical) ?? "All cities").foregroundStyle(Color.rvText).lineLimit(1)
                Image(systemName: "chevron.down").font(.brand(.caption)).foregroundStyle(Color.rvTextMuted)
            }
            .font(.brand(size: 14, weight: .semibold))
            .padding(.horizontal, 14).frame(minHeight: 44)
            .glassEffect(.regular.interactive(), in: Capsule())
        }
        .accessibilityLabel("City, \(city ?? "All cities"). Change city")
    }

    /// Opens every party on a map, starting on the picked city.
    private var mapButton: some View {
        Button { showMap = true } label: {
            Image(systemName: "map.fill")
                .font(.brand(size: 16, weight: .semibold))
                .foregroundStyle(Color.rvRed)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .accessibilityLabel("Show parties on a map")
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
                .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 8)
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
                        PartyRowCard(event: event, isSaved: savedIDs.contains(event.id), social: cardSocial[event.id]) { toggleSave(event) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the party")
                }
            }
            .animation(.easeOut(duration: 0.25), value: cardSocial)
            .padding(.horizontal, 18).padding(.top, 4)
            .task(id: shown.map(\.id)) { await loadCardSocial() }
            .onAppear {
                cardLive.start("party-cards", tables: [.init(name: "party_social_counts"), .init(name: "community_posts")]) {
                    await loadCardSocial()
                }
            }
            .onDisappear { cardLive.stop() }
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

    /// Keeps the last good counts when the server can't be reached (or Community isn't switched on yet).
    private func loadCardSocial() async {
        guard let fresh = try? await CommunityService.socialList(shown.map(\.id)) else { return }
        cardSocial.merge(fresh) { _, new in new }
    }

    private func toggleSave(_ event: Event) {
        UISelectionFeedbackGenerator().selectionChanged()
        bookmarks.toggle(event.id)
    }


    /// The feed. (The old profile-only "Host a rave" listing is gone: hosting is now a request that RAVERS.IN
    /// reviews and publishes as a real party, so it arrives through `model` like every other party.)
    private var publishedEvents: [Event] { model.filteredEvents }
}

#Preview {
    NavigationStack {
        PartyView()
    }
    .environment(ProfileViewModel())
}
