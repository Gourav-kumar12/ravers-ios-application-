//
//  RaveTokensVaultSection.swift
//  The Vault "TOKENS" segment (Android features/wallet/WalletEntry.kt WalletVaultSection): set up paying on
//  this phone, the Rave Tokens card with PAY / LOAD, and history grouped by day. Logic lives in WalletStore.
//

import SwiftUI

/// The Vault TOKENS segment body. Renders nothing while the wallet flag is off.
struct WalletVaultSection: View {
    @Environment(WalletStore.self) private var wallet
    @State private var showPay = false
    @State private var showLoad = false

    var body: some View {
        if wallet.isEnabled {
            VStack(alignment: .leading, spacing: RvSpace.l) {
                let snapshot = wallet.snapshot
                if snapshot == nil && wallet.isLoading {
                    TokensCardSkeleton()
                    TokensCardSkeleton()
                } else if snapshot == nil, let error = wallet.error {
                    RvErrorState(message: error) { Task { await wallet.refresh() } }
                } else {
                    if wallet.isFrozen {
                        RvBanner(message: "Your wallet is blocked. Contact support.", symbol: "lock.fill")
                    } else if let error = wallet.error, snapshot != nil {
                        RvBanner(message: "Showing saved balances. \(error)", actionTitle: "Retry") {
                            Task { await wallet.refresh() }
                        }
                    }

                    KeySetupCard()

                    let hasLots = (snapshot?.lots ?? []).contains { $0.remaining > 0 }
                    if snapshot == nil || (wallet.balance <= 0 && !hasLots) {
                        RvEmptyState(symbol: "creditcard", title: "No Rave Tokens yet",
                                     message: "Load Rave Tokens once, then pay at any RAVERS.IN party and in the store, even offline.",
                                     actionTitle: wallet.isFrozen ? nil : "LOAD TOKENS",
                                     onAction: wallet.isFrozen ? nil : { showLoad = true })
                    } else {
                        SectionHeader("Your Rave Tokens")
                        TokensCard(onPay: { showPay = true }, onLoad: { showLoad = true })
                    }

                    if !wallet.history.isEmpty {
                        TokenHistorySection(history: wallet.history)
                    }
                }
            }
            .padding(.vertical, RvSpace.l)
            .raveTokensIntroGate()
            .fullScreenCover(isPresented: $showPay) { PayFlowView() }
            .fullScreenCover(isPresented: $showLoad) { LoadTokensView() }
        }
    }
}

// MARK: - Set up paying

/// "Set up paying on this phone": creates and registers the Secure Enclave payer key.
private struct KeySetupCard: View {
    @Environment(WalletStore.self) private var wallet
    @State private var registered: Bool?
    @State private var working = false
    @State private var alert: String?

