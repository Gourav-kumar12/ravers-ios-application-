//
//  HomeViewModel.swift
//  Raverse-ios
//
//  The shop's products and category tabs come from Supabase (public.products / public.product_categories,
//  Ravers-android supabase/migrations/202611290029_product_catalog.sql), so a new product shows without an
//  app release. Order of preference: the server, its last answer saved on disk, then the products built in.
//

import SwiftUI
import Supabase

struct CategoryOption: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
}

/// What the Home screen shows.
struct ShopCatalog {
    var hero: Product?
    var drops: [Product]
    var catalog: [Product]
    /// "ALL" first, then each category that has at least one catalog product.
    var categories: [CategoryOption]
}

@MainActor
@Observable
final class HomeViewModel {
    var heroProduct: Product?
    var newDrops: [Product] = []
    var catalog: [Product] = []
    var categories: [CategoryOption] = ProductCatalog.bundled.categories
    var selectedCategory: String = "ALL"

    var filteredCatalog: [Product] { filtered(selectedCategory) }

    /// The catalog narrowed to a category ("ALL" keeps everything).
    func filtered(_ category: String) -> [Product] {
        category == "ALL" ? catalog : catalog.filter { $0.category == category }
    }

    /// Shows the saved (or built-in) shop at once, then asks the server in the background.
    func load() async {
        if heroProduct == nil && newDrops.isEmpty && catalog.isEmpty {
            show(ProductCatalog.cached() ?? ProductCatalog.bundled)
        }
        Task { [weak self] in
            guard let fresh = try? await ProductCatalog.fetch() else { return }
            self?.show(fresh)
        }
    }

    func show(_ shop: ShopCatalog) {
        heroProduct = shop.hero
        newDrops = shop.drops
        catalog = shop.catalog
        categories = shop.categories
        // A tab that disappeared (its last product was hidden) falls back to ALL.
        if !categories.contains(where: { $0.id == selectedCategory }) { selectedCategory = "ALL" }
    }
}

/// One `public.products` row.
struct ProductRow: Codable {
    let id: String
    let name: String
    let category: String
    let price: Int
    var compareAtPrice: Int?
    var isPartnerKey: Bool?
    /// 'bundled:<asset>', a path in the product-images bucket, or a full https URL.
    let image: String
    var description: String?
    var sizes: [String]?
    var specs: [String]?
    /// 'hero', 'drop' or 'catalog'.
    var section: String?
    var sort: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, category, price, image, description, sizes, specs, section, sort
        case compareAtPrice = "compare_at_price"
        case isPartnerKey = "is_partner_key"
    }
}

/// One `public.product_categories` row.
struct CategoryRow: Codable {
    let id: String
    let title: String
    var sort: Int?
}

