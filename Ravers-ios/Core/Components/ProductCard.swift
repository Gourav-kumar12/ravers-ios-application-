//
//  ProductCard.swift
//  Raverse-ios
//
//  Product tile (Android core/components ProductCard): a 4:5 photo on a lifted surface with a
//  Partner Key tag and an optional heart, then the name and the price.
//

import SwiftUI

struct ProductCard: View {
    let product: Product
    var isWishlisted: Bool? = nil
    var onToggleWishlist: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: RvSpace.s) {
            ZStack(alignment: .topLeading) {
                DlPhoto(name: product.imageName, label: product.name)
                LinearGradient(stops: [.init(color: .clear, location: 0.7), .init(color: .black.opacity(0.35), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                if product.isPartnerKey { StorePartnerTag().padding(RvSpace.s) }
            }
            .aspectRatio(0.8, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(Rv.surface)
            .clipShape(RoundedRectangle(cornerRadius: RvRadius.m))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            .overlay(alignment: .topTrailing) {
                if let isWishlisted, let onToggleWishlist {
                    CircleIconButton(isWishlisted ? "heart.fill" : "heart",
                                     label: isWishlisted ? "Remove \(product.name) from wishlist" : "Save \(product.name)",
                                     size: 34, iconSize: 16, tint: isWishlisted ? Rv.red : Rv.text,
                                     background: .black.opacity(0.45), action: onToggleWishlist)
                }
            }

            Text(product.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
            PriceText(amount: product.price, compareAt: product.compareAtPrice)
        }
    }
}
