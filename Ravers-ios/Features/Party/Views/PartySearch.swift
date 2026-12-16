//
//  PartySearch.swift
//  Raverse-ios
//
//  The Party feed's search: a sticky bar with a rotating hint ("Search "techno"", "Search "Bengaluru""…),
//  recent searches and quick picks while it's empty, and instant results across party names, venues,
//  cities, genres and the artists on each lineup.
//

import SwiftUI

enum PartySearch {
    /// Case- and accent-insensitive; every word must match one of the party's fields.
    static func results(_ query: String, in events: [Event], city: String?) -> [Event] {
        let words = normalize(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let matches = events.filter { e in
            let hay = normalize(([e.name, e.venue, e.city] + e.genres + e.lineup.map(\.artist)).joined(separator: " "))
            return words.allSatisfy { hay.contains($0) }
        }
        // Name matches first, then parties in the picked city, then soonest.
        let q = normalize(query)
        return matches.sorted { a, b in
            let an = normalize(a.name).contains(q), bn = normalize(b.name).contains(q)
            if an != bn { return an }
            if let city {
                let ac = CityCatalog.matches(a.city, city), bc = CityCatalog.matches(b.city, city)
                if ac != bc { return ac }
            }
            return a.date < b.date
        }
    }

    static func artists(_ query: String, in djs: [Dj]) -> [Dj] {
        let q = normalize(query)
        guard q.count >= 2 else { return [] }
        return djs.filter { normalize($0.name).contains(q) }
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "&", with: " and ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Recent searches, newest first, kept on this device only.
@MainActor
enum RecentPartySearches {
    private static let key = "party.recentSearches"
    static func all() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ q: String) {
        let clean = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return }
        var list = all().filter { $0.caseInsensitiveCompare(clean) != .orderedSame }
        list.insert(clean, at: 0)
        UserDefaults.standard.set(Array(list.prefix(8)), forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

struct PartySearchBar: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let hints: [String]
    @State private var hint = 0
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: RvSpace.m) {
            Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .semibold)).foregroundStyle(Rv.textMuted)
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    HStack(spacing: 4) {
                        Text("Search")
                        Text("“\(hints.isEmpty ? "parties" : hints[hint % hints.count])”")
                            .id(hint)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                    removal: .move(edge: .top).combined(with: .opacity)))
                    }
                    .rvStyle(RvType.body).foregroundStyle(Rv.textDim)
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                TextField("", text: $text)
                    .focused(focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .font(RvType.body.font).foregroundStyle(Rv.text).tint(Rv.red)
                    .accessibilityLabel("Search parties, artists, venues and cities")
                    .onSubmit { RecentPartySearches.add(text) }
            }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Rv.textDim).frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, RvSpace.l).frame(minHeight: 52)
        .glassEffect(.regular.interactive(), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { focused.wrappedValue = true }
        .task(id: text.isEmpty) {
            guard text.isEmpty, !reduced, hints.count > 1 else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2.4)) } catch { return }
                withAnimation(.easeInOut(duration: 0.35)) { hint += 1 }
            }
        }
    }
}

/// What shows under the bar while searching: suggestions when empty, results when typing.
struct PartySearchResults: View {
    let query: String
    let events: [Event]
    let djs: [Dj]
    let city: String?
    let savedIDs: Set<String>
    let genres: [String]
    let onPick: (String) -> Void
    let onOpen: (Event) -> Void
    let onOpenDj: (Dj) -> Void
    let onSave: (Event) -> Void
    @State private var recents = RecentPartySearches.all()

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: RvSpace.l) {
            if trimmed.isEmpty { suggestions } else { results(trimmed) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.top, RvSpace.s)
    }

    @ViewBuilder private var suggestions: some View {
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: RvSpace.s) {
                HStack {
                    Eyebrow("Recent searches")
                    Spacer()
                    TextAction("Clear", color: Rv.textMuted) { RecentPartySearches.clear(); recents = [] }
                }
                FlowChips(items: recents, symbol: "clock.arrow.circlepath", onTap: onPick)
            }
        }
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Eyebrow("Popular")
            FlowChips(items: Array(genres.filter { $0 != "All" }.prefix(6)) + Array(djs.prefix(4).map(\.name)),
                      symbol: "flame", onTap: onPick)
        }
    }

    @ViewBuilder private func results(_ q: String) -> some View {
        let found = PartySearch.results(q, in: events, city: city)
        let artists = PartySearch.artists(q, in: djs)
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow("Artists")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: RvSpace.l) {
                        ForEach(artists) { dj in
                            Button { RecentPartySearches.add(q); onOpenDj(dj) } label: {
                                VStack(spacing: 6) {
                                    ArtistCircle(dj: dj, size: 58)
                                    Text(dj.name).rvStyle(RvType.label).foregroundStyle(Rv.text).lineLimit(1)
                                }
                                .frame(width: 84)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        Text(found.isEmpty ? "No parties match “\(q)”" : "\(found.count) \(found.count == 1 ? "party" : "parties") for “\(q)”")
            .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
        if found.isEmpty {
            RvEmptyState(symbol: "magnifyingglass", title: "Nothing found",
                         message: "Try an artist, a venue, a city or a sound like techno or house.")
        } else {
            LazyVStack(spacing: 14) {
                ForEach(found) { event in
                    Button { RecentPartySearches.add(q); onOpen(event) } label: {
                        PartyRowCard(event: event, isSaved: savedIDs.contains(event.id)) { onSave(event) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Wrapping row of tappable chips.
private struct FlowChips: View {
    let items: [String]
    let symbol: String
    let onTap: (String) -> Void
    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button { onTap(item) } label: {
                    Label(item, systemImage: symbol).rvStyle(RvType.label).foregroundStyle(Rv.text)
                        .padding(.horizontal, 12).frame(minHeight: 36)
                        .overlay(Capsule().stroke(Rv.border))
                        .contentShape(Capsule())
                }
                .buttonStyle(RvPressStyle())
            }
        }
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { y += row + spacing; x = 0; row = 0 }
            x += s.width + spacing; row = max(row, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}
