//
//  ArtistViews.swift
//  Raverse-ios
//
//  The artist pieces of the Party screen: Artist of the week, Trending DJs, the See All grid and the
//  artist photo (a real photo when one is added, otherwise a placeholder).
//
import SwiftUI
import UIKit

// MARK: - Photo

/// The artist's photo: an https URL or an asset ("dj-<name>") when added, else a tinted party photo
/// with their initials.
struct ArtistPhoto: View {
    let dj: Dj
    /// Size of the initials on the placeholder; nil hides them.
    var monogram: CGFloat? = nil

    private static let backdrops = ["party-1", "party-2", "party-3"]

    var body: some View {
        let info = ArtistCatalog.info(for: dj)
        let source = info.photo ?? ArtistCatalog.assetName(for: dj)
        Color.clear
            .overlay {
                if source.hasPrefix("http"), let url = URL(string: source) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { placeholder }
                    }
                } else if UIImage(named: source) != nil {
                    Image(source).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        let index = dj.id.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.backdrops.count
        return ZStack {
            Image(Self.backdrops[index]).resizable().scaledToFill().saturation(0).opacity(0.55)
            LinearGradient(colors: [Color.rvRed.opacity(0.45), .black.opacity(0.85)],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
            if let monogram {
                Text(dj.initials)
                    .font(.brand(size: monogram, weight: .black))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .rvRed.opacity(0.7), radius: monogram * 0.25)
            }
        }
    }
}

// MARK: - Artist of the week

struct ArtistOfWeekCard: View {
    let dj: Dj
    let action: () -> Void

    private var info: ArtistInfo { ArtistCatalog.info(for: dj) }
    private var bookingOpen: Bool { dj.parties.contains { !$0[0].event.passes.isEmpty } }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                ArtistPhoto(dj: dj, monogram: 96)
                    .frame(height: 250).frame(maxWidth: .infinity)
                LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.92), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 6) {
                    Text("ARTIST OF THE WEEK")
                        .font(.brand(size: 10, weight: .semibold)).tracking(1.5)
                        .foregroundStyle(Color.rvTextMuted)
                    Text(dj.name.uppercased())
                        .font(.brand(size: 25, weight: .black)).foregroundStyle(Color.rvText)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("\(info.sound)  •  \(info.origin)")
                        .font(.brand(size: 14)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
                    HStack(alignment: .center) {
                        if bookingOpen {
                            HStack(spacing: 6) {
                                Circle().fill(Color.rvRed).frame(width: 4, height: 4)
                                Text("BOOKING OPEN").font(.brand(size: 11, weight: .bold)).tracking(0.5)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .foregroundStyle(Color.rvText)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(.black.opacity(0.5)))
                            .overlay(Capsule().strokeBorder(Color.rvBorder))
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 6) {
                            Text("View Tour Dates").font(.brand(size: 12, weight: .bold))
                                .lineLimit(1).fixedSize()
                            Image(systemName: "arrow.right").font(.brand(size: 10, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(minHeight: 30)
                        .background(Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.16, blue: 0.24), .rvRedDeep],
                                                                  startPoint: .leading, endPoint: .trailing)))
                        .shadow(color: .rvRed.opacity(0.5), radius: 8)
                    }
                    .padding(.top, 6)
                }
                .padding(18)
            }
            .overlay(alignment: .topLeading) {
                if info.isNew {
                    Text("NEW").font(.brand(size: 12, weight: .black)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.rvRed))
                        .shadow(color: .rvRed.opacity(0.6), radius: 6)
                        .padding(16)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.rvBorder))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Artist of the week, \(dj.name), \(info.sound)\(bookingOpen ? ", booking open" : "")")
        .accessibilityHint("Opens their profile and tour dates")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Trending DJs

/// A round artist photo with the red ring.
struct ArtistCircle: View {
    let dj: Dj
    let size: CGFloat

    var body: some View {
        ArtistPhoto(dj: dj, monogram: size * 0.3)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .padding(4)
            .overlay(Circle().strokeBorder(LinearGradient(colors: [.rvRed, .rvRedDeep], startPoint: .top, endPoint: .bottom),
                                           lineWidth: 2.5))
            .shadow(color: .rvRed.opacity(dj.headlines ? 0.55 : 0.25), radius: size * 0.14)
    }
}

