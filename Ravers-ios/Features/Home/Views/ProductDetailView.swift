//
//  ProductDetailView.swift
//  Raverse-ios
//
//  Product page (Android ProductDetailView.kt). A 4:5 photo at the top with back and heart
//  buttons over it, the "// CATEGORY" eyebrow, name, price, description, sizes, the build specs and
//  "Runs with it"; a frosted bar floats over the content with the size, price, ADD TO VAULT and
//  ORDER NOW. Products with sizes need one picked before adding or ordering.
//

import SwiftUI

struct ProductDetailView: View {
    @Environment(\.jumpToTab) private var jumpToTab
    let product: Product
    /// Other catalog items shown in the "RUNS WITH IT" rail.
    var related: [Product] = []

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(VaultStore.self) private var vault
    @Environment(WishlistStore.self) private var wishlist
    @State private var selectedSize: String?
    @State private var sizeMissing = false
    @State private var isAdding = false
    @State private var toastVisible = false
    @State private var toastTick = 0
    @State private var shake: CGFloat = 0
    @State private var goToVault = false
    @State private var showCheckout = false
    @State private var errorMessage: String?

    private var sizes: [String] { product.sizes ?? [] }
    private var specs: [String] { product.specs ?? [] }
    private var needsSize: Bool { !sizes.isEmpty && selectedSize == nil }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heroImage
                        .padding(.horizontal, RvSpace.s).padding(.top, RvSpace.xs)

