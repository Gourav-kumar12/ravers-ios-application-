//
//  WishlistView.swift
//  Raverse-ios
//
//  Saved pieces (Android WishlistView.kt), presented full-screen from the Home heart with its own
//  navigation stack: "Wishlist" top bar with the red "NN SAVED" count, an empty state with
//  BROWSE THE STORE, or the saved products newest first.
//

import SwiftUI

struct WishlistView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(WishlistStore.self) private var wishlist

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                RvTopBar("Wishlist", onBack: { dismiss() }) {
                    Text(String(format: "%02d SAVED", wishlist.count))
                        .rvStyle(RvType.monoS).foregroundStyle(Rv.red)
                        .padding(.trailing, RvSpace.xs)
                        .accessibilityLabel("\(wishlist.count) saved")
                }

                if wishlist.products.isEmpty {
                    RvEmptyState(symbol: "heart", title: "Nothing saved yet",
                                 message: "Tap the heart on any piece to keep it here for later.",
                                 actionTitle: "BROWSE THE STORE") { dismiss() }
                        .padding(.top, RvSpace.xxxl)
                    Spacer(minLength: 0)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: RvSpace.m, alignment: .top)],
                                  alignment: .leading, spacing: RvSpace.l) {
                            Section {
                                ForEach(wishlist.products) { product in
                                    NavigationLink(value: product) {
                                        ProductCard(product: product, isWishlisted: true) {
                                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { wishlist.remove(product) }
                                        }
                                    }
                                    .buttonStyle(RvPressStyle())
                                    .accessibilityHint("Opens \(product.name)")
                                }
                            } header: {
                                Eyebrow("// Kept for later · newest first", color: Rv.textDim)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.s).padding(.bottom, RvSpace.xxl)
                    }
                    .scrollIndicators(.hidden)
                    .sensoryFeedback(.selection, trigger: wishlist.count)
                }
            }
            .background(Rv.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Product.self) { product in
                ProductDetailView(product: product, related: wishlist.products.filter { $0.id != product.id })
            }
        }
    }
}

#Preview {
    WishlistView()
        .environment(WishlistStore())
        .environment(VaultStore())
}