enum ProductCatalog {
    private struct Cache: Codable {
        let products: [ProductRow]
        let categories: [CategoryRow]
    }

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("products.v1.json")
    }

    /// Fetches from the server; on success saves the rows to disk. Throws when offline or on a bad reply.
    static func fetch() async throws -> ShopCatalog {
        let client = try SupabaseManager.shared.makeClient()
        async let categoryData = try? client.from("product_categories").select().order("sort").execute().data
        let productData = try await client.from("products").select().order("sort").execute().data
        let products = try decodeRows(productData, as: ProductRow.self)
        let categories = (try? decodeRows(await categoryData ?? Data("[]".utf8), as: CategoryRow.self)) ?? []
        if let url = cacheURL, let data = try? JSONEncoder().encode(Cache(products: products, categories: categories)) {
            try? data.write(to: url, options: .atomic)
        }
        return build(products, categories)
    }

    /// The last server answer from disk, or nil.
    static func cached() -> ShopCatalog? {
        guard let url = cacheURL, let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(Cache.self, from: data), !cache.products.isEmpty else { return nil }
        return build(cache.products, cache.categories)
    }

    /// Decodes row by row so one bad row never blanks the shop. A non-empty reply where no row decodes
    /// is a bad reply (throws), not an empty shop.
    static func decodeRows<T: Decodable>(_ data: Data, as type: T.Type) throws -> [T] {
        let raw = try JSONSerialization.jsonObject(with: data) as? [Any] ?? []
        let rows: [T] = raw.compactMap { item in
            guard let d = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        if !raw.isEmpty && rows.isEmpty { throw URLError(.cannotParseResponse) }
        return rows
    }

    /// Server rows to what Home shows.
    static func build(_ rows: [ProductRow], _ categoryRows: [CategoryRow]) -> ShopCatalog {
        let sorted = rows.sorted { ($0.sort ?? 0, $0.id) < ($1.sort ?? 0, $1.id) }
        func product(_ r: ProductRow) -> Product {
            let sizes = r.sizes?.filter { !$0.isEmpty }
            let specs = r.specs?.filter { !$0.isEmpty }
            return Product(
                id: r.id, name: r.name, category: r.category, price: r.price,
                compareAtPrice: r.compareAtPrice.flatMap { $0 > r.price ? $0 : nil },
                isPartnerKey: r.isPartnerKey ?? false,
                imageName: resolveImage(r.image),
                description: (r.description?.isEmpty ?? true) ? nil : r.description,
                sizes: (sizes?.isEmpty ?? true) ? nil : sizes,
                specs: (specs?.isEmpty ?? true) ? nil : specs
            )
        }
        let catalog = sorted.filter { ($0.section ?? "catalog") == "catalog" }.map(product)
        let used = Set(catalog.map(\.category))
        let known = categoryRows
            .sorted { ($0.sort ?? 0, $0.id) < ($1.sort ?? 0, $1.id) }
            .filter { used.contains($0.id) }
            .map { CategoryOption(id: $0.id, title: $0.title, icon: "") }
        // A product whose category row is missing or hidden still gets a tab, named after its category.
        let extra = used.filter { id in !known.contains { $0.id == id } }.sorted()
            .map { CategoryOption(id: $0, title: $0, icon: "") }
        return ShopCatalog(
            hero: sorted.first { $0.section == "hero" }.map(product),
            drops: sorted.filter { $0.section == "drop" }.map(product),
            catalog: catalog,
            categories: [CategoryOption(id: "ALL", title: "ALL", icon: "square.grid.2x2.fill")] + known + extra
        )
    }

    /// 'bundled:hoody' → 'hoody' (an app asset); https URLs as they are; anything else is a bucket path.
    static func resolveImage(_ value: String) -> String {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("bundled:") { return String(v.dropFirst("bundled:".count)) }
        if v.hasPrefix("https://") || v.hasPrefix("http://") || v.isEmpty { return v }
        let base = (Bundle.main.infoDictionary?["SUPABASE_URL"] as? String ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else { return "" }
        let path = v.drop { $0 == "/" }
        return "\(base)/storage/v1/object/public/product-images/\(path)"
    }

    /// The products built into the app: shown on a first launch with no network.
    static let bundled: ShopCatalog = {
        let sizes = ["S", "M", "L", "XL"]
        // The flagship drop, as on Android: SIN-1 (photo and loop clip ship in Features/Home/Media).
        let hero = Product(
            id: "sin-1", name: "SIN-1", category: "ACCESSORIES", price: 4999, compareAtPrice: nil,
            isPartnerKey: false, imageName: "sin1",
            description: "Closes into a slim metal tube. Opens into the full piece."
        )
        let drops = [
            Product(id: "drop-a", name: "RAVERS Zip Hoodie", category: "HOODIES", price: 4499, compareAtPrice: 5499, isPartnerKey: true, imageName: "hoody", description: nil),
            Product(id: "drop-b", name: "Bomber Jacket", category: "JACKETS", price: 5499, compareAtPrice: nil, isPartnerKey: true, imageName: "jacket", description: nil),
            Product(id: "drop-c", name: "Signal Chain", category: "ACCESSORIES", price: 7199, compareAtPrice: nil, isPartnerKey: true, imageName: "chain", description: nil)
        ]
        let catalog = [
            Product(id: "catalog-a", name: "Signal Cap", category: "HEADWEAR", price: 1999, compareAtPrice: nil, isPartnerKey: true, imageName: "cap", description: "Curved-brim cap with a stitched signal mark. One size, hard fit.", specs: ["Structured 6-panel", "Embroidered wordmark", "Adjustable strap back"]),
            Product(id: "catalog-b", name: "RAVERSIN Tee", category: "T-SHIRTS", price: 2499, compareAtPrice: nil, isPartnerKey: false, imageName: "t-shirt", description: "Everyday heavyweight tee cut for the floor.", sizes: sizes, specs: ["240 GSM combed cotton", "Ribbed crew neck", "Left-chest wordmark"]),
            Product(id: "catalog-c", name: "BASSLINE TECH HOODIE", category: "HOODIES", price: 3499, compareAtPrice: 4000, isPartnerKey: true, imageName: "hoody", description: "Matte technical shell with crimson zip pulls. Built for basements that run cold until the floor fills.", sizes: sizes, specs: ["820 GSM brushed fleece", "Crimson zip hardware", "Hidden chest pocket", "Left-chest wordmark"]),
            Product(id: "catalog-d", name: "Bomber Jacket", category: "JACKETS", price: 5499, compareAtPrice: nil, isPartnerKey: true, imageName: "jacket", description: "Insulated bomber with a matte crimson lining.", sizes: sizes, specs: ["Water-repellent shell", "Quilted crimson lining", "Ribbed storm cuffs", "Zip stash pocket"]),
            Product(id: "catalog-e", name: "Cargo Pants", category: "BOTTOMS", price: 3599, compareAtPrice: nil, isPartnerKey: false, imageName: "jeans", description: "Tapered technical cargos with a raver-ready silhouette.", sizes: sizes, specs: ["Ripstop cotton blend", "Bellowed side pockets", "Adjustable ankle cuffs"]),
            Product(id: "catalog-f", name: "Signal Chain", category: "ACCESSORIES", price: 7199, compareAtPrice: nil, isPartnerKey: true, imageName: "chain", description: "Steel signal chain finished in gunmetal.", specs: ["316L stainless steel", "Gunmetal finish", "Lobster-claw clasp"])
        ]
        let categories = [
            CategoryOption(id: "ALL", title: "ALL", icon: "square.grid.2x2.fill"),
            CategoryOption(id: "HEADWEAR", title: "HEADWEAR", icon: "hat.cap.fill"),
            CategoryOption(id: "T-SHIRTS", title: "T-SHIRTS", icon: "tshirt.fill"),
            CategoryOption(id: "HOODIES", title: "HOODIES", icon: "hanger"),
            CategoryOption(id: "JACKETS", title: "JACKETS", icon: "coat.fill"),
            CategoryOption(id: "BOTTOMS", title: "BOTTOMS", icon: "shoe.fill"),
            CategoryOption(id: "ACCESSORIES", title: "ACCESSORIES", icon: "eyeglasses")
        ]
        return ShopCatalog(hero: hero, drops: drops, catalog: catalog, categories: categories)
    }()
}
