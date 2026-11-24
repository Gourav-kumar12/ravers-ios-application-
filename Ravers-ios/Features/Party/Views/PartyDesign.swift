import SwiftUI
import UIKit

// The Party screen's pieces, matching the Android redesign (hero, genre chips, date tiles, row cards,
// DJ circles and profile) with iOS Liquid Glass surfaces.

// MARK: - Poster image

/// A party poster: a remote URL (uploaded poster), a bundled asset name, or a red fallback.
struct PartyPoster: View {
    let imageName: String

    var body: some View {
        if imageName.hasPrefix("http"), let url = URL(string: imageName) {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else { fallback }
            }
        } else if !imageName.isEmpty, UIImage(named: imageName) != nil {
            Image(imageName).resizable().scaledToFill()
        } else {
            fallback
        }
    }

    private var fallback: some View {
        LinearGradient(colors: [Color.rvRedDeep, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.white.opacity(0.4)))
    }
}

// MARK: - Hero

/// Logo, a trailing control (city picker), and the big "PARTIES / FIND · BOOK · RAVE" title over a
/// dimmed crowd photo.
struct PartyHero<Trailing: View>: View {
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ZStack(alignment: .topLeading) {
            Image("party-2").resizable().scaledToFill()
                .frame(height: 232).frame(maxWidth: .infinity).clipped()
                .accessibilityHidden(true)
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.85), location: 0.38),
                                   .init(color: .black.opacity(0.15), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.55), .init(color: .rvBackground, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image("subscription-logo").resizable().scaledToFill()
                        .frame(width: 132, height: 36).clipped()
                        .accessibilityLabel("RAVERS.IN")
                    Spacer()
                    trailing
                }
                Spacer()
                Text("PARTIES")
                    .font(.system(size: 54, weight: .black).italic())
                    .foregroundStyle(LinearGradient(colors: [.white, Color(red: 0.79, green: 0.78, blue: 0.75)],
                                                    startPoint: .top, endPoint: .bottom))
                    .accessibilityAddTraits(.isHeader)
                Text("FIND  •  BOOK  •  RAVE")
                    .font(.system(size: 13, weight: .semibold)).tracking(4)
                    .foregroundStyle(Color.rvTextMuted)
                    .padding(.top, 4).padding(.bottom, 8)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(height: 232)
    }
}

// MARK: - Genre chips

private func genreSymbol(_ genre: String) -> String {
    switch genre {
    case "All": "waveform"
    case "Techno": "headphones"
    case "Melodic Techno": "square.stack.3d.up"
    case "House": "house"
    case "Drum & Bass": "square.grid.2x2"
    case "Minimal": "square"
    default: "infinity"
    }
}

/// Genre pill with its icon; the selected one is a glowing red gradient, the rest Liquid Glass.
struct GenreChip: View {
    let genre: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(genre, systemImage: genreSymbol(genre))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(selected ? .white : Color.rvText)
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background {
                    if selected {
                        Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.16, blue: 0.24), .rvRedDeep],
                                                      startPoint: .top, endPoint: .bottom))
                            .shadow(color: .rvRed.opacity(0.55), radius: 10)
                    }
                }
                .glassEffect(selected ? .identity : .regular, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selected)
    }
}

// MARK: - When filter

enum PartyWhen: String, CaseIterable, Identifiable {
    case today, tomorrow, weekend
    var id: String { rawValue }
    var label: String { switch self { case .today: "Today"; case .tomorrow: "Tomorrow"; case .weekend: "This weekend" } }
    var lines: String { switch self { case .today: "TODAY"; case .tomorrow: "TOMORROW"; case .weekend: "THIS\nWEEKEND" } }
    var symbol: String { switch self { case .today: "calendar.badge.clock"; case .tomorrow: "calendar"; case .weekend: "bolt" } }

    /// Days covered, in the phone's calendar. The weekend is Fri–Sun; from Friday on it starts today.
    func contains(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> Bool {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        switch self {
        case .today: return day == today
        case .tomorrow: return day == calendar.date(byAdding: .day, value: 1, to: today)
        case .weekend:
            // weekday: Sun = 1 … Sat = 7. Map to Mon = 1 … Sun = 7.
            let w = calendar.component(.weekday, from: today)
            let dow = w == 1 ? 7 : w - 1
            let friday = dow >= 5 ? today : calendar.date(byAdding: .day, value: 5 - dow, to: today)!
            let sunday = calendar.date(byAdding: .day, value: 7 - dow, to: today)!
            return day >= friday && day <= sunday
        }
    }
}

/// Three glass tiles. Tapping one filters the list; tapping it again clears it.
struct WhenTiles: View {
    @Binding var selected: PartyWhen?

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                ForEach(PartyWhen.allCases) { w in
                    let on = selected == w
                    Button {
                        withAnimation(.snappy) { selected = on ? nil : w }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: w.symbol).font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(on ? Color.rvRed : Color.rvText)
                            Text(w.lines)
                                .font(.system(size: w == .weekend ? 14 : 16, weight: .heavy).width(.condensed))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(on ? Color.rvRed : Color.rvText)
                        }
                        .frame(maxWidth: .infinity, minHeight: 76)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 18)
                                    .fill(RadialGradient(colors: [.rvRed.opacity(0.35), .clear], center: .center, startRadius: 0, endRadius: 70))
                                RoundedRectangle(cornerRadius: 18).stroke(Color.rvRed.opacity(0.8))
                            }
                        }
                        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show parties \(w.label.lowercased())")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .sensoryFeedback(.selection, trigger: selected)
    }
}