struct TrendingDjRow: View {
    let djs: [Dj]
    let onOpen: (Dj) -> Void
    let onSeeAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("TRENDING DJs").font(.brand(size: 14, weight: .semibold)).tracking(1.5)
                    .foregroundStyle(Color.rvTextMuted).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("See All", action: onSeeAll)
                    .font(.brand(size: 15, weight: .semibold)).foregroundStyle(Color.rvRedText)
                    .frame(minHeight: 44)
                    .accessibilityLabel("See all artists")
            }
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(djs) { dj in
                        Button { onOpen(dj) } label: {
                            VStack(spacing: 8) {
                                ArtistCircle(dj: dj, size: 78)
                                Text(dj.name.uppercased()).font(.brand(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.rvText).lineLimit(1)
                                Text(ArtistCatalog.info(for: dj).sound).font(.brand(size: 11))
                                    .foregroundStyle(Color.rvTextDim).lineLimit(1)
                            }
                            .frame(width: 96)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(dj.name), \(ArtistCatalog.info(for: dj).sound)")
                        .accessibilityHint("Opens their profile")
                        .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 4)
            }
        }
        .padding(.top, 8).padding(.bottom, 4)
    }
}

// MARK: - See All

struct AllArtistsView: View {
    let djs: [Dj]
    @State private var open: Dj?

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d MMM"
        return f
    }()

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                ForEach(djs) { dj in
                    Button { open = dj } label: { tile(dj) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens their profile")
                }
            }
            .padding(18)
            .frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .background(Color.rvBackground.ignoresSafeArea())
        .navigationTitle("DJs & Artists")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $open) { ArtistProfileView(dj: $0) }
    }

    private func tile(_ dj: Dj) -> some View {
        let info = ArtistCatalog.info(for: dj)
        return VStack(alignment: .leading, spacing: 4) {
            ArtistPhoto(dj: dj, monogram: 44)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.rvBorder))
                .padding(.bottom, 6)
            Text(dj.name.uppercased()).font(.brand(size: 15, weight: .bold)).foregroundStyle(Color.rvText).lineLimit(1)
            Text(info.sound).font(.brand(size: 13)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
            if let next = dj.parties.first?.first?.event {
                Text("Next: \(Self.day.string(from: next.date)) · \(next.city)")
                    .font(.brand(size: 12, weight: .semibold)).foregroundStyle(Color.rvRedText).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Previews

#if DEBUG
enum ArtistPreviewData {
    static let events: [Event] = [
        Event(id: "e1", name: "VOID FREQUENCY", venue: "Warehouse 7, Peenya Industrial Area", city: "Bengaluru",
              distanceKm: nil, date: .now.addingTimeInterval(86400 * 3), genres: ["Techno"], fromPrice: 799,
              imageName: "party-1", passes: [Pass(id: "p1", name: "Phase 1", detail: nil, price: 799, remaining: 20)],
              lineup: [LineupSlot(time: "21:00", artist: "NULLPOINT"),
                       LineupSlot(time: "03:00", artist: "ARKA b2b NULLPOINT", isHeadline: true)]),
        Event(id: "e2", name: "BASSMENT 004", venue: "The Bunker, Lower Parel", city: "Mumbai",
              distanceKm: nil, date: .now.addingTimeInterval(86400 * 9), genres: ["Drum & Bass"], fromPrice: 899,
              imageName: "party-3", passes: [Pass(id: "p2", name: "Entry", detail: nil, price: 899, remaining: nil)],
              lineup: [LineupSlot(time: "23:00", artist: "SUBTXT", isHeadline: true),
                       LineupSlot(time: "01:00", artist: "Kaali Hertz"),
                       LineupSlot(time: "02:30", artist: "Tremor Kaur")]),
    ]
    static var djs: [Dj] { Dj.from(events) }
}

#Preview("Party artist sections") {
    ScrollView {
        ArtistOfWeekCard(dj: ArtistPreviewData.djs.first { $0.id == "nullpoint" }!) {}
            .padding(18)
        TrendingDjRow(djs: ArtistPreviewData.djs, onOpen: { _ in }, onSeeAll: {})
    }
    .background(Color.rvBackground)
}

#Preview("Artist profile") {
    NavigationStack {
        ArtistProfileView(dj: ArtistPreviewData.djs.first { $0.id == "nullpoint" }!)
    }
}
#endif
