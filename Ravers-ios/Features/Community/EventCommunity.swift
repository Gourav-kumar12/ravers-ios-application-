//
//  EventCommunity.swift
//  Raverse-ios
//
//  The party page's community parts: Interested / Going with live counts, directions, and below the
//  details a community block — "Going with friends? Make a group", rides and spare tickets for this party,
//  and the community discussion with its category chips.
//

import SwiftUI
import Supabase
import UIKit

@MainActor
@Observable
final class EventSocialStore {
    let partyID: String
    private(set) var social = PartySocial.empty
    private(set) var posts: [CommunityPost] = []
    private(set) var postsLoaded = false
    private(set) var postsError: String?
    var category: PostCategory = .all
    private(set) var interestError: String?
    private let live = CommunityLive()

    /// Hosted raves from Edit Profile aren't in `parties`, so they have no community.
    var isAvailable: Bool { !partyID.hasPrefix("hosted-rave-") }

    init(partyID: String) { self.partyID = partyID }

    func start() async {
        guard isAvailable else { return }
        await refresh()
        live.start("event-\(partyID)", tables: [
            .init(name: "party_social_counts", filter: .eq("party_id", value: partyID)),
            .init(name: "community_posts", filter: .eq("party_id", value: partyID)),
            .init(name: "community_rides", filter: .eq("party_id", value: partyID)),
            .init(name: "community_ticket_listings", filter: .eq("party_id", value: partyID)),
            .init(name: "community_groups", filter: .eq("party_id", value: partyID)),
        ]) { [weak self] in await self?.refresh() }
    }

    func stop() { live.stop() }

    func refresh() async {
        async let s = try? CommunityService.social(partyID)
        async let p: Void = loadPosts()
        if let fresh = await s { social = fresh }
        await p
    }

    func loadPosts() async {
        do {
            posts = try await CommunityService.feed(kind: "discussion", party: partyID, category: category)
            postsError = nil
        } catch {
            postsError = CommunityError.describe(error)
        }
        postsLoaded = true
    }

    /// Tapping the current status clears it; tapping the other switches.
    func setInterest(_ status: String) {
        let previous = social
        let next: String? = social.myStatus == status ? nil : status
        var s = social
        if previous.myStatus == "interested" { s.interested -= 1 }
        if previous.myStatus == "going" { s.going -= 1 }
        if next == "interested" { s.interested += 1 }
        if next == "going" { s.going += 1 }
        s.myStatus = next
        social = s
        interestError = nil
        UISelectionFeedbackGenerator().selectionChanged()
        Task {
            do { try await CommunityService.setInterest(partyID, next) }
            catch {
                social = previous
                interestError = CommunityError.describe(error)
            }
        }
    }

    func like(_ post: CommunityPost) {
        if let i = posts.firstIndex(where: { $0.id == post.id }) {
            posts[i].liked.toggle()
            posts[i].likes += posts[i].liked ? 1 : -1
        }
        Task { _ = try? await CommunityService.toggleLike(post.id) }
    }

    func delete(_ post: CommunityPost) {
        posts.removeAll { $0.id == post.id }
        Task { try? await CommunityService.deletePost(post.id) }
    }

    func report(_ person: CommunityPerson) {
        posts.removeAll { $0.author.id == person.id }
        Task { try? await CommunityService.report(person.id, reason: "inappropriate") }
    }
}

// MARK: - Status badge

/// "HAPPENING TODAY" / "TOMORROW" / "THIS WEEK" over the poster.
struct EventWhenBadge: View {
    let date: Date
    var body: some View {
        if let text {
            Label(text, systemImage: "bolt.fill")
                .rvStyle(RvType.monoS).foregroundStyle(Rv.success)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(.black.opacity(0.7)))
        }
    }
    private var text: String? {
        let cal = Calendar.current
        if date < .now && date.addingTimeInterval(10 * 3600) > .now { return "HAPPENING NOW" }
        if cal.isDateInToday(date) { return "HAPPENING TODAY" }
        if cal.isDateInTomorrow(date) { return "TOMORROW" }
        if date > .now, date.timeIntervalSinceNow < 7 * 86_400 { return "THIS WEEK" }
        return nil
    }
}

// MARK: - Interest + directions

struct EventInterestRow: View {
    let store: EventSocialStore
    let event: Event

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack(spacing: RvSpace.s) {
                Image(systemName: "person.2.fill").foregroundStyle(Color(hex: 0x8F7CFF))
                Text("\(store.social.going) going").foregroundStyle(Rv.text)
                Text("·").foregroundStyle(Rv.textDim)
                Text("\(store.social.interested) interested").foregroundStyle(Rv.textMuted)
                Spacer(minLength: 0)
            }
            .rvStyle(RvType.titleS).monospacedDigit()
            .accessibilityElement(children: .combine)
            HStack(spacing: RvSpace.s) {
                interestButton("interested", title: "Interested", on: "star.fill", off: "star")
                interestButton("going", title: "Going", on: "checkmark.circle.fill", off: "plus.circle")
            }
            if let e = store.interestError {
                Text(e).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
            } else if store.social.myStatus == nil {
                Text("Tap to get updates and let your crew know.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            }
        }
    }

