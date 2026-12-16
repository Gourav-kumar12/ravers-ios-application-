//
//  HomeView.swift
//  The store (Android HomeView.kt, Doorlight). The flagship photo is the top of the screen, full
//  bleed and fading into black, with the wordmark, the Wishlist and Vault icons over its scrim and
//  its name in display XL. Under it the category tabs between seams, then "Just dropped" and
//  "The catalog" as frameless photo tiles. Section titles sit at 20% until they scroll up into view.
//

import SwiftUI

/// Pushes inside the Home stack other than products.
enum HomeRoute: Hashable { case vault }

/// The first-show stagger plays once per app session; tab switches come back settled.
@MainActor private var homeEntrancePlayed = false

struct HomeView: View {
    @State private var model = HomeViewModel()
    @Environment(WishlistStore.self) private var wishlist
    @Environment(VaultStore.self) private var vault
    @State private var showWishlist = false
    @State private var path = NavigationPath()
    @Environment(\.jumpToTab) private var jumpToTab
    @State private var scrolled = false
    @State private var entering = !homeEntrancePlayed

    /// Hero: the flagship photo, full bleed, fading into black.
    private let heroHeight: CGFloat = 600
    /// Shelf tile width ("Just dropped"); catalog tiles split the row.
    private let shelfTileWidth: CGFloat = 165

    private var tabTitles: [String] { model.categories.map { $0.title.displayCase } }
    private var selectedTab: Int { max(0, model.categories.firstIndex { $0.id == model.selectedCategory } ?? 0) }
    private var products: [Product] { model.filteredCatalog }

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if let hero = model.heroProduct {
                                heroDrop(hero, safeTop: geo.safeAreaInsets.top) { selectCategory($0, proxy: proxy) }
                            } else {
                                VStack(spacing: 0) {
                                    topBar(safeTop: geo.safeAreaInsets.top)
                                    categoryTabs { model.selectedCategory = model.categories[$0].id }
                                }
                            }

                            if !model.newDrops.isEmpty {
                                SectionTitle(text: "Just dropped")
                                    .padding(.horizontal, Dl.margin).padding(.top, Dl.s5).padding(.bottom, Dl.s4)
                                    .storeExposure()
                                ScrollView(.horizontal) {
                                    LazyHStack(alignment: .top, spacing: 12) {
                                        ForEach(Array(model.newDrops.enumerated()), id: \.element.id) { index, drop in
                                            tile(drop).frame(width: shelfTileWidth).dlStagger(index, play: entering)
                                        }
                                    }
                                    .padding(.horizontal, Dl.margin)
                                }
                                .scrollIndicators(.hidden)
                            }

                            catalogHeader.id("catalog-header")
                            categoryTabs { model.selectedCategory = model.categories[$0].id }
                                .padding(.top, Dl.s1).padding(.bottom, Dl.s3)

