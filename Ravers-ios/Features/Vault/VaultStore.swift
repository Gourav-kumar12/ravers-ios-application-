import SwiftUI

struct VaultItem: Identifiable, Codable, Hashable {
    let id: String
    var product: Product
    var size: String?
    var quantity: Int

    var total: Int { product.price * quantity }

    static func key(productID: String, size: String?) -> String {
        "\(productID.utf8.count):\(productID):\(size ?? "")"
    }
}

struct ShippingAddress: Codable, Hashable {
    var name: String
    var phone: String
    var line: String
    var city: String
    var pincode: String

    var oneLine: String { "\(line), \(city) \(pincode)" }
}

struct Order: Identifiable, Codable, Hashable {
    let id: String
    var items: [VaultItem]
    var total: Int
    var address: ShippingAddress
    var paymentMethod: String
    var paymentStatus: String
    var placedAt: Date
    var status: String

    var paymentMethodID: UUID? = nil

    var paymentLabel: String {
        switch paymentMethod {
        case "tokens": "Ravers tokens"
        case "card": "Card"
        case "netbanking": "Net banking"
        case "wallet": "Wallet"
        case "online": "Online payment"
        default: "UPI"
        }
    }
    var isPaid: Bool { paymentStatus == "paid" && status != "Cancelled" }
    // Partner unlocks only once the order is paid (the server checks the same thing).
    var grantsPartnerAccess: Bool {
        !items.isEmpty && status != "Cancelled" && paymentStatus == "paid"
    }
    var statusLabel: String { paymentStatus == "pending" ? "Payment pending" : status }

    enum CodingKeys: String, CodingKey {
        case id, items, total, status
        case address = "shipping_address", paymentMethod = "payment_method"
        case paymentStatus = "payment_status", placedAt = "placed_at"
        case paymentMethodID = "payment_method_id"
    }
}

struct Ticket: Identifiable, Codable, Hashable {
    let id: String
    var event: Event
    var tier: Pass
    var quantity: Int
    var total: Int
    var paymentStatus: String
    var status: String
    var bookedAt: Date
    var code: String?
    var paymentMethod: String? = nil
    var paymentMethodID: UUID? = nil
    /// When the door checked this pass in (status Used).
    var usedAt: String? = nil

    /// "ADMITS 3 PEOPLE": how many people this pass's QR lets in.
    var admitsLabel: String { quantity == 1 ? "ADMITS 1 PERSON" : "ADMITS \(quantity) PEOPLE" }
    var isActive: Bool { paymentStatus == "paid" && status == "Confirmed" }
    var grantsEventChat: Bool { paymentStatus == "paid" && (status == "Confirmed" || status == "Used") }
    var statusLabel: String { paymentStatus == "pending" ? "Payment pending" : status }

    enum CodingKeys: String, CodingKey {
        case id, event, tier, quantity, total, status, code
        case paymentStatus = "payment_status", bookedAt = "booked_at"
        case paymentMethod = "payment_method", paymentMethodID = "payment_method_id", usedAt = "used_at"
    }
}

struct VaultSnapshot {
    var items: [VaultItem]
    var orders: [Order]
    var tickets: [Ticket]
}

@MainActor
@Observable
final class VaultStore {
    private(set) var items: [VaultItem] = []
    private(set) var orders: [Order] = []
    private(set) var tickets: [Ticket] = []
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var loadError: String?
    private(set) var ordersAreCurrent = false
    private(set) var ticketsAreCurrent = false
    private var verifiedOrderIDs: Set<String> = []
    private let service: any CommerceServicing
    private let userID: UUID?
    private let cache: (any PurchaseHistoryCaching)?

    init(userID: UUID? = nil, service: (any CommerceServicing)? = nil,
         cache: (any PurchaseHistoryCaching)? = nil) {
        self.userID = userID
        self.service = service ?? CommerceService(userID: userID)
        self.cache = cache ?? (userID == nil ? nil : FilePurchaseHistoryCache())
        if let userID, let history = try? self.cache?.load(for: userID), history.userID == userID {
            orders = history.orders
            tickets = history.tickets
        }
    }

    var isBusy: Bool { isLoading || isSaving }
    var count: Int { items.reduce(0) { $0 + $1.quantity } }
    var goodsTotal: Int { items.reduce(0) { $0 + $1.total } }
    /// The server opened Partner to everyone signed in (`partner_open()`), no purchase needed.
    private(set) var partnerOpen = false

    var hasPartnerAccess: Bool {
        partnerOpen || orders.contains { verifiedOrderIDs.contains($0.id) && $0.grantsPartnerAccess } ||
        (ticketsAreCurrent && tickets.contains(where: \.isActive))
    }
    var isShowingSavedOrders: Bool { !ordersAreCurrent && !orders.isEmpty }
    var isShowingSavedTickets: Bool { !ticketsAreCurrent && !tickets.isEmpty }

    /// The pass to show for a party: an active one first, else the latest other booking (not cancelled).
    func ticket(for eventID: String) -> Ticket? {
        let all = tickets(for: eventID)
        return all.first { $0.isActive } ?? all.first
    }

    /// Every booking for a party that isn't cancelled, newest first.
    func tickets(for eventID: String) -> [Ticket] {
        tickets.filter { $0.event.id == eventID && $0.status != "Cancelled" }
    }