// MARK: - Party card

/// Full-width party card: poster on the left fading into the details, red "Starts at" pill.
struct PartyRowCard: View {
    let event: Event
    let isSaved: Bool
    let onSave: () -> Void

    private static let badge: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        return f
    }()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            GeometryReader { geo in
            HStack(spacing: 0) {
                PartyPoster(imageName: event.imageName)
                    .frame(width: geo.size.width * 0.46)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .overlay(LinearGradient(stops: [.init(color: .clear, location: 0.6),
                                                    .init(color: Color(red: 0.07, green: 0.07, blue: 0.08), location: 1)],
                                            startPoint: .leading, endPoint: .trailing))
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(Self.badge.string(from: event.date).uppercased())  •  \(event.city.uppercased())")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.rvTextMuted).lineLimit(1)
                        .padding(.trailing, 30)
                    Text(event.name.uppercased())
                        .font(.system(size: 22, weight: .black)).foregroundStyle(Color.rvText)
                        .lineLimit(2).minimumScaleFactor(0.8)
                    Label(event.venue, systemImage: "mappin")
                        .font(.system(size: 13)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
                    HStack(spacing: 8) {
                        Text(event.fromPrice > 0 ? "Starts at ₹\(event.fromPrice.formatted())" : "Hosted by you")
                            .font(.system(size: 14, weight: .bold)).lineLimit(1)
                        Image(systemName: "arrow.right").font(.system(size: 13, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.16, blue: 0.24), .rvRedDeep],
                                                              startPoint: .leading, endPoint: .trailing)))
                    .shadow(color: .rvRed.opacity(0.5), radius: 8)
                    .padding(.top, 2)
                }
                .padding(.leading, 4).padding(.trailing, 12).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            }
            Button(action: onSave) {
                Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isSaved ? Color.rvRed : Color.rvText)
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(6)
            .accessibilityLabel(isSaved ? "Remove \(event.name) from saved" : "Save \(event.name)")
        }
        .frame(height: 176)
        .background(LinearGradient(colors: [Color(red: 0.11, green: 0.106, blue: 0.125), Color(red: 0.055, green: 0.055, blue: 0.067)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24)
            .stroke(LinearGradient(colors: [.white.opacity(0.1), .rvRed.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - DJs

/// One set on one night.
struct DjSet: Hashable {
    let event: Event
    let time: String
    let isHeadline: Bool
    let b2bWith: String?
}

/// An artist on the parties' lineups, with the nights they play (soonest first).
struct Dj: Identifiable, Hashable {
    let name: String
    let bio: String?
    let sets: [DjSet]
    var id: String { name.lowercased() }
    var genres: [String] { sets.flatMap(\.event.genres).uniqued() }
    var cities: [String] { sets.map(\.event.city).uniqued() }
    var headlines: Bool { sets.contains { $0.isHeadline } }
    /// One entry per party, in date order.
    var parties: [[DjSet]] {
        var order: [String] = []
        var groups: [String: [DjSet]] = [:]
        for s in sets {
            if groups[s.event.id] == nil { order.append(s.event.id) }
            groups[s.event.id, default: []].append(s)
        }
        return order.compactMap { groups[$0] }
    }
    var initials: String {
        let words = name.split(separator: " ")
        if words.count >= 2 { return "\(words[0].prefix(1))\(words[1].prefix(1))".uppercased() }
        return String(name.prefix(2)).uppercased()
    }

    private static let bios: [String: String] = [
        "nullpoint": "Bengaluru warehouse resident. Hypnotic, stripped-back techno that builds for hours.",
        "tremor kaur": "Peak-time techno with industrial edges. Known for long, relentless sets.",
        "arka": "Driving, percussive techno. Closes the night, usually back to back.",
        "kaali hertz": "Rolling drum & bass from Mumbai's basement scene.",
        "subtxt": "Heavy, minimal bass pressure. Headlines Bassment nights.",
        "mira sol": "Warm, deep house warm-ups that set the room's pace.",
        "deep kavya": "Late-night house and garage selector from Delhi.",
    ]

    /// Every artist on the events' lineups ("ARKA b2b NULLPOINT" counts for both). Headliners first,
    /// then by their next set.
    static func from(_ events: [Event]) -> [Dj] {
        var order: [String] = []
        var names: [String: String] = [:]
        var sets: [String: [DjSet]] = [:]
        for event in events.sorted(by: { $0.date < $1.date }) {
            for slot in event.lineup {
                let artists = slot.artist.components(separatedBy: " b2b ")
                    .flatMap { $0.components(separatedBy: " B2B ") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                for artist in artists {
                    let key = artist.lowercased()
                    if names[key] == nil { names[key] = artist; order.append(key) }
                    let partner = artists.filter { $0 != artist }.joined(separator: " & ")
                    sets[key, default: []].append(DjSet(event: event, time: slot.time, isHeadline: slot.isHeadline,
                                                        b2bWith: partner.isEmpty ? nil : partner))
                }
            }
        }
        return order.map { Dj(name: names[$0]!, bio: bios[$0], sets: sets[$0] ?? []) }
            .sorted { a, b in
                if a.headlines != b.headlines { return a.headlines }
                return (a.sets.first?.event.date ?? .distantFuture) < (b.sets.first?.event.date ?? .distantFuture)
            }
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}

/// A monogram disc; headliners get the red ring and glow.
struct DjAvatar: View {
    let dj: Dj
    let size: CGFloat

    var body: some View {
        Text(dj.initials)
            .font(.system(size: size * 0.32, weight: .black))
            .foregroundStyle(Color.rvText)
            .frame(width: size, height: size)
            .background(Circle().fill(RadialGradient(colors: [Color.rvSurface, .black], center: .center,
                                                     startRadius: 0, endRadius: size / 2)))
            .padding(max(3, size / 22))
            .overlay(Circle().stroke(dj.headlines
                                     ? AnyShapeStyle(LinearGradient(colors: [.rvRed, .rvRedDeep], startPoint: .top, endPoint: .bottom))
                                     : AnyShapeStyle(Color.rvBorder),
                                     lineWidth: max(2, size / 28)))
            .shadow(color: dj.headlines ? .rvRed.opacity(0.6) : .clear, radius: size * 0.18)
    }
}

/// DJ circles under the genre chips. Tapping one opens their profile.
struct DjRow: View {
    let djs: [Dj]
    let onOpen: (Dj) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(djs) { dj in
                    Button { onOpen(dj) } label: {
                        VStack(spacing: 8) {
                            DjAvatar(dj: dj, size: 62)
                            Text(dj.name).font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.rvText).lineLimit(1)
                        }
                        .frame(width: 76)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dj.name + (dj.headlines ? ", headliner" : ""))
                    .accessibilityHint("Opens their profile")
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
        }
        .scrollTargetBehavior(.viewAligned)
    }
}

/// A DJ's profile: who they are, their sound, and every night they play. Tapping a night opens it.
struct DjProfileView: View {
    let dj: Dj
    let onOpenEvent: (Event) -> Void
    @Environment(\.dismiss) private var dismiss

    private static let badge: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        return f
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 8) {
                        DjAvatar(dj: dj, size: 120).padding(.top, 16)
                        Text(dj.name.uppercased()).font(.system(size: 34, weight: .black))
                            .foregroundStyle(Color.rvText).multilineTextAlignment(.center)
                            .padding(.top, 12).accessibilityAddTraits(.isHeader)
                        Text((dj.genres + dj.cities).joined(separator: " · "))
                            .font(.system(size: 14)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center)
                        if dj.headlines {
                            Text("Headliner").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.rvRed)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    if let bio = dj.bio {
                        Text(bio).font(.system(size: 16)).foregroundStyle(Color.rvTextMuted).padding(.top, 24)
                    }
                    Text(dj.parties.count == 1 ? "PLAYING AT 1 PARTY" : "PLAYING AT \(dj.parties.count) PARTIES")
                        .font(.system(size: 12, weight: .bold, design: .monospaced)).tracking(1)
                        .foregroundStyle(Color.rvTextMuted).padding(.top, 28).padding(.bottom, 12)
                    VStack(spacing: 0) {
                        ForEach(Array(dj.parties.enumerated()), id: \.offset) { i, sets in
                            if i > 0 { Divider().overlay(Color.rvBorder) }
                            partyRow(sets)
                        }
                    }
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
                }
                .padding(.horizontal, 18).padding(.bottom, 32)
                .frame(maxWidth: 520).frame(maxWidth: .infinity)
            }
            .background(Color.rvBackground)
            .navigationTitle("DJ").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    private func partyRow(_ sets: [DjSet]) -> some View {
        let event = sets[0].event
        let times = sets.map { $0.time + ($0.b2bWith.map { " b2b \($0)" } ?? "") }.joined(separator: ", ")
        let line = "\(Self.badge.string(from: event.date)) · \(sets.count == 1 ? "Set" : "Sets") \(times)"
        return Button { onOpenEvent(event) } label: {
            HStack(spacing: 12) {
                PartyPoster(imageName: event.imageName).frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(event.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.rvText).lineLimit(1)
                        if sets.contains(where: \.isHeadline) {
                            Text("Headline").font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color.rvRed)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Color.rvRed.opacity(0.15), in: Capsule())
                        }
                    }
                    Text(line).font(.system(size: 13)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
                    Text("\(event.venue), \(event.city)").font(.system(size: 13))
                        .foregroundStyle(Color.rvTextMuted.opacity(0.7)).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Color.rvTextMuted)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the party")
    }
}
