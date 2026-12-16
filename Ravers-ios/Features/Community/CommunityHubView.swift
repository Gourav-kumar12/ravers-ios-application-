//
//  CommunityHubView.swift
//  Raverse-ios
//
//  The Community hub, opened from the top-right of Partner: a rotating hero, the feature grid (Live Connect,
//  Extra Tickets, Buzz Feed, Carpools, Find My Crew, Travel Together, Lost & Found, Leaderboard, Recommend),
//  your groups with their latest message, and a share card. Everything below the hero is live data.
//

import SwiftUI

enum CommunityRoute: Hashable {
    case tickets(party: String? = nil)
    case buzz
    case carpools(party: String? = nil)
    case travel(party: String? = nil)
    case crews(party: String? = nil)
    case lostFound
    case leaderboard
    case group(String)
}

struct CommunityHubView: View {
    /// Live Connect goes back to Partner's swipe deck.
    var onLiveConnect: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("party.city") private var savedCity = ""
    @State private var showCityPicker = false
    @State private var groups = CommunityList<MyGroup>()
    @State private var live = CommunityLive()
    @State private var slide = 0
    @State private var paused = false
    /// The open feature. State-driven pushes only: mixing NavigationLink(value:) with a view pushed by
    /// NavigationLink { } made SwiftUI slide the new screen under the hub.
    @State private var route: CommunityRoute?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var city: String? { savedCity.isEmpty ? nil : savedCity }

    private struct Slide { let eyebrow: String; let title: String; let message: String; let image: String }
    private let slides: [Slide] = [
        Slide(eyebrow: "Community hub", title: "Your space.\nYour people.", message: "Connect, share and experience the night together.", image: "party-2"),
        Slide(eyebrow: "Carpools", title: "Share rides.\nSplit the cost.", message: "Find ravers heading to the same party.", image: "party-1"),
        Slide(eyebrow: "Extra tickets", title: "Can't make it?\nPass it on.", message: "Sell or find spare tickets from the community.", image: "party-3"),
        Slide(eyebrow: "Find my crew", title: "Never rave\nalone.", message: "Start a group for a party or join an open one.", image: "bg-img"),
    ]


    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: RvSpace.xl) {
                CommunityHeader("Community", city: city ?? "All cities", onCity: { showCityPicker = true }, onBack: { dismiss() })
                hero
                VStack(alignment: .leading, spacing: RvSpace.m) {
                    Text("Community features").rvStyle(RvType.titleL).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: RvSpace.m), count: 3), spacing: RvSpace.m) {
                        ForEach(CommunityFeature.all) { f in
                            CommunityFeatureTile(feature: f, onRoute: { route = $0 },
                                                 onLiveConnect: { if let onLiveConnect { onLiveConnect() } else { dismiss() } })
                        }
                    }
                }
                myGroups
                shareCard
                footer
            }
            .padding(.horizontal, RvSpace.gutter).padding(.bottom, RvSpace.xxxl)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Rv.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $route) { CommunityDestination(route: $0) }
        .fullScreenCover(isPresented: $showCityPicker) {
            CityPickerView(current: city, partyCounts: [:]) { picked in savedCity = picked ?? "" }
        }
        .task {
            await groups.load { try await CommunityService.myGroups() }
            live.start("hub", tables: [.init(name: "community_groups"), .init(name: "community_group_messages")]) {
                await groups.load { try await CommunityService.myGroups() }
            }
        }
        .onDisappear { live.stop() }
        .task(id: paused) {
            guard !paused, !reduced else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                withAnimation(.easeInOut(duration: 0.5)) { slide = (slide + 1) % slides.count }
            }
        }
    }

    // MARK: Hero

    private var hero: some View {
        let s = slides[slide]
        return ZStack(alignment: .bottomLeading) {
            Color.clear.frame(height: 230).frame(maxWidth: .infinity)
                .overlay { Image(s.image).resizable().scaledToFill() }
                .clipped()
                .grayscale(1).overlay(Color.black.opacity(0.58))
                .id(s.image).transition(.opacity)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Text(s.eyebrow.uppercased()).rvStyle(RvType.eyebrow).tracking(3).foregroundStyle(Rv.redText)
                Text(s.title).rvStyle(RvType.displayL).foregroundStyle(Rv.text).fixedSize(horizontal: false, vertical: true)
                Text(s.message).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                HStack {
                    Spacer()
                    HStack(spacing: 5) {
                        ForEach(slides.indices, id: \.self) { i in
                            Capsule().fill(i == slide ? Rv.text : Rv.textDim.opacity(0.6))
                                .frame(width: i == slide ? 20 : 6, height: 6)
                        }
                    }
                    Spacer()
                    Button { paused.toggle() } label: {
                        Image(systemName: paused ? "play.fill" : "pause.fill").font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Rv.text).frame(width: 36, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(paused ? "Play slides" : "Pause slides")
                }
                .padding(.top, RvSpace.xs)
            }
            .padding(RvSpace.l)
        }
        .frame(height: 230)
        .clipShape(RoundedRectangle(cornerRadius: RvRadius.l, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.l, style: .continuous).stroke(Rv.hairline))
        .gesture(DragGesture(minimumDistance: 20).onEnded { v in
            withAnimation(.snappy) {
                slide = (slide + (v.translation.width < 0 ? 1 : slides.count - 1)) % slides.count
            }
        })
        .accessibilityElement(children: .combine)
    }

    // MARK: Groups

    @ViewBuilder private var myGroups: some View {
        if !groups.items.isEmpty {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                SectionHeader("Your groups")
                VStack(spacing: 0) {
                    ForEach(Array(groups.items.prefix(6).enumerated()), id: \.element.id) { i, g in
                        if i > 0 { RvDivider() }
                        Button { route = .group(g.id) } label: { GroupRow(group: g) }.buttonStyle(.plain)
                    }
                }
                .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface0))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            }
        }
    }

    private var shareCard: some View {
        RvCard(radius: RvRadius.l) {
            HStack(spacing: RvSpace.s) {
                Circle().fill(Rv.red).frame(width: 8, height: 8)
                Text("RAVERS.IN").rvStyle(RvType.eyebrow).tracking(3).foregroundStyle(Rv.redText)
            }
            Spacer().frame(height: RvSpace.m)
            Text("WE'RE GROWING. BE PART OF IT.").rvStyle(RvType.titleM).foregroundStyle(Rv.text)
            Text("Help build India's rave community.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            RvDivider().padding(.vertical, RvSpace.l)
            HStack(spacing: RvSpace.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Know someone who'd love this?").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                    Text("Share with your people.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
                Spacer(minLength: 0)
                ShareLink(item: URL(string: "https://ravers.in")!, message: Text("Find parties, crews and rides on RAVERS.IN")) {
                    Label("Share", systemImage: "square.and.arrow.up").rvStyle(RvType.button).foregroundStyle(.black)
                        .padding(.horizontal, RvSpace.l).frame(minHeight: 44)
                        .background(Capsule().fill(Rv.text))
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            Text("Find.\nConnect.\nRave.").font(.system(size: 54, weight: .black)).foregroundStyle(Rv.text.opacity(0.92))
                .lineSpacing(-6)
            HStack(spacing: 6) {
                Text("Crafted for the")
                Image(systemName: "heart.fill").foregroundStyle(Rv.red)
                Text("of techno.")
            }
            .rvStyle(RvType.body).foregroundStyle(Rv.textDim)
        }
        .padding(.top, RvSpace.xl)
        .accessibilityElement(children: .combine)
    }
}

/// One Community feature (shared by the hub and Partner's Community grid).
struct CommunityFeature: Identifiable {
    let id: String; let title: String; let symbol: String; let route: CommunityRoute?

    static let all: [CommunityFeature] = [
        CommunityFeature(id: "live", title: "Live Connect", symbol: "person.fill.badge.plus", route: nil),
        CommunityFeature(id: "tickets", title: "Extra Tickets", symbol: "ticket.fill", route: .tickets()),
        CommunityFeature(id: "buzz", title: "Buzz Feed", symbol: "bolt.square.fill", route: .buzz),
        CommunityFeature(id: "carpools", title: "Carpools", symbol: "car.fill", route: .carpools()),
        CommunityFeature(id: "crew", title: "Find My Crew", symbol: "person.3.fill", route: .crews()),
        CommunityFeature(id: "travel", title: "Travel Together", symbol: "airplane.departure", route: .travel()),
        CommunityFeature(id: "lost", title: "Lost & Found", symbol: "magnifyingglass.circle.fill", route: .lostFound),
        CommunityFeature(id: "board", title: "Leaderboard", symbol: "trophy.fill", route: .leaderboard),
        CommunityFeature(id: "share", title: "Recommend", symbol: "megaphone.fill", route: nil),
    ]
}

/// A square feature tile: icon over title.
struct CommunityTileLabel: View {
    let title: String
    let symbol: String
    var body: some View {
        VStack(spacing: RvSpace.m) {
            Image(systemName: symbol).font(.system(size: 30, weight: .semibold)).foregroundStyle(Rv.red)
                .frame(height: 36)
            Text(title).rvStyle(RvType.titleS).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 112)
        .padding(.horizontal, RvSpace.xs)
        .background(RoundedRectangle(cornerRadius: RvRadius.m, style: .continuous).fill(Rv.surface0))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m, style: .continuous).stroke(Rv.border))
        .contentShape(RoundedRectangle(cornerRadius: RvRadius.m))
    }
}