                    VStack(alignment: .leading, spacing: RvSpace.xl) {
                        titleBlock
                        if !sizes.isEmpty { sizeSection.id("sizes") }
                        if !specs.isEmpty { specSection }
                    }
                    .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.xl)

                    if !related.isEmpty { runsWithItSection.padding(.top, RvSpace.xl) }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.bottom, RvSpace.xl)
            }
            .scrollIndicators(.hidden)
            .onChange(of: sizeMissing) { _, missing in
                if missing { withAnimation { proxy.scrollTo("sizes", anchor: .center) } }
            }
        }
        .background(Rv.background.ignoresSafeArea())
        .overlay(alignment: .top) {
            RvTopBar(overImage: true, onBack: { dismiss() }) {
                let saved = wishlist.contains(product)
                CircleIconButton(saved ? "heart.fill" : "heart",
                                 label: saved ? "Remove \(product.name) from wishlist" : "Add \(product.name) to wishlist",
                                 tint: saved ? Rv.red : Rv.text, background: .black.opacity(0.45)) {
                    wishlist.toggle(product)
                }
                .sensoryFeedback(.selection, trigger: saved)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .overlay(alignment: .top) {
            if toastVisible {
                StoreToast(message: "Added to Vault", actionTitle: "VIEW") {
                    toastVisible = false
                    if let jumpToTab { jumpToTab(.vault(.holding)) } else { goToVault = true }
                }
                .padding(.top, RvSpace.s)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: toastVisible)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $goToVault) { VaultView() }
        .alert("Couldn't update Vault", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(errorMessage ?? "") }
        .fullScreenCover(isPresented: $showCheckout) {
            CheckoutFlowView(product: product, size: selectedSize, quantity: 1) {
                showCheckout = false
            } onOrderCompleted: { }
        }
        .task(id: toastTick) {
            guard toastTick > 0 else { return }
            toastVisible = true
            try? await Task.sleep(for: .milliseconds(3500))
            toastVisible = false
        }
        .sensoryFeedback(.error, trigger: sizeMissing) { _, new in new }
    }

    // MARK: - Actions

    /// True when a size is picked (or not needed); otherwise flags the picker.
    private func ensureSize() -> Bool {
        guard needsSize else { return true }
        sizeMissing = true
        if !reduced {
            Task {
                for x: CGFloat in [-10, 9, -6, 4, -2, 0] {
                    withAnimation(.linear(duration: 0.045)) { shake = x }
                    try? await Task.sleep(for: .milliseconds(45))
                }
            }
        }
        return false
    }

    private func addToVault() {
        guard !isAdding, ensureSize() else { return }
        isAdding = true
        Task {
            defer { isAdding = false }
            do {
                // Optimistic: confirm right away; the Vault already shows the item while the server saves it.
                toastTick += 1
                try await vault.add(product, size: selectedSize)
            } catch {
                errorMessage = error.localizedDescription.isEmpty
                    ? "We couldn't add this to your Vault. Please try again." : error.localizedDescription
            }
        }
    }

    private func orderNow() {
        if ensureSize() { showCheckout = true }
    }

    // MARK: - Hero

    private var heroImage: some View {
        DlPhoto(name: product.imageName, label: product.name)
            .aspectRatio(0.8, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(Rv.surface)
            .clipShape(RoundedRectangle(cornerRadius: RvRadius.m))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            .overlay(alignment: .bottomLeading) {
                if product.isPartnerKey { StorePartnerTag().padding(RvSpace.m) }
            }
    }

    // MARK: - Title / price / description

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack(spacing: RvSpace.s) {
                Eyebrow("// " + product.category, color: Rv.redText)
                if let was = product.compareAtPrice, was > product.price {
                    RvChip("\(100 - product.price * 100 / was)% off", background: Rv.redTint)
                }
            }
            Text(product.name.uppercased()).rvStyle(RvType.displayL).foregroundStyle(Rv.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            PriceText(amount: product.price, compareAt: product.compareAtPrice,
                      style: RvTextStyle(font: RvFontFace.body(22, .semibold).monospacedDigit(), size: 22, lineHeight: 26, tracking: 0))
            if let description = product.description {
                Text(description).rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Size selector

    private var sizeSection: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack {
                SectionHeader("Size")
                Text(selectedSize.map { "SELECTED · \($0)" } ?? "PICK ONE")
                    .rvStyle(RvType.monoS).foregroundStyle(selectedSize == nil ? Rv.textDim : Rv.text)
            }
            HStack(spacing: RvSpace.s) {
                ForEach(sizes, id: \.self) { size in
                    StoreSelectChip(text: size, selected: selectedSize == size) {
                        selectedSize = size
                        sizeMissing = false
                    }
                }
            }
            .offset(x: shake)
            .sensoryFeedback(.selection, trigger: selectedSize)
            if sizeMissing && selectedSize == nil {
                Text("Pick a size to add this to your Vault or order it.")
                    .rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.easeOut(duration: 0.2), value: sizeMissing)
    }

    // MARK: - Build specs

    private var specSection: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Build")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: RvSpace.s), GridItem(.flexible(), spacing: RvSpace.s)],
                      spacing: RvSpace.s) {
                ForEach(Array(specs.enumerated()), id: \.offset) { i, spec in
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Text(String(format: "%02d", i + 1)).rvStyle(RvType.monoS).foregroundStyle(Rv.redText)
                        Text(spec).rvStyle(RvType.bodyS).foregroundStyle(Rv.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72 - 2 * RvSpace.m, alignment: .topLeading)
                    .padding(RvSpace.m)
                    .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.surface))
                    .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.hairline))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - Runs with it

    private var runsWithItSection: some View {
        VStack(alignment: .leading, spacing: RvSpace.m) {
            SectionHeader("Runs with it").padding(.horizontal, RvSpace.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: RvSpace.m) {
                    ForEach(related) { item in
                        NavigationLink(value: item) { RelatedCard(product: item) }
                            .buttonStyle(RvPressStyle())
                            .accessibilityHint("Opens \(item.name)")
                    }
                }
                .padding(.horizontal, RvSpace.gutter)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Sticky bottom bar

    private var bottomBar: some View {
        VStack(spacing: RvSpace.s) {
            HStack {
                Eyebrow(sizes.isEmpty ? "One size" : selectedSize.map { "Size \($0)" } ?? "Select a size",
                        color: sizeMissing && selectedSize == nil ? Rv.redText : Rv.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PriceText(amount: product.price, compareAt: product.compareAtPrice)
            }
            HStack(spacing: RvSpace.m) {
                RvButton("ADD TO VAULT", variant: .secondary, enabled: !vault.isBusy, loading: isAdding, height: 52) {
                    addToVault()
                }
                RvButton("ORDER NOW", enabled: !isAdding && !vault.isBusy, height: 52) { orderNow() }
            }
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.m)
        .frame(maxWidth: .infinity)
        .background(Rv.glass.background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Rv.border).frame(height: 1) }
    }
}

// MARK: - Related card

/// Small rail card: 4:5 photo on a lifted surface, name and price.
private struct RelatedCard: View {
    let product: Product
    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            DlPhoto(name: product.imageName)
                .aspectRatio(0.8, contentMode: .fit)
                .background(Rv.surface)
                .clipShape(RoundedRectangle(cornerRadius: RvRadius.m))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            Text(product.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
            PriceText(amount: product.price, compareAt: product.compareAtPrice)
        }
        .frame(width: 140)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        ProductDetailView(
            product: Product(
                id: "preview", name: "BASSLINE TECH HOODIE", category: "HOODIES", price: 3499, compareAtPrice: 4000,
                isPartnerKey: true, imageName: "hoody",
                description: "Matte technical shell with crimson zip pulls. Built for basements that run cold until the floor fills.",
                sizes: ["S", "M", "L", "XL"],
                specs: ["820 GSM brushed fleece", "Crimson zip hardware", "Hidden chest pocket", "Left-chest wordmark"]),
            related: [
                Product(id: "r1", name: "Signal Chain", category: "ACCESSORIES", price: 7199, compareAtPrice: nil, isPartnerKey: true, imageName: "chain", description: nil),
                Product(id: "r2", name: "RAVERSIN Tee", category: "T-SHIRTS", price: 2499, compareAtPrice: nil, isPartnerKey: false, imageName: "t-shirt", description: nil)
            ])
    }
    .environment(VaultStore())
    .environment(WishlistStore())
}