                            if products.isEmpty {
                                EmptyRack { model.selectedCategory = "ALL" }
                                    .padding(.horizontal, Dl.margin).padding(.vertical, Dl.s5)
                            } else {
                                ForEach(Array(pairs.enumerated()), id: \.element.first!.id) { index, pair in
                                    HStack(alignment: .top, spacing: 12) {
                                        ForEach(pair) { tile($0).frame(maxWidth: .infinity) }
                                        if pair.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                                    }
                                    .padding(.horizontal, Dl.margin).padding(.bottom, 14)
                                    .dlStagger(index, play: entering)
                                }
                            }
                        }
                        .padding(.bottom, Dl.s5)
                    }
                    .scrollIndicators(.hidden)
                    .ignoresSafeArea(edges: .top)
                    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 0.5 } action: { _, now in
                        scrolled = now
                    }
                }
                // Once the hero scrolls away, nothing may run under the status bar.
                .overlay(alignment: .top) {
                    Dl.black.frame(height: geo.safeAreaInsets.top).offset(y: -geo.safeAreaInsets.top)
                        .opacity(scrolled ? 1 : 0).allowsHitTesting(false)
                }
            }
            .background(Dl.black.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Product.self) { product in
                ProductDetailView(product: product, related: model.catalog.filter { $0.id != product.id })
            }
            .navigationDestination(for: HomeRoute.self) { _ in VaultView() }
        }
        .fullScreenCover(isPresented: $showWishlist) { WishlistView() }
        .task {
            await model.load()
            guard entering else { return }
            homeEntrancePlayed = true
            try? await Task.sleep(for: .milliseconds(1600))
            entering = false
        }
    }

    private var pairs: [[Product]] {
        stride(from: 0, to: products.count, by: 2).map { Array(products[$0..<min($0 + 2, products.count)]) }
    }

    private func open(_ product: Product) { path.append(product) }

    private func selectCategory(_ i: Int, proxy: ScrollViewProxy) {
        model.selectedCategory = model.categories[i].id
        // From the hero, a category is a shortcut into the catalog.
        withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("catalog-header", anchor: .top) }
    }

    // MARK: Top bar

    /// "ravers.in" wordmark (".in" light in bone-2) and the Wishlist and Vault icons with UV badges.
    private func topBar(safeTop: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text("ravers\(Text(".in").fontWeight(.light).foregroundStyle(Dl.bone2))")
                .font(RvFontFace.body(20, .bold)).tracking(-0.6).foregroundStyle(Dl.bone)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("RAVERS.IN").accessibilityAddTraits(.isHeader)
            DlIconButton(symbol: wishlist.count > 0 ? "heart.fill" : "heart", label: "Wishlist", badge: wishlist.count) {
                showWishlist = true
            }
            DlIconButton(symbol: "bag", label: "Vault", badge: vault.count) {
                if let jumpToTab { jumpToTab(.vault(.holding)) } else { path.append(HomeRoute.vault) }
            }
        }
        .frame(height: Dl.topBar)
        .padding(.leading, Dl.margin).padding(.trailing, 12)
        .padding(.top, safeTop)
    }

    // MARK: Hero

    private func heroDrop(_ product: Product, safeTop: CGFloat, onTab: @escaping (Int) -> Void) -> some View {
        let name = product.name.displayCase
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .top) {
                Button { open(product) } label: {
                    ZStack(alignment: .top) {
                        Dl.black
                        if let video = StoreMedia.video(for: product.imageName) {
                            // A square clip under the top bar keeps it sharp; its dark edges melt into the page.
                            StoreLoopVideo(url: video, poster: product.imageName, label: "\(name), the flagship drop")
                                .aspectRatio(1, contentMode: .fit)
                                .padding(.top, safeTop + 40)
                        } else {
                            DlPhoto(name: product.imageName, alignment: .top, label: "\(name), the flagship drop")
                        }
                    }
                    .dlFadeBottom()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens \(name)")

                DlTopScrim(height: safeTop + 166)
                topBar(safeTop: safeTop)

                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    Text(name).rvStyle(DlType.xl).foregroundStyle(Dl.bone).lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .offset(x: -2)
                        .accessibilityAddTraits(.isHeader)
                        .dlStagger(1, play: entering)
                    if let description = product.description {
                        Text(description).rvStyle(DlType.body).foregroundStyle(Dl.bone2).lineLimit(2)
                            .padding(.top, 12)
                            .dlStagger(2, play: entering)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Dl.margin).padding(.bottom, 36)
                .allowsHitTesting(false)
            }
            .frame(height: heroHeight)

            // Categories sit under the photo, between seams. The photo itself opens the drop.
            VStack(spacing: 0) {
                DlSeam().padding(.horizontal, Dl.margin)
                categoryTabs(onSelect: onTab).padding(.vertical, Dl.s2)
                DlSeam().padding(.horizontal, Dl.margin)
            }
            .dlStagger(2, play: entering)
        }
    }

    // MARK: Sections

    private func categoryTabs(onSelect: @escaping (Int) -> Void) -> some View {
        ScrollView(.horizontal) {
            DlTabs(titles: tabTitles, selected: selectedTab, onSelect: onSelect)
                .padding(.horizontal, Dl.margin)
        }
        .scrollIndicators(.hidden)
    }

    private var catalogHeader: some View {
        let count = "\(products.count) \(products.count == 1 ? "piece" : "pieces")"
        return HStack(alignment: .bottom, spacing: 0) {
            SectionTitle(text: "The catalog").frame(maxWidth: .infinity, alignment: .leading)
            Text(count).rvStyle(DlType.label).foregroundStyle(Dl.ash).lineLimit(1)
                .padding(.bottom, 6)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.2), value: products.count)
        }
        .padding(.horizontal, Dl.margin).padding(.top, Dl.s6)
        .storeExposure()
    }

    private func tile(_ product: Product) -> some View {
        CatalogTile(product: product, saved: wishlist.contains(product),
                    onOpen: { open(product) }, onToggleWishlist: { wishlist.toggle(product) })
    }
}