struct CommunityFeatureTile: View {
    let feature: CommunityFeature
    let onRoute: (CommunityRoute) -> Void
    let onLiveConnect: () -> Void

    var body: some View {
        let label = CommunityTileLabel(title: feature.title, symbol: feature.symbol)
        if let target = feature.route {
            Button { onRoute(target) } label: { label }
                .buttonStyle(RvPressStyle())
        } else if feature.id == "share" {
            ShareLink(item: URL(string: "https://ravers.in")!,
                      subject: Text("RAVERS.IN"),
                      message: Text("Find parties, crews and rides on RAVERS.IN")) { label }
                .buttonStyle(RvPressStyle())
        } else {
            Button(action: onLiveConnect) { label }
                .buttonStyle(RvPressStyle())
                .accessibilityHint("Opens the Partner deck")
        }
    }
}

struct GroupRow: View {
    let group: MyGroup
    var body: some View {
        HStack(spacing: RvSpace.m) {
            Image(systemName: group.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(Rv.red)
                .frame(width: 40, height: 40).background(Circle().fill(Rv.redTint))
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                Text(group.lastMessage ?? group.partyName ?? "\(group.members) members")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let at = group.lastMessageAt {
                Text(CommunityTime.ago(at)).rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
            }
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Rv.textDim)
        }
        .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Where each route goes (shared by the hub and the event page).
struct CommunityDestination: View {
    let route: CommunityRoute
    var body: some View {
        switch route {
        case .tickets(let party): ExtraTicketsView(partyID: party)
        case .buzz: PostFeedView(mode: .buzz)
        case .lostFound: PostFeedView(mode: .lostFound)
        case .carpools(let party): RidesView(kind: .carpool, partyID: party)
        case .travel(let party): RidesView(kind: .travel, partyID: party)
        case .crews(let party): CrewsView(partyID: party)
        case .leaderboard: LeaderboardView()
        case .group(let id): GroupChatView(groupID: id)
        }
    }
}
