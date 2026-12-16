//
//  ArtistProfileView.swift
//  Raverse-ios
//
//  An artist's page: full-bleed photo, sound and home city, Notify Me (day-before reminders) and
//  Instagram, About, their upcoming parties, then their music (Spotify and SoundCloud players).
//
import SwiftUI
import UIKit
import WebKit

struct ArtistProfileView: View {
    let dj: Dj

    @Environment(\.openURL) private var openURL
    @State private var openEvent: Event?
    @State private var notificationsBlocked = false
    @State private var toggling = false
    private var follows: ArtistFollows { ArtistFollows.shared }
    private var info: ArtistInfo { ArtistCatalog.info(for: dj) }

    private static let month: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM"; return f }()
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d"; return f }()
    private static let full: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE, d MMM yyyy"; return f }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 18) {
                    chips
                    actions
                    about
                    upcoming
                    music
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 40)
                .frame(maxWidth: 620).frame(maxWidth: .infinity)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Color.rvBackground.ignoresSafeArea())
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openEvent) { EventDetailView(event: $0) }
    }

    // MARK: - Header

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            ArtistPhoto(dj: dj, monogram: 140)
                .frame(height: 470).frame(maxWidth: .infinity)
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .rvBackground, location: 1)],
                           startPoint: .top, endPoint: .bottom)
            Text(dj.name.uppercased())
                .font(.brand(size: 44, weight: .black))
                .foregroundStyle(Color.rvText)
                .lineLimit(2).minimumScaleFactor(0.6)
                .padding(.horizontal, 18).padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(height: 470)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                chip(info.sound, symbol: "music.note")
                chip(info.origin, symbol: "mappin")
                if dj.headlines { chip("Headliner", symbol: "star.fill") }
            }
        }
        .scrollClipDisabled()
    }

    private func chip(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.brand(size: 15, weight: .semibold))
            .foregroundStyle(Color.rvText)
            .padding(.horizontal, 16).frame(minHeight: 44)
            .overlay(Capsule().strokeBorder(Color.rvTextDim.opacity(0.6)))
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                let following = follows.isFollowing(dj)
                Button {
                    guard !toggling else { return }
                    toggling = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Task {
                        let ok = await follows.toggle(dj)
                        notificationsBlocked = !ok
                        toggling = false
                    }
                } label: {
                    Label(following ? "Notifying you" : "Notify Me", systemImage: following ? "bell.fill" : "bell")
                        .font(.brand(size: 18, weight: .bold))
                        .foregroundStyle(following ? Color.rvText : .white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(following ? AnyShapeStyle(Color.rvSurface)
                                  : AnyShapeStyle(LinearGradient(colors: [Color(red: 1, green: 0.2, blue: 0.33), .rvRed],
                                                                 startPoint: .top, endPoint: .bottom))))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(following ? Color.rvRed.opacity(0.6) : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityHint(following ? "Stops reminders for \(dj.name)'s parties"
                                   : "Reminds you the day before each of \(dj.name)'s parties")

                if let instagram = info.instagramURL {
                    Button { openURL(instagram) } label: {
                        InstagramGlyph()
                            .frame(width: 56, height: 56)
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.rvTextDim.opacity(0.6)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(dj.name) on Instagram")
                }
            }
            if notificationsBlocked {
                Text("Notifications are off for RAVERS.IN. Turn them on in Settings to get reminders.")
                    .font(.brand(size: 13)).foregroundStyle(Color.rvWarning)
            } else if follows.isFollowing(dj) {
                Text("We'll remind you the day before each \(dj.name) night.")
                    .font(.brand(size: 13)).foregroundStyle(Color.rvTextDim)
            }
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ABOUT").font(.brand(size: 13, weight: .bold)).tracking(1.5).foregroundStyle(Color.rvTextDim)
            Text(info.bio).font(.brand(size: 16)).foregroundStyle(Color.rvTextMuted).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.rvBorder))
        .padding(.top, 6)
    }

    // MARK: - Upcoming events

    private var upcoming: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Upcoming Events", symbol: "calendar", tint: .rvRed, count: dj.parties.count)
            if dj.parties.isEmpty {
                emptyCard("No dates announced yet. Tap Notify Me to hear first.")
            } else {
                ForEach(Array(dj.parties.enumerated()), id: \.offset) { _, sets in eventRow(sets) }
            }
        }
        .padding(.top, 14)
    }

    private func eventRow(_ sets: [DjSet]) -> some View {
        let event = sets[0].event
        let headline = sets.contains(where: \.isHeadline)
        let setLine = sets.map { $0.time + ($0.b2bWith.map { " b2b \($0)" } ?? "") }.joined(separator: ", ")
        return Button { openEvent = event } label: {
            HStack(spacing: 16) {
                VStack(spacing: 0) {
                    Text(Self.day.string(from: event.date))
                        .font(.brand(size: 30, weight: .black)).foregroundStyle(Color.rvRed)
                    Text(Self.month.string(from: event.date).uppercased())
                        .font(.brand(size: 13, weight: .semibold)).foregroundStyle(Color.rvTextMuted)
                    if headline {
                        Text("HEADLINE").font(.brand(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.rvRedText)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.rvRed.opacity(0.15), in: Capsule())
                            .padding(.top, 6)
                            .fixedSize()
                    }
                }
                .frame(width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.name).font(.brand(size: 17, weight: .bold)).foregroundStyle(Color.rvText).lineLimit(1)
                    Text("\(event.venue) · \(event.city)").font(.brand(size: 14)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
                    Text("\(Self.full.string(from: event.date)) · Set \(setLine)")
                        .font(.brand(size: 13)).foregroundStyle(Color.rvTextDim).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").foregroundStyle(Color.rvTextMuted)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.rvBorder))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the party")
    }

    // MARK: - Music

    @ViewBuilder private var music: some View {
        if let spotify = info.spotifyEmbedURL {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Listen on Spotify", symbol: "music.note", tint: Color(red: 0.11, green: 0.84, blue: 0.38))
                MusicEmbed(url: spotify)
                    .frame(height: 352)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(.top, 14)
        }
        let sets = info.soundcloud.compactMap(URL.init(string:))
        if !sets.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("SoundCloud Sets", symbol: "waveform", tint: Color(red: 1, green: 0.33, blue: 0), count: sets.count)
                ForEach(sets, id: \.self) { set in
                    VStack(alignment: .trailing, spacing: 6) {
                        MusicEmbed(url: soundcloudEmbed(set))
                            .frame(height: 166)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Button { openURL(set) } label: {
                            Label("SoundCloud", systemImage: "arrow.up.right.square")
                                .labelStyle(TrailingIconLabel())
                                .font(.brand(size: 14)).foregroundStyle(Color.rvTextDim)
                                .frame(minHeight: 44)
                        }
                        .accessibilityLabel("Open this set in SoundCloud")
                    }
                }
            }
            .padding(.top, 14)
        }
        if info.spotifyEmbedURL == nil && sets.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Music", symbol: "headphones", tint: .rvRed)
                emptyCard("\(dj.name) hasn't shared any mixes yet.")
            }
            .padding(.top, 14)
        }
    }

    private func soundcloudEmbed(_ track: URL) -> URL {
        var parts = URLComponents(string: "https://w.soundcloud.com/player/")!
        parts.queryItems = [
            URLQueryItem(name: "url", value: track.absoluteString),
            URLQueryItem(name: "color", value: "#ff5500"),
            URLQueryItem(name: "auto_play", value: "false"),
            URLQueryItem(name: "show_comments", value: "false"),
            URLQueryItem(name: "visual", value: "false"),
        ]
        return parts.url ?? track
    }

    // MARK: - Bits

    private func sectionTitle(_ title: String, symbol: String, tint: Color, count: Int? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.brand(size: 18, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(.brand(size: 22, weight: .bold)).foregroundStyle(Color.rvText)
            Spacer()
            if let count {
                Text("\(count)").font(.brand(size: 15, weight: .bold)).foregroundStyle(Color.rvRedText)
                    .frame(minWidth: 36, minHeight: 30)
                    .background(Capsule().fill(Color.rvRed.opacity(0.16)))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func emptyCard(_ text: String) -> some View {
        Text(text).font(.brand(size: 15)).foregroundStyle(Color.rvTextMuted)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.rvBorder))
    }
}

private struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon }
    }
}

/// A simple camera glyph for the Instagram button.
private struct InstagramGlyph: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(lineWidth: 2.2).frame(width: 24, height: 24)
            Circle().stroke(lineWidth: 2.2).frame(width: 10, height: 10)
            Circle().frame(width: 3.5, height: 3.5).offset(x: 6.5, y: -6.5)
        }
        .foregroundStyle(Color.rvText)
    }
}

// MARK: - Web player

/// A Spotify or SoundCloud embed. Links inside it open in their app or Safari, not in the player.
struct MusicEmbed: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = UIColor(Color.rvSurface)
        view.scrollView.isScrollEnabled = false
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        if view.url == nil { view.load(URLRequest(url: url)) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url {
                await UIApplication.shared.open(url)
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { UIApplication.shared.open(url) }
            return nil
        }
    }
}