// MARK: - Pieces

/// A section title in display M (the scrolling store's second voice).
private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).rvStyle(DlType.m).foregroundStyle(Dl.bone).lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A brighten-on-press style: nothing scales (Android dlPress).
private struct DlPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A frameless catalogue tile: the photo (no radius), the name, the price (struck compare price
/// in ash), "Partner" for Partner Key pieces, and a 48pt heart.
private struct CatalogTile: View {
    let product: Product
    let saved: Bool
    let onOpen: () -> Void
    let onToggleWishlist: () -> Void

    var body: some View {
        let name = product.name.displayCase
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 0) {
                    DlPhoto(name: product.imageName, label: name)
                        .aspectRatio(165.0 / 170.0, contentMode: .fit)
                        .background(Dl.lift)
                    Text(name).rvStyle(DlType.strong).foregroundStyle(Dl.bone).lineLimit(1)
                        .padding(.top, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(DlPressStyle())
            .accessibilityHint("Opens \(name)")

            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    TilePrice(amount: product.price, compareAt: product.compareAtPrice)
                    if product.isPartnerKey { Text("Partner").rvStyle(DlType.label).foregroundStyle(Dl.ash) }
                }
                .padding(.top, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                DlIconButton(symbol: saved ? "heart.fill" : "heart",
                             label: saved ? "Remove \(product.name) from wishlist" : "Save \(product.name)",
                             action: onToggleWishlist)
                    .offset(x: 13, y: -6)
                    .frame(height: 36, alignment: .top)
            }
        }
    }
}

/// "₹3,499  ₹4,000" in label size: price in bone-2, the struck compare price in ash.
private struct TilePrice: View {
    let amount: Int
    let compareAt: Int?
    var body: some View {
        let was = compareAt.flatMap { $0 > amount ? $0 : nil }
        Group {
            if let was {
                Text("\(Fmt.rupees(amount))  \(Text(Fmt.rupees(was)).strikethrough().foregroundStyle(Dl.ash))")
            } else {
                Text(Fmt.rupees(amount))
            }
        }
        .rvStyle(DlType.label).foregroundStyle(Dl.bone2).lineLimit(1)
        .accessibilityLabel(Fmt.rupees(amount) + (was.map { ", was \(Fmt.rupees($0))" } ?? ""))
    }
}

/// Empty filter: an ash glyph, one sentence, and "Show all". No card.
private struct EmptyRack: View {
    let onShowAll: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "tshirt").font(.system(size: 24)).foregroundStyle(Dl.ash).frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text("Nothing in this category yet").rvStyle(DlType.title).foregroundStyle(Dl.bone)
                .padding(.top, 14).accessibilityAddTraits(.isHeader)
            Text("New pieces land with every drop.").rvStyle(DlType.body).foregroundStyle(Dl.bone2).padding(.top, 6)
            DlButton("Show all", ghost: true, action: onShowAll).padding(.top, Dl.s5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Light follows focus, scrubbed with the scroll: low in the viewport a title sits at Dl.dim and
    /// comes up to full exposure as it rises (Android exposeInList).
    func storeExposure() -> some View {
        // Read on the main actor; visualEffect's closure runs off it.
        let low = Dl.dim
        return visualEffect { content, proxy in
            let y = proxy.frame(in: .scrollView).minY
            let end = max(1, proxy.bounds(of: .scrollView)?.height ?? 800)
            let dim = end * 0.78, full = end * 0.6
            let t = min(max((dim - y) / (dim - full), 0), 1)
            return content.opacity(low + (1 - low) * t)
        }
    }
}

#Preview {
    HomeView()
        .environment(VaultStore())
        .environment(WishlistStore())
}