    var body: some View {
        VStack(spacing: 0) {
            if registered != false {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            } else {
                RvCard {
                    HStack(spacing: RvSpace.m) {
                        Image(systemName: "lock.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(Rv.red)
                            .frame(width: 40, height: 40).background(Circle().fill(Rv.redTint))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Set up paying on this phone").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                            Text("A key locked inside this phone signs your payments. Face ID or your passcode confirms each one.")
                                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Spacer().frame(height: RvSpace.m)
                    RvButton("SET UP", variant: .secondary, loading: working, height: 48) { setUp() }
                }
            }
        }
        .onAppear { registered = wallet.isKeyRegistered }
        .alert("Couldn't set up", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(alert ?? "") }
    }

    private func setUp() {
        guard !working else { return }
        working = true
        Task {
            defer { working = false; registered = wallet.isKeyRegistered }
            do {
                try await wallet.ensureKey()
                await wallet.refresh()
            } catch {
                alert = (error as? LocalizedError)?.errorDescription ?? "Try again in a moment."
            }
        }
    }
}

// MARK: - Tokens card

/// What's left, when it expires, PAY and LOAD (Android TokensCard).
struct TokensCard: View {
    @Environment(WalletStore.self) private var wallet
    let onPay: () -> Void
    let onLoad: () -> Void
    @State private var keyRegistered = true

    private var isReady: Bool { keyRegistered && wallet.balance > 0 && !wallet.isFrozen }

    var body: some View {
        let groups = expiryGroups(wallet.snapshot?.lots ?? [])
        RvCard(radius: 28, glass: true) {
            if isReady {
                RvChip("READY OFFLINE", background: Rv.success.opacity(0.14), color: Rv.success)
            } else {
                RvChip("NOT READY", background: Rv.warning.opacity(0.14), color: Rv.warning)
            }
            Spacer().frame(height: RvSpace.s)
            Eyebrow(RaveTokens.wallet)
            Spacer().frame(height: RvSpace.m)
            HStack(alignment: .firstTextBaseline, spacing: RvSpace.s) {
                RaveTokenAmount(amount: wallet.balance, numberStyle: RvType.displayL, unitStyle: RvType.monoS)
                Text("left").rvStyle(RvType.monoS).foregroundStyle(Rv.textDim).accessibilityHidden(true)
            }
            .contentTransition(.numericText())
            .accessibilityElement(children: .combine)
            Text(RaveTokens.rateNote).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
            if let first = groups.first {
                Text(validityLine(first, count: groups.count)).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    .padding(.top, RvSpace.xs)
            }
            if wallet.isFrozen {
                Text(WalletMessages.forCode("WALLET_FROZEN", nil)).rvStyle(RvType.bodyS).foregroundStyle(Rv.warning)
                    .padding(.top, RvSpace.xs)
            }
            Text(RaveTokens.expiryNote).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).padding(.top, RvSpace.xs)
            if groups.count > 1 {
                Eyebrow("Expiring").padding(.top, RvSpace.m).padding(.bottom, RvSpace.xs)
                ForEach(groups, id: \.id) { g in
                    HStack {
                        Text(g.date.map { VaultFmt.longDate($0).uppercased() } ?? "").rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
                        Spacer()
                        RaveTokenAmount(amount: g.remaining, numberStyle: RvType.titleS, unitColor: Rv.textDim)
                    }
                    .padding(.vertical, RvSpace.xxs)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(RaveTokens.label(g.remaining).lowercased()) expire \(g.date.map { VaultFmt.longDate($0) } ?? "")")
                }
            }
            GlassEffectContainer(spacing: RvSpace.s) {
                HStack(spacing: RvSpace.s) {
                    RvButton("PAY", enabled: isReady, symbol: "qrcode", height: 48, action: onPay)
                    RvButton("LOAD", variant: .secondary, enabled: !wallet.isFrozen, height: 48, action: onLoad)
                }
            }
            .padding(.top, RvSpace.m)
        }
        .onAppear { keyRegistered = wallet.isKeyRegistered }
        .onChange(of: wallet.snapshot?.wallet_id) { keyRegistered = wallet.isKeyRegistered }
    }

    private struct ExpiryGroup { let id: String; let remaining: Int; let date: Date? }

    /// Unexpired tokens per expiry day, soonest first.
    private func expiryGroups(_ lots: [WalletSnapshot.Lot]) -> [ExpiryGroup] {
        let now = Date()
        let live = lots.compactMap { lot -> (WalletSnapshot.Lot, Date)? in
            guard lot.remaining > 0, let d = VaultFmt.parse(lot.expires_at), d > now else { return nil }
            return (lot, d)
        }.sorted { $0.1 < $1.1 }
        var order: [String] = []
        var sums: [String: (Int, Date)] = [:]
        for (lot, d) in live {
            let key = VaultFmt.dayKey(d)
            if sums[key] == nil { order.append(key); sums[key] = (0, d) }
            sums[key]!.0 += lot.remaining
        }
        return order.map { ExpiryGroup(id: $0, remaining: sums[$0]!.0, date: sums[$0]!.1) }
    }

    /// "All 11,400 tokens are valid until 16 Nov 2027", or "500 tokens expire 14 Feb 2027".
    private func validityLine(_ first: ExpiryGroup, count: Int) -> String {
        let date = first.date.map { VaultFmt.longDate($0) } ?? ""
        let amount = RaveTokens.label(first.remaining).lowercased()
        return count == 1 ? "All \(amount) are valid until \(date)" : "\(amount) expire \(date)"
    }
}

/// Loading placeholder shaped like the tokens card.
private struct TokensCardSkeleton: View {
    var body: some View {
        RvCard {
            RvSkeleton(radius: RvRadius.xs).frame(width: 120, height: 12)
            Spacer().frame(height: RvSpace.s)
            RvSkeleton(radius: RvRadius.xs).frame(width: 200, height: 22)
            Spacer().frame(height: RvSpace.m)
            RvSkeleton(radius: RvRadius.xs).frame(width: 160, height: 36)
            Spacer().frame(height: RvSpace.m)
            HStack(spacing: RvSpace.s) {
                RvSkeleton(radius: RvRadius.m).frame(height: 48)
                RvSkeleton(radius: RvRadius.m).frame(height: 48)
            }
        }
        .accessibilityElement().accessibilityLabel("Loading")
    }
}

// MARK: - History

/// History grouped under day headers ("SAT · 7 NOV"); rows show only the time.
private struct TokenHistorySection: View {
    let history: [WalletSnapshot.HistoryItem]