    func load() async {
        guard !isBusy else { return }
        isLoading = true
        defer { isLoading = false }
        async let cartResult = Self.capture { try await self.service.fetchCart() }
        async let orderResult = Self.capture { try await self.service.fetchOrders() }
        async let ticketResult = Self.capture { try await self.service.fetchTickets() }
        async let open = service.partnerOpen()
        let results = await (cartResult, orderResult, ticketResult)
        partnerOpen = await open
        guard !Task.isCancelled else { return }
        var failures: [String] = []
        switch results.0 {
        // Don't overwrite cart edits that are still saving.
        case .success(let savedItems): if cartPending.isEmpty { items = savedItems }
        case .failure(let error): failures.append("Vault items: " + error.localizedDescription)
        }
        switch results.1 {
        case .success(let savedOrders):
            orders = savedOrders
            verifiedOrderIDs = Set(savedOrders.map(\.id))
            ordersAreCurrent = true
        case .failure(let error):
            verifiedOrderIDs.removeAll()
            ordersAreCurrent = false
            failures.append("Orders: " + error.localizedDescription)
        }
        switch results.2 {
        case .success(let savedTickets):
            tickets = savedTickets
            ticketsAreCurrent = true
        case .failure(let error):
            ticketsAreCurrent = false
            failures.append("Passes: " + error.localizedDescription)
        }
        loadError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        if ordersAreCurrent || ticketsAreCurrent { saveHistory() }
    }

    private static func capture<Value>(_ action: () async throws -> Value) async -> Result<Value, Error> {
        do { return .success(try await action()) }
        catch { return .failure(error) }
    }

    private func saveHistory() {
        guard let userID else { return }
        try? cache?.save(PurchaseHistory(userID: userID, orders: orders, tickets: tickets))
    }

    /// Optimistic cart edits: the screen changes at once, then the server saves it. Edits queue behind each
    /// other (rapid taps on + are all kept, in order). If the server refuses, that item goes back to how it
    /// was and the error is thrown so the screen can say so. Same as Android.
    func add(_ product: Product, size: String?) async throws {
        let key = VaultItem.key(productID: product.id, size: size)
        let quantity = (items.first { $0.id == key }?.quantity ?? 0) + 1
        try await saveItem(VaultItem(id: key, product: product, size: size, quantity: quantity))
    }

    func increment(_ item: VaultItem) async throws {
        guard let current = items.first(where: { $0.id == item.id }) else { return }
        var updated = current
        updated.quantity += 1
        try await saveItem(updated)
    }

    func decrement(_ item: VaultItem) async throws {
        guard let current = items.first(where: { $0.id == item.id }), current.quantity > 1 else { return }
        var updated = current
        updated.quantity -= 1
        try await saveItem(updated)
    }

    private func saveItem(_ item: VaultItem) async throws {
        guard (1...99).contains(item.quantity), item.product.price >= 0 else { throw CommerceError.invalidItems }
        let before = items.first { $0.id == item.id }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
        try await cartWrite(id: item.id, before: before) { [service] in try await service.saveCartItem(item) }
    }

    func remove(_ item: VaultItem) async throws {
        guard let before = items.first(where: { $0.id == item.id }) else { return }
        items.removeAll { $0.id == item.id }
        try await cartWrite(id: item.id, before: before) { [service] in try await service.deleteCartItem(id: item.id) }
    }

    /// The last queued cart save; the next one (and checkout) waits for it.
    private var cartTail: Task<Void, Never>?
    /// Pending cart edits per item, so a rollback only undoes the newest one still waiting.
    private var cartPending: [String: Int] = [:]

    private func cartWrite(id: String, before: VaultItem?,
                           _ call: @escaping @MainActor () async throws -> Void) async throws {
        let ticket = (cartPending[id] ?? 0) + 1
        cartPending[id] = ticket
        let previous = cartTail
        let task = Task { @MainActor () async throws -> Void in
            await previous?.value
            try await call()
        }
        cartTail = Task { _ = try? await task.value }
        defer { if cartPending[id] == ticket { cartPending[id] = nil } }
        do {
            try await task.value
        } catch {
            // Put the item back the way it was, unless a newer edit of it is already queued.
            if cartPending[id] == ticket {
                if let before {
                    if let index = items.firstIndex(where: { $0.id == id }) { items[index] = before } else { items.append(before) }
                } else {
                    items.removeAll { $0.id == id }
                }
            }
            throw error
        }
    }

    /// The server saves the order and removes its Vault items in one transaction.
    /// A stable request ID makes retrying a lost response safe.
    func placeOrder(id: UUID, items checkoutItems: [VaultItem], address: ShippingAddress,
                    paymentMethod: String, fromVault: Bool, paymentMethodID: UUID? = nil) async throws -> Order {
        guard !isBusy else { throw CommerceError.busy }
        guard !checkoutItems.isEmpty else { throw CommerceError.invalidItems }
        isSaving = true
        defer { isSaving = false }
        await cartTail?.value  // pending cart saves land first
        let order = try await service.placeOrder(id: id, items: checkoutItems, address: address,
                                                 paymentMethod: paymentMethod, fromVault: fromVault,
                                                 paymentMethodID: paymentMethodID)
        orders.removeAll { $0.id == order.id }
        orders.insert(order, at: 0)
        // A successful checkout verifies this row, even if history has not loaded yet.
        verifiedOrderIDs.insert(order.id)
        saveHistory()
        if fromVault {
            let purchasedIDs = Set(order.items.map(\.id))
            items.removeAll { purchasedIDs.contains($0.id) }
        }
        return order
    }

    func bookTicket(id: UUID, event: Event, tier: Pass, quantity: Int = 1) async throws -> Ticket {
        guard !isBusy else { throw CommerceError.busy }
        // Verify with Supabase even when a previous booking is cached locally.
        // The server's unique user/event key makes retries safe.
        isSaving = true
        defer { isSaving = false }
        let ticket = try await service.bookTicket(id: id, event: event, tier: tier, quantity: quantity)
        tickets.removeAll { $0.id == ticket.id }
        tickets.insert(ticket, at: 0)
        saveHistory()
        return ticket
    }
}
