import SwiftUI

/// Partner, matching Android's "Find your crew" redesign: thin wide-tracked display type, dark glass,
/// red light streaks, a tall swipe deck and glass buttons. iOS keeps its Liquid Glass surfaces.
struct PartnerView: View {
    var goToProfile: () -> Void = {}
    @Environment(MatchStore.self) private var store
    @Environment(ProfileViewModel.self) private var profile
    @Environment(NearbyPartnerService.self) private var nearby
    @State private var openChat: RaverProfile?
    @State private var showCommunity = false
    @State private var communityRoute: CommunityRoute?
    @State private var showSquads = false
    @State private var communityExpanded = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.rvBackground.ignoresSafeArea()
                // Red bloom and a light streak behind the content.
                RadialGradient(colors: [Color.rvRed.opacity(0.28), .clear], center: .init(x: 0.85, y: 0.05),
                               startRadius: 0, endRadius: 420)
                    .ignoresSafeArea()
                LightStreak(from: .init(x: -0.1, y: 0.32), bend: .init(x: 0.55, y: 0.05), to: .init(x: 1.1, y: 0.22))
                    .ignoresSafeArea()
                    .accessibilityHidden(true)

                ScrollViewReader { scroller in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        hero
                        NearbyPartnerSection(onChat: { openChat = $0 })
                        banners
                        deck.id("deck")
                        Label {
                            Text("Real connections need two right swipes. Chat opens when you both match.".uppercased())
                                .font(.brand(size: 11, weight: .medium)).tracking(1.1)
                                .foregroundStyle(Color.rvTextMuted)
                        } icon: {
                            Image(systemName: "lock.fill").foregroundStyle(Color.rvTextMuted)
                        }
                        .padding(.top, 4)
                        SquadsEntryCard { showSquads = true }
                            .padding(.top, 6)
                        communityGrid(scroller)
                    }
                    .padding(.horizontal, 18).padding(.bottom, 28)
                    .frame(maxWidth: 520).frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.top, for: .sizeChanges)
                }
            }
            .foregroundStyle(Color.rvText)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $openChat) { ChatView(raver: $0) }
            .navigationDestination(item: $communityRoute) { CommunityDestination(route: $0) }
            .navigationDestination(isPresented: $showSquads) { SquadsHomeView() }
            .navigationDestination(isPresented: $showCommunity) {
                CommunityHubView(onLiveConnect: { showCommunity = false })
            }
            .fullScreenCover(item: Binding(get: { store.lastMatch }, set: { store.lastMatch = $0 })) { matched in
                MatchMomentView(raver: matched, me: profile.profile, unlock: store.chatUnlockDate(for: matched),
                                onMessage: { store.lastMatch = nil; openChat = matched },
                                onDismiss: { store.lastMatch = nil })
            }
            .refreshable { await store.load(); await store.syncNearby() }
            .onChange(of: profile.profile, initial: true) { _, me in nearby.updateCard(from: me) }
            .task {
                while !Task.isCancelled {
                    await store.load()
                    do { try await Task.sleep(for: .seconds(8)) } catch { break }
                }
            }
        }
    }

    // MARK: - Header and hero

    private var header: some View {
        HStack {
            Image("subscription-logo").resizable().scaledToFill()
                .frame(width: 140, height: 38).clipped()
                .accessibilityLabel("RAVERS.IN")
            Spacer()
            NavigationLink { MatchesInboxView() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.2.fill")
                    Text("\(store.matches.count)").font(.brand(size: 17, weight: .bold)).monospacedDigit()
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("View matches, \(store.matches.count)")
        }
        .padding(.top, 8)
    }

    /// Community features below the match deck: five tiles and "Show more", which opens the rest right here.
    private func communityGrid(_ scroller: ScrollViewProxy) -> some View {
        let all = CommunityFeature.all
        let shown = communityExpanded ? all : Array(all.prefix(5))
        return VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack {
                Text("Community").rvStyle(RvType.titleL).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showCommunity = true } label: {
                    HStack(spacing: 4) {
                        Text("Hub").rvStyle(RvType.label)
                        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(Rv.redText)
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .glassEffect(RvGlass.standard, in: Capsule())
                }
                .buttonStyle(RvGlassPressStyle())
                .accessibilityLabel("Open the Community hub with your groups")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: RvSpace.m), count: 3), spacing: RvSpace.m) {
                ForEach(shown) { f in
                    CommunityFeatureTile(feature: f, onRoute: { communityRoute = $0 },
                                         onLiveConnect: { withAnimation(.snappy) { scroller.scrollTo("deck", anchor: .top) } })
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
                Button {
                    withAnimation(.snappy(duration: 0.35)) { communityExpanded.toggle() }
                } label: {
                    CommunityTileLabel(title: communityExpanded ? "Show less" : "Show more",
                                       symbol: communityExpanded ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                }
                .buttonStyle(RvPressStyle())
                .accessibilityLabel(communityExpanded ? "Show fewer community features" : "Show all community features")
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FIND YOUR\nCREW")
                .font(.brand(size: 36, weight: .light)).tracking(4.3)
                .lineSpacing(2)
                .accessibilityAddTraits(.isHeader)
            Text("CONNECT  •  RAVE  •  REPEAT")
                .font(.brand(size: 12, weight: .medium)).tracking(3.4)
                .foregroundStyle(Color.rvTextMuted)
            LinearGradient(colors: [.rvRed, .rvRed.opacity(0)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 120, height: 2)
                .padding(.top, 2)
        }
    }

    // MARK: - Banners

    @ViewBuilder private var banners: some View {
        if !profile.isLoading && (profile.ghostMode || profile.profile?.displayName.isEmpty != false) {
            Button(action: goToProfile) {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark").font(.brand(size: 22))
                    Text("Complete your profile and turn off Ghost mode so other members can swipe on you.")
                        .font(.brand(size: 14)).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        Text("Update").font(.brand(size: 14, weight: .semibold))
                        Image(systemName: "arrow.up.right").font(.brand(size: 12, weight: .bold))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 64)
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 22))
            }
            .buttonStyle(.plain)
        }
        if let error = store.errorMessage {
            HStack {
                Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                Spacer()
                Button("Retry") { Task { await store.load() } }.font(.brand(.footnote).bold())
            }
        }
        if store.lastMatch == nil, let notice = store.notice {
            Text(notice).font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
        }
        if store.showingSamples {
            Label("Sample profiles until real ravers near you are discoverable.", systemImage: "sparkles")
                .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
        }
    }

    // MARK: - Deck

    @ViewBuilder private var deck: some View {
        if let raver = store.topCandidate {
            SwipeRaverCard(raver: raver, isBusy: store.isBusy,
                           onPass: { Task { await store.pass(raver) } },
                           onLike: { Task { await store.like(raver) } })
                .id(raver.id)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "waveform").font(.brand(size: 34)).foregroundStyle(Color.rvRed)
                Text("You're all caught up").font(.brand(size: 22, weight: .light)).tracking(1.5)
                Text("Scan again for ravers who just joined, or explore your matches.")
                    .font(.brand(size: 15)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center)
                Group {
                    Button(store.isLoading ? "Scanning…" : "Scan nearby ravers") { Task { await store.load() } }
                        .disabled(store.isLoading)
                        .font(.brand(size: 15, weight: .semibold))
                        .padding(.horizontal, 18).frame(minHeight: 44)
                        .glassEffect(.regular.interactive(), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, minHeight: 320)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28))
        }
        if store.isBusy { ProgressView().frame(maxWidth: .infinity).tint(.rvRed) }
    }
}

