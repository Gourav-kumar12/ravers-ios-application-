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
            .overlay(Image(systemName: "waveform").font(.brand(.largeTitle)).foregroundStyle(.white.opacity(0.4)))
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
                .frame(height: 220).frame(maxWidth: .infinity).clipped()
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
                    .font(.brand(size: 40, weight: .black))
                    .foregroundStyle(LinearGradient(colors: [.white, Color(red: 0.79, green: 0.78, blue: 0.75)],
                                                    startPoint: .top, endPoint: .bottom))
                    .accessibilityAddTraits(.isHeader)
                Text("FIND  •  BOOK  •  RAVE")
                    .font(.brand(size: 13, weight: .semibold)).tracking(4)
                    .foregroundStyle(Color.rvTextMuted)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 4)
        }
        .frame(height: 220)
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
                .font(.brand(size: 14, weight: .semibold))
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
                            Image(systemName: w.symbol).font(.brand(size: 20, weight: .semibold))
                                .foregroundStyle(on ? Color.rvRed : Color.rvText)
                            Text(w.lines)
                                .font(.brand(size: w == .weekend ? 14 : 16, weight: .heavy).width(.condensed))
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
    var social: PartyCardSocial? = nil
    let onSave: () -> Void

    private static let badge: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        return f
    }()

    /// Passes still on sale (no count from the server = on sale).
    private var available: [Pass] { event.passes.filter { ($0.remaining ?? 1) > 0 } }
    /// Only when every pass is known to have none left.
    private var soldOut: Bool { !event.passes.isEmpty && available.isEmpty }
    /// Seats left across all passes, when the server reported every pass.
    private var seatsLeft: Int? {
        let counts = event.passes.compactMap(\.remaining)
        guard !event.passes.isEmpty, counts.count == event.passes.count else { return nil }
        return counts.reduce(0, +)
    }
    private var pillText: String {
        if soldOut { return "Sold out" }
        if let low = available.map(\.price).min() { return low > 0 ? "Starts at ₹\(low.formatted())" : "Free entry" }
        return event.fromPrice > 0 ? "Starts at ₹\(event.fromPrice.formatted())" : "View party"
    }

    var body: some View {
        VStack(spacing: 0) {
            main.frame(height: 176)
            if let social { communityFooter(social) }
        }
        .background(LinearGradient(colors: [Color(red: 0.11, green: 0.106, blue: 0.125), Color(red: 0.055, green: 0.055, blue: 0.067)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24)
            .stroke(LinearGradient(colors: [.white.opacity(0.1), .rvRed.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .accessibilityElement(children: .combine)
    }

    /// "N going · Join the discussion (M)", like the reference cards; tapping the card opens the party page.
    private func communityFooter(_ social: PartyCardSocial) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "person.2.fill").foregroundStyle(Color.rvRed)
                Text("\(social.going) going").foregroundStyle(Color.rvTextMuted)
            }
            .font(.brand(size: 12, weight: .semibold))
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill").foregroundStyle(Color.rvRed)
                Text(social.discussion == 0 ? "Start the discussion" : "Join the discussion")
                    .foregroundStyle(Color.rvText).lineLimit(1)
                Text("\(social.discussion)")
                    .font(.brand(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.rvRed)
                Image(systemName: "chevron.right").font(.brand(size: 11, weight: .bold)).foregroundStyle(Color.rvTextMuted)
            }
            .font(.brand(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
        .transition(.opacity)
    }

    private var main: some View {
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
                        .font(.brand(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.rvTextMuted).lineLimit(1)
                        .padding(.trailing, 30)
                    Text(event.name.uppercased())
                        .font(.brand(size: 22, weight: .black)).foregroundStyle(Color.rvText)
                        .lineLimit(2).minimumScaleFactor(0.8)
                    Label(event.venue, systemImage: "mappin")
                        .font(.brand(size: 13)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
                    if !soldOut, let seatsLeft {
                        Text("\(seatsLeft.formatted()) LEFT")
                            .font(.brand(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(seatsLeft <= 20 ? Rv.warning : Color.rvTextMuted).lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        Text(pillText)
                            .font(.brand(size: 14, weight: .bold)).lineLimit(1)
                        if !soldOut { Image(systemName: "arrow.right").font(.brand(size: 13, weight: .bold)) }
                    }
                    .foregroundStyle(soldOut ? Color.rvTextMuted : .white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background {
                        if soldOut { Capsule().fill(Color.white.opacity(0.10)) }
                        else {
                            Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.16, blue: 0.24), .rvRedDeep],
                                                          startPoint: .leading, endPoint: .trailing))
                        }
                    }
                    .shadow(color: .rvRed.opacity(soldOut ? 0 : 0.5), radius: 8)
                    .padding(.top, 2)
                }
                .padding(.leading, 4).padding(.trailing, 12).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            }
            Button(action: onSave) {
                Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                    .font(.brand(size: 15, weight: .semibold))
                    .foregroundStyle(isSaved ? Color.rvRed : Color.rvText)
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(6)
            .accessibilityLabel(isSaved ? "Remove \(event.name) from saved" : "Save \(event.name)")
        }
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
