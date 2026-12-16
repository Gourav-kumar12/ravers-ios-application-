//
//  CityPickerView.swift
//  Raverse-ios
//
//  Full-screen city picker for the Party feed: search, auto-detect, a grid of popular cities and an
//  A–Z list of the rest. Cities with parties on show how many.
//
import SwiftUI
import UIKit

struct CityPickerView: View {
    /// The city picked now; nil means every city.
    let current: String?
    /// Party counts keyed by `CityCatalog.canonical` city name.
    let partyCounts: [String: Int]
    let onPick: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @State private var detecting = false
    @State private var detectError: String?
    @State private var locator = CityLocator()
    @FocusState private var searchFocused: Bool

    private var isSearching: Bool { !CityCatalog.key(query).isEmpty }

    /// Listed other cities plus any city a party is in that the catalogue doesn't list.
    private var otherCities: [String] {
        let popular = Set(CityCatalog.popular.map(\.name))
        let extra = partyCounts.keys.filter { !popular.contains($0) }
        return Array(Set(CityCatalog.others + extra)).sorted { $0.localizedCompare($1) == .orderedAscending }
    }

    private var searchResults: [String] {
        (CityCatalog.popular.map(\.name) + otherCities).filter { CityCatalog.matchesSearch($0, query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            searchField
                .padding(.horizontal, 16).padding(.bottom, 12)
            Rectangle().fill(Color.rvBorder).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if isSearching {
                        results
                    } else {
                        detectRow
                        allCitiesRow
                        sectionHeader("POPULAR CITIES")
                        popularGrid
                        sectionHeader("OTHER CITIES")
                        ForEach(otherCities, id: \.self) { cityRow($0) }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Color.rvBackground.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var topBar: some View {
        ZStack {
            Text(current.map(CityCatalog.canonical) ?? "All cities")
                .font(.brand(size: 18, weight: .semibold))
                .foregroundStyle(Color.rvText)
                .lineLimit(1)
                .padding(.horizontal, 60)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.brand(size: 17, weight: .semibold))
                        .foregroundStyle(Color.rvText)
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .accessibilityLabel("Close")
                Spacer()
            }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.rvTextDim)
            TextField("", text: $query, prompt: Text("Search for your city").foregroundStyle(Color.rvTextDim))
                .font(.brand(size: 17))
                .foregroundStyle(Color.rvText)
                .tint(.rvRed)
                .focused($searchFocused)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { if let first = searchResults.first { pick(first) } }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.rvTextDim)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14).frame(height: 52)
        .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(searchFocused ? Color.rvRed.opacity(0.7) : Color.rvBorder, lineWidth: 1))
    }

    // MARK: - Rows

    private var detectRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: detect) {
                HStack(spacing: 14) {
                    if detecting {
                        ProgressView().tint(.rvRed).frame(width: 26)
                    } else {
                        Image(systemName: "scope").font(.brand(size: 22, weight: .medium))
                            .foregroundStyle(Color.rvRed).frame(width: 26)
                    }
                    Text(detecting ? "Finding you…" : "Auto detect my location")
                        .font(.brand(size: 17, weight: .medium))
                        .foregroundStyle(Color.rvRedText)
                    Spacer()
                }
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(detecting)

            if let detectError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(detectError).font(.brand(size: 14)).foregroundStyle(Color.rvTextMuted)
                    if detectError == CityLocator.Failure.denied.errorDescription {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .font(.brand(size: 14, weight: .semibold)).foregroundStyle(Color.rvRedText)
                        .frame(minHeight: 44)
                    }
                }
                .padding(.leading, 40).padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 16)
    }

    private var allCitiesRow: some View {
        Button { pick(nil) } label: {
            HStack(spacing: 14) {
                Image(systemName: "globe.asia.australia").font(.brand(size: 21))
                    .foregroundStyle(current == nil ? Color.rvRed : Color.rvTextMuted).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("All cities").font(.brand(size: 17, weight: .medium)).foregroundStyle(Color.rvText)
                    Text("Every upcoming party, everywhere").font(.brand(size: 13)).foregroundStyle(Color.rvTextDim)
                }
                Spacer()
                if current == nil {
                    Image(systemName: "checkmark").font(.brand(size: 15, weight: .bold)).foregroundStyle(Color.rvRed)
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current == nil ? .isSelected : [])
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.brand(size: 13, weight: .semibold)).tracking(1.5)
            .foregroundStyle(Color.rvTextDim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 12)
            .background(Color.rvSurface)
            .accessibilityAddTraits(.isHeader)
    }

    private var popularGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 4), spacing: 1) {
            ForEach(CityCatalog.popular) { city in
                CityTile(city: city,
                         selected: isCurrent(city.name),
                         parties: partyCounts[city.name] ?? 0) { pick(city.name) }
            }
        }
        .background(Color.rvBorder)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.rvBorder).frame(height: 1) }
    }

    private func cityRow(_ city: String) -> some View {
        let selected = isCurrent(city)
        let count = partyCounts[city] ?? 0
        return Button { pick(city) } label: {
            HStack(spacing: 10) {
                if selected { Circle().fill(Color.rvRed).frame(width: 7, height: 7) }
                Text(city)
                    .font(.brand(size: 17, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Color.rvText)
                Spacer()
                if count > 0 {
                    Text(count == 1 ? "1 party" : "\(count) parties")
                        .font(.brand(size: 12, weight: .semibold)).foregroundStyle(Color.rvRedText)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.rvRed.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.rvBorder).frame(height: 1).padding(.leading, 16)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var results: some View {
        if searchResults.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "mappin.slash").font(.brand(size: 30)).foregroundStyle(Color.rvRed)
                Text("No city called “\(query.trimmingCharacters(in: .whitespaces))”")
                    .font(.brand(size: 17, weight: .semibold)).foregroundStyle(Color.rvText)
                    .multilineTextAlignment(.center)
                Text("Check the spelling, or try a nearby big city.")
                    .font(.brand(size: 14)).foregroundStyle(Color.rvTextMuted)
            }
            .frame(maxWidth: .infinity).padding(.horizontal, 32).padding(.vertical, 48)
        } else {
            ForEach(searchResults, id: \.self) { cityRow($0) }
        }
    }

    // MARK: - Actions

    private func isCurrent(_ city: String) -> Bool {
        current.map { CityCatalog.matches($0, city) } ?? false
    }

    private func pick(_ city: String?) {
        UISelectionFeedbackGenerator().selectionChanged()
        onPick(city)
        dismiss()
    }

    private func detect() {
        searchFocused = false
        detectError = nil
        detecting = true
        Task {
            defer { detecting = false }
            do {
                let found = try await locator.detectCity()
                pick(CityCatalog.canonical(found))
            } catch {
                detectError = (error as? LocalizedError)?.errorDescription ?? CityLocator.Failure.noCity.errorDescription
            }
        }
    }
}

// MARK: - Popular city tile

private struct CityTile: View {
    let city: PickerCity
    let selected: Bool
    let parties: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: city.symbol)
                    .font(.brand(size: 30, weight: .light))
                    .foregroundStyle(selected ? Color.rvRed : Color.rvTextMuted)
                    .frame(height: 38)
                HStack(spacing: 5) {
                    if selected { Circle().fill(Color.rvRed).frame(width: 6, height: 6) }
                    Text(city.name)
                        .font(.brand(size: 13, weight: selected ? .bold : .medium))
                        .foregroundStyle(Color.rvText)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                Text(parties > 0 ? (parties == 1 ? "1 party" : "\(parties) parties") : " ")
                    .font(.brand(size: 11, weight: .semibold))
                    .foregroundStyle(Color.rvRedText)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 116)
            .background(selected ? Color.rvRed.opacity(0.10) : Color.rvBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parties > 0 ? "\(city.name), \(parties) parties" : city.name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

#Preview {
    CityPickerView(current: "Bengaluru", partyCounts: ["Bengaluru": 3, "Goa": 1, "Kasol": 2]) { _ in }
}
