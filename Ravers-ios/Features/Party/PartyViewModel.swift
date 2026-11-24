//
//  PartyViewModel.swift
//  Raverse-ios
//

import SwiftUI

@Observable
final class PartyViewModel {
    var events: [Event] = []
    var genres: [String] = ["All", "Techno", "Melodic Techno", "House",
                            "Drum & Bass", "Minimal", "Psytrance"]
    var selectedGenre = "All"
    var locationLabel = "Upcoming parties"

    /// Events matching the selected genre chip.
    var filteredEvents: [Event] {
        guard selectedGenre != "All" else { return events }
        return events.filter { $0.genres.contains(selectedGenre) }
    }

    var cancelledIDs: Set<String> = []
    var isLoading = false
    /// True once the feed came from the server or its disk cache (not the offline fallback).
    var loaded = false
    var errorMessage: String?

    /// Shows the disk cache straight away, then replaces it with the server's parties. A failed
    /// refresh keeps what is showing.
    @MainActor
    func load() async {
        if !loaded, let cached = PartyRepository.cached() {
            events = cached.events
            cancelledIDs = cached.cancelledIDs
            loaded = true
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let feed = try await PartyRepository.fetch()
            events = feed.events
            cancelledIDs = feed.cancelledIDs
            loaded = true
            errorMessage = nil
        } catch {
            if !loaded { errorMessage = "Couldn't load parties. Check your connection and pull to refresh." }
        }
    }
}