    private func interestButton(_ status: String, title: String, on: String, off: String) -> some View {
        let selected = store.social.myStatus == status
        return Button { store.setInterest(status) } label: {
            HStack(spacing: RvSpace.s) {
                Image(systemName: selected ? on : off)
                Text(title).rvStyle(RvType.button)
            }
            .foregroundStyle(selected ? Rv.onRed : (status == "going" ? Rv.redText : Rv.text))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(selected ? AnyShapeStyle(Rv.redCTA) : AnyShapeStyle(status == "going" ? Rv.redTint : Color.clear)))
            .overlay(Capsule().stroke(selected ? Color.clear : (status == "going" ? Rv.red.opacity(0.7) : Rv.border)))
            .contentShape(Capsule())
        }
        .buttonStyle(RvPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Tap again to undo" : "")
    }
}

struct DirectionsButton: View {
    let event: Event
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button {
            let q = "\(event.venue), \(event.city)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let url = URL(string: "https://maps.apple.com/?daddr=\(q)&dirflg=d") { openURL(url) }
        } label: {
            Label("Directions", systemImage: "location.fill")
                .rvStyle(RvType.label).foregroundStyle(Rv.redText)
                .padding(.horizontal, 12).frame(minHeight: 36)
                .overlay(Capsule().stroke(Rv.red.opacity(0.6)))
                .contentShape(Capsule())
        }
        .buttonStyle(RvPressStyle())
        .accessibilityLabel("Directions to \(event.venue)")
    }
}

// MARK: - Community block

struct EventCommunitySection: View {
    let store: EventSocialStore
    let event: Event
    let open: (CommunityRoute) -> Void
    @State private var composing = false

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.l) {
            SectionHeader("Community")
            friendsCard
            HStack(spacing: RvSpace.s) {
                quickLink("Carpools", symbol: "car.fill", count: store.social.rides) { open(.carpools(party: event.id)) }
                quickLink("Tickets", symbol: "ticket.fill", count: store.social.listings) { open(.tickets(party: event.id)) }
                quickLink("Travel", symbol: "airplane", count: nil) { open(.travel(party: event.id)) }
            }
            discussion
        }
        .sheet(isPresented: $composing) {
            PostComposer(kind: .discussion, partyID: event.id, city: event.city,
                         categories: PostCategory.allCases.filter { $0 != .all }) {
                Task { await store.loadPosts() }
            }
        }
    }

    private var friendsCard: some View {
        Button { open(.crews(party: event.id)) } label: {
            HStack(spacing: RvSpace.m) {
                Image(systemName: "person.3.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(.black)
                    .frame(width: 56, height: 56).background(Circle().fill(Rv.text))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: RvSpace.s) {
                        Text("Going with friends?").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                        if store.social.crews > 0 {
                            Text("\(store.social.crews) OPEN").rvStyle(RvType.monoS).foregroundStyle(Color(hex: 0x8F7CFF))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(hex: 0x8F7CFF)))
                        }
                    }
                    Text("Make a group for this party. Message and find each other at the venue when the network drops.")
                        .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Rv.textDim)
            }
            .padding(RvSpace.l)
            .background(RoundedRectangle(cornerRadius: RvRadius.l).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.l).stroke(Rv.border))
            .contentShape(RoundedRectangle(cornerRadius: RvRadius.l))
        }
        .buttonStyle(RvPressStyle())
    }

    private func quickLink(_ title: String, symbol: String, count: Int?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(Rv.red)
                Text(title).rvStyle(RvType.label).foregroundStyle(Rv.text)
                if let count { Text(count == 0 ? "None yet" : "\(count) open").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim) }
                else { Text("Plan a trip").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim) }
            }
            .frame(maxWidth: .infinity, minHeight: 92)
            .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            .contentShape(RoundedRectangle(cornerRadius: RvRadius.m))
        }
        .buttonStyle(RvPressStyle())
        .accessibilityElement(children: .combine)
    }

    private var discussion: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack {
                Text("Community discussion").rvStyle(RvType.titleL).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
                Spacer(minLength: RvSpace.s)
                Button { composing = true } label: {
                    Label("Comment", systemImage: "plus.circle.fill").rvStyle(RvType.button).foregroundStyle(Rv.onRed)
                        .padding(.horizontal, 14).frame(minHeight: 40)
                        .background(Capsule().fill(Rv.redCTA))
                }
                .buttonStyle(RvPressStyle())
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: RvSpace.s) {
                    ForEach(PostCategory.allCases) { c in
                        CommunityPill(title: c.label, selected: store.category == c) {
                            store.category = c
                            Task { await store.loadPosts() }
                        }
                    }
                }
            }
            if !store.postsLoaded {
                RvLoader().frame(maxWidth: .infinity).padding(.vertical, RvSpace.l)
            } else if let error = store.postsError, store.posts.isEmpty {
                RvErrorState(message: error, title: "Couldn't load") { Task { await store.loadPosts() } }
            } else if store.posts.isEmpty {
                RvEmptyState(symbol: "bubble.left.and.bubble.right", title: "Start the conversation",
                             message: "Ask about entry, parking or the lineup. \(store.social.going) going so far.",
                             actionTitle: "Comment", onAction: { composing = true })
            } else {
                ForEach(store.posts) { post in
                    PostCard(post: post, onLike: { store.like(post) }, onDelete: { store.delete(post) },
                             onReport: { store.report(post.author) })
                }
            }
        }
    }
}