// MARK: - Light streak

/// A curved red light streak: a bright core with soft glow passes, from → bend → to (fractions of the box).
struct LightStreak: View {
    let from: UnitPoint
    let bend: UnitPoint
    let to: UnitPoint
    var strength: Double = 1

    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: size.width * from.x, y: size.height * from.y))
            p.addQuadCurve(to: CGPoint(x: size.width * to.x, y: size.height * to.y),
                           control: CGPoint(x: size.width * bend.x, y: size.height * bend.y))
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.clear, Color.rvRed.opacity(0.9 * strength),
                                  Color(red: 1, green: 0.42, blue: 0.47).opacity(strength),
                                  Color.rvRed.opacity(0.6 * strength), .clear]),
                startPoint: CGPoint(x: size.width * from.x, y: size.height * from.y),
                endPoint: CGPoint(x: size.width * to.x, y: size.height * to.y))
            for (w, a) in [(28.0, 0.06), (14.0, 0.12), (6.0, 0.25)] {
                var layer = ctx
                layer.opacity = a
                layer.stroke(p, with: shading, lineWidth: w)
            }
            ctx.stroke(p, with: shading, lineWidth: 1.6)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Card

private struct SwipeRaverCard: View {
    let raver: RaverProfile
    let isBusy: Bool
    let onPass: () -> Void
    let onLike: () -> Void
    @State private var dragX: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                // Glass card edges peeking under the deck.
                RoundedRectangle(cornerRadius: 28).fill(Color(red: 0.055, green: 0.055, blue: 0.067))
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(Color.white.opacity(0.12)))
                    .padding(.horizontal, 22).offset(y: 18)
                RoundedRectangle(cornerRadius: 28).fill(Color(red: 0.075, green: 0.075, blue: 0.085))
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(Color.white.opacity(0.12)))
                    .padding(.horizontal, 11).offset(y: 9)
                card
                    .offset(x: reduceMotion ? 0 : dragX)
                    .rotationEffect(.degrees(reduceMotion ? 0 : Double(dragX / 24)))
                    .gesture(DragGesture(minimumDistance: 20)
                        .onChanged { value in
                            if !isBusy, abs(value.translation.width) > abs(value.translation.height) { dragX = value.translation.width }
                        }
                        .onEnded { value in
                            if !isBusy, abs(value.translation.width) > abs(value.translation.height) {
                                if value.translation.width > 80 { onLike() }
                                else if value.translation.width < -80 { onPass() }
                            }
                            withAnimation(.easeOut(duration: 0.2)) { dragX = 0 }
                        })
            }
            .frame(height: 620)
            .padding(.bottom, 18)

            GlassEffectContainer {
                HStack(spacing: 36) {
                    Button(action: onPass) {
                        Image(systemName: "xmark").font(.brand(size: 24, weight: .bold))
                            .frame(width: 64, height: 64)
                            .glassEffect(.regular.interactive(), in: Circle())
                    }
                    .accessibilityLabel("Pass \(raver.name)")
                    Button(action: onLike) {
                        Image(systemName: "heart.fill").font(.brand(size: 32, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 84, height: 84)
                            .background(Circle().fill(RadialGradient(colors: [Color(red: 1, green: 0.25, blue: 0.33), .rvRedDeep],
                                                                     center: .center, startRadius: 0, endRadius: 46)))
                            .shadow(color: .rvRed.opacity(0.6), radius: 18)
                    }
                    .accessibilityLabel("Like \(raver.name)")
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }
        }
    }

    private var card: some View {
        ZStack(alignment: .bottomLeading) {
            portrait
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.92), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    if let city = raver.city, !city.isEmpty { OutlineTag(text: city, symbol: "mappin") }
                    Spacer()
                    if raver.isDemo { OutlineTag(text: "Sample") }
                }
                Spacer()
                if abs(dragX) > 30 {
                    Text(dragX > 0 ? "LIKE" : "PASS").font(.brand(size: 30, weight: .black)).tracking(4)
                        .foregroundStyle(dragX > 0 ? Color.green : Color.rvRed)
                        .padding(.bottom, 8)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(raver.name.uppercased() + (raver.age > 0 ? ", \(raver.age)" : ""))
                        .font(.brand(size: 32, weight: .regular)).tracking(0.6)
                    if !raver.genres.isEmpty {
                        HStack(spacing: 8) { ForEach(raver.genres.prefix(2), id: \.self) { OutlineTag(text: $0) } }
                    }
                    if !raver.anthem.isEmpty, raver.anthem != raver.bio {
                        Label(raver.anthem, systemImage: "waveform").font(.brand(size: 15, weight: .medium))
                    }
                    if !raver.artists.isEmpty {
                        Text(raver.artists.joined(separator: "  ·  ")).font(.brand(size: 14)).foregroundStyle(.white.opacity(0.8))
                    }
                    if !raver.bio.isEmpty {
                        Text(raver.bio).font(.brand(size: 16)).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
                    }
                }
            }
            .padding(22)
        }
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 28))
        .overlay(RoundedRectangle(cornerRadius: 28)
            .stroke(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom)))
        .accessibilityElement(children: .combine)
    }

    /// The photo, or (no photo) a dark glass sheen with a red light streak, like Android.
    @ViewBuilder private var portrait: some View {
        if raver.imageName.hasPrefix("https") || (!raver.imageName.isEmpty && UIImage(named: raver.imageName) != nil) {
            RaverPortrait(raver: raver)
        } else {
            ZStack {
                LinearGradient(colors: [Color(red: 0.1, green: 0.098, blue: 0.118), Color(red: 0.047, green: 0.047, blue: 0.059)],
                               startPoint: .top, endPoint: .bottom)
                LightStreak(from: .init(x: -0.1, y: 0.75), bend: .init(x: 0.45, y: 0.2), to: .init(x: 1.1, y: 0.35))
            }
            .accessibilityHidden(true)
        }
    }
}

/// Uppercase outlined capsule used on the profile card.
private struct OutlineTag: View {
    let text: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.brand(size: 12, weight: .semibold)) }
            Text(text.uppercased()).font(.brand(size: 13, weight: .semibold)).tracking(0.8).lineLimit(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Capsule().fill(.black.opacity(0.35)))
        .overlay(Capsule().stroke(.white.opacity(0.22)))
    }
}

#Preview { PartnerView().environment(MatchStore()).environment(ProfileViewModel()) }