    private var days: [(key: String, items: [WalletSnapshot.HistoryItem])] {
        var order: [String] = []
        var groups: [String: [WalletSnapshot.HistoryItem]] = [:]
        for item in history {
            let key = VaultFmt.parse(item.at).map { VaultFmt.dayKey($0) } ?? ""
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.map { ($0, groups[$0]!) }
    }

    var body: some View {
        SectionHeader("History")
        ForEach(days, id: \.key) { day in
            VStack(alignment: .leading, spacing: RvSpace.s) {
                if let at = day.items.first.flatMap({ VaultFmt.parse($0.at) }) {
                    Eyebrow(VaultFmt.day(at)).accessibilityAddTraits(.isHeader)
                }
                VStack(spacing: 0) {
                    ForEach(Array(day.items.enumerated()), id: \.element.id) { i, item in
                        if i > 0 { RvDivider() }
                        TokenHistoryRow(item: item)
                    }
                }
                .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.s)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            }
        }
    }
}

private struct TokenHistoryRow: View {
    let item: WalletSnapshot.HistoryItem

    private struct Look { let label: String; let signed: Int; let color: Color; let spoken: String }

    private var look: Look {
        let amount = abs(item.amount)
        let tokens = RaveTokens.label(amount)
        let vendor = item.vendor_name
        switch item.type {
        case "topup": return Look(label: "Loaded", signed: amount, color: Rv.success, spoken: "Loaded \(tokens)")
        case "payment": return Look(label: vendor ?? "Payment", signed: -amount, color: Rv.text,
                                    spoken: "Paid \(tokens)" + (vendor.map { " at \($0)" } ?? ""))
        case "reversal": return Look(label: "Refund" + (vendor.map { " · \($0)" } ?? ""), signed: amount, color: Rv.success,
                                     spoken: "Refunded \(tokens)" + (vendor.map { " from \($0)" } ?? ""))
        case "refund":
            return Look(label: "Party cancelled · \(RaveTokens.number(amount)) \(RaveTokens.unit(amount).lowercased()) refunded",
                        signed: amount, color: Rv.success, spoken: "Refunded \(tokens) for a cancelled party")
        case "expired", "forfeit", "expiry": return Look(label: "Expired", signed: -amount, color: Rv.textDim, spoken: "\(tokens) expired")
        case "order": return Look(label: item.label ?? "Store order", signed: -amount, color: Rv.text,
                                  spoken: "Spent \(tokens)" + (item.label.map { " on \($0)" } ?? " in the store"))
        case "ticket": return Look(label: item.label ?? "Pass", signed: -amount, color: Rv.text,
                                   spoken: "Spent \(tokens)" + (item.label.map { " on \($0)" } ?? " on a pass"))
        case "admin_receipt": return Look(label: item.label ?? "Paid to RAVERS.IN", signed: -amount, color: Rv.text,
                                          spoken: "Paid \(tokens) to RAVERS.IN")
        case "test_grant": return Look(label: item.label ?? "Test tokens", signed: amount, color: Rv.success,
                                       spoken: "Got \(tokens) test tokens")
        default: return Look(label: item.label ?? item.type.capitalized, signed: item.amount, color: Rv.text,
                             spoken: "\(item.type) \(tokens)")
        }
    }

    var body: some View {
        let look = look
        let time = VaultFmt.parse(item.at).map { VaultFmt.time($0) }
        HStack(spacing: RvSpace.m) {
            VStack(alignment: .leading, spacing: 0) {
                Text(look.label).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                if let time { Text(time).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).lineLimit(1) }
            }
            Spacer(minLength: 0)
            RaveTokenAmount(amount: look.signed, color: look.color,
                            unitColor: look.color == Rv.text ? Rv.textMuted : look.color, signed: true)
        }
        .padding(.vertical, RvSpace.m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([look.spoken, time].compactMap { $0 }.joined(separator: ", "))
    }
}
