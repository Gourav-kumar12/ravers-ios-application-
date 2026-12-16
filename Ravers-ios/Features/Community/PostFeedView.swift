//
//  PostFeedView.swift
//  Raverse-ios
//
//  Buzz Feed and Lost & Found: city-wide posts, newest first, updating live.
//

import SwiftUI

struct PostFeedView: View {
    enum Mode { case buzz, lostFound }
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @AppStorage("party.city") private var savedCity = ""
    @State private var posts = CommunityList<CommunityPost>()
    @State private var live = CommunityLive()
    @State private var composing = false
    @State private var showCityPicker = false
    @State private var lostFilter: String = "all"

    private var city: String? { savedCity.isEmpty ? nil : savedCity }
    private var kind: String { mode == .buzz ? "buzz" : "lostfound" }
    private var shown: [CommunityPost] {
        guard mode == .lostFound, lostFilter != "all" else { return posts.items }
        return posts.items.filter { $0.kind == lostFilter }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: RvSpace.m) {
                CommunityHeader(mode == .buzz ? "Buzz Feed" : "Lost & Found", city: city ?? "All cities",
                                onCity: { showCityPicker = true }, onBack: { dismiss() }) {
                    CircleIconButton("square.and.pencil", label: "Write a post") { composing = true }
                }
                if mode == .buzz {
                    CommunityBanner(eyebrow: "Buzz feed", title: "What's the\nbuzz tonight?",
                                    message: "Line updates, set times, afterparty tips. Keep it real for ravers in your city.",
                                    symbol: "bolt.fill", image: "party-1")
                } else {
                    CommunityBanner(eyebrow: "Lost & found", title: "Lost it?\nSomeone found it.",
                                    message: "Post what you lost or found at a party. Meet in public to hand things back.",
                                    symbol: "magnifyingglass", image: "party-3")
                    HStack(spacing: RvSpace.s) {
                        CommunityPill(title: "All", selected: lostFilter == "all") { lostFilter = "all" }
                        CommunityPill(title: "Lost", symbol: "questionmark.circle", selected: lostFilter == "lost") { lostFilter = "lost" }
                        CommunityPill(title: "Found", symbol: "hand.raised", selected: lostFilter == "found") { lostFilter = "found" }
                    }
                }
                CommunityListState(loaded: posts.loaded, isEmpty: shown.isEmpty, error: posts.error,
                                   emptySymbol: mode == .buzz ? "bolt" : "magnifyingglass",
                                   emptyTitle: mode == .buzz ? "Quiet so far" : "Nothing posted",
                                   emptyMessage: mode == .buzz ? "Be the first to post in \(city ?? "your city")."
                                                               : "Lost something at a party? Post it here.",
                                   actionTitle: "Write a post", onAction: { composing = true },
                                   onRetry: { Task { await reload() } })
                ForEach(shown) { post in
                    PostCard(post: post, onLike: { PostActions.like(post, in: posts) },
                             onDelete: { PostActions.delete(post, in: posts) },
                             onReport: { PostActions.report(post.author, in: posts) })
                }
            }
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xxxl)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await reload() }
        .task(id: savedCity) {
            await reload()
            live.start(kind, tables: [.init(name: "community_posts")]) { await reload() }
        }
        .onDisappear { live.stop() }
        .sheet(isPresented: $composing) {
            PostComposer(kind: mode == .buzz ? .buzz : .lost, city: city, allowsLostFound: mode == .lostFound) {
                Task { await reload() }
            }
        }
        .fullScreenCover(isPresented: $showCityPicker) {
            CityPickerView(current: city, partyCounts: [:]) { picked in savedCity = picked ?? "" }
        }
    }

    private func reload() async {
        await posts.load { try await CommunityService.feed(kind: kind, city: city) }
    }
}
