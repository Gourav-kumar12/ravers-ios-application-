import SwiftUI
import UIKit

// Wallet entry points that live on other screens, one to one with Android features/wallet/TokenSurfaces.kt and
// LivePayBar.kt: the Rave Tokens row on a Vault pass, the event-detail card, the post-checkout LOAD prompt, the
// LIVE pay bar above the tab bar and the "Pay · <EVENT>" app-icon shortcut.
//
// Matching: an app `Event.id` IS the wallet `event_ref`, so an open wallet event belongs to an app event when
// `event_ref == event.id`. Tokens are one universal balance. Nothing shows while the wallet flag is off.

/// The wallet side of one app event: the user's universal balance and the open wallet event (Android `EventKicks`).
struct EventKicks: Equatable {
    let balance: Int
    let openEvent: OpenWalletEvent

    /// The user has tokens to spend.
    var canPay: Bool { balance > 0 }

    static func find(_ eventRef: String, balance: Int, openEvents: [OpenWalletEvent]) -> EventKicks? {
        openEvents.first { $0.event_ref == eventRef }.map { EventKicks(balance: balance, openEvent: $0) }
    }
}

/// The bar appears this long before the event starts.
let liveLead: TimeInterval = 2 * 3600

/// The live window: from 2 h before the start (inclusive) until the end (exclusive).
func isLiveWindow(now: Date, startsAt: Date, endsAt: Date) -> Bool {
    now >= startsAt.addingTimeInterval(-liveLead) && now < endsAt
}

/// True while `kicks`'s event is live and the user holds spendable Rave Tokens.
func canPayLive(_ kicks: EventKicks?, fallbackStart: Date, now: Date = .now) -> Bool {
    guard let kicks, kicks.canPay, let end = kicks.openEvent.endsAt else { return false }
    return isLiveWindow(now: now, startsAt: kicks.openEvent.startsAt ?? fallbackStart, endsAt: end)
}

/// The event the LIVE bar is for: one the user holds a pass for and that is inside its live window.
/// Several live at once → the one that ends soonest.
func liveEvent(heldEventIDs: Set<String>, events: [OpenWalletEvent], now: Date) -> OpenWalletEvent? {
    events.filter { heldEventIDs.contains($0.event_ref) }
        .compactMap { e -> (OpenWalletEvent, Date)? in
            guard let start = e.startsAt, let end = e.endsAt, isLiveWindow(now: now, startsAt: start, endsAt: end) else { return nil }
            return (e, end)
        }
        .min { $0.1 < $1.1 }?.0
}

/// The next instant after `now` at which `liveEvent` could change, or nil.
func nextLiveBoundary(heldEventIDs: Set<String>, events: [OpenWalletEvent], now: Date) -> Date? {
    events.filter { heldEventIDs.contains($0.event_ref) }
        .flatMap { e -> [Date] in
            guard let start = e.startsAt, let end = e.endsAt else { return [] }
            return [start.addingTimeInterval(-liveLead), end]
        }
        .filter { $0 > now }
        .min()
}

// MARK: - Pass row and prompts

/// The Rave Tokens row under a Vault pass: eyebrow + balance + PAY / LOAD.
struct PassTokensRow: View {
    let kicks: EventKicks
    let onPay: () -> Void
    let onLoad: () -> Void

    var body: some View {
        HStack(spacing: RvSpace.s) {
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                Eyebrow(RaveTokens.wallet)
                if kicks.balance > 0 {
                    RaveTokenAmount(amount: kicks.balance)
                } else {
                    Text("Skip the bar queue").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if kicks.canPay {
                RvButton("PAY", height: RvSpace.touch, action: onPay).frame(maxWidth: 120)
            }
            if GatewayConfig.tokenLoadsShown {
                RvButton("LOAD", variant: .secondary, symbol: "plus", height: RvSpace.touch, action: onLoad).frame(maxWidth: 120)
            }
        }
    }
}

/// Event detail (open wallet event, no tokens yet) and booking success: invite a LOAD.
struct LoadTokensPromptCard: View {
    var message = "Load Rave Tokens — skip the bar queue"
    let onLoad: () -> Void

    var body: some View {
        // Nothing to invite while the server has token loads switched off.
        if GatewayConfig.tokenLoadsShown {
            RvCard {
                VStack(alignment: .leading, spacing: RvSpace.m) {
                    VStack(alignment: .leading, spacing: RvSpace.xs) {
                        Eyebrow(RaveTokens.wallet, color: Rv.red)
                        Text(message).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                        Text("\(RaveTokens.rateNote) · \(RaveTokens.expiryNote)").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    }
                    .accessibilityElement(children: .combine)
                    RvButton("LOAD TOKENS", variant: .secondary, symbol: "plus", height: RvSpace.touch, action: onLoad)
                }
            }
        }
    }
}

// MARK: - LIVE pay bar

/// Screens that hide the LIVE bar while they are up (Android: Pay, the till, take payment, check-in, the party editor).
@MainActor
@Observable
final class LivePayBarHider {
    static let shared = LivePayBarHider()
    private(set) var count = 0
    var isHidden: Bool { count > 0 }
    func push() { count += 1 }
    func pop() { count = max(0, count - 1) }
}

extension View {
    /// Hides the LIVE pay bar while this screen is on screen.
    func hidesLivePayBar() -> some View {
        onAppear { LivePayBarHider.shared.push() }
            .onDisappear { LivePayBarHider.shared.pop() }
    }
}

/// Shared LIVE-bar state: the clock reading the bar is chosen at, and whether Pay was asked for.
@MainActor
@Observable
final class LivePayModel {
    static let shared = LivePayModel()
    var now = Date()
    var showPay = false
}

@MainActor
private func currentLiveEvent(wallet: WalletStore, vault: VaultStore, now: Date) -> OpenWalletEvent? {
    guard wallet.isEnabled, wallet.balance > 0 else { return nil }
    let held = Set(vault.tickets.filter(\.isActive).map(\.event.id))
    return liveEvent(heldEventIDs: held, events: wallet.openEvents, now: now)
}

/// Runs once at the tab view: keeps the LIVE clock at the next window edge, publishes the "Pay · <EVENT>"
/// quick action, opens Pay from the bar or the quick action.
private struct LivePayHost: ViewModifier {
    @Environment(WalletStore.self) private var wallet
    @Environment(VaultStore.self) private var vault
    @Environment(\.scenePhase) private var scenePhase
    @Bindable private var model = LivePayModel.shared
    private var shortcut = PayShortcut.shared

    private struct TaskKey: Equatable { let held: Set<String>; let events: [OpenWalletEvent]; let active: Bool }

    func body(content: Content) -> some View {
        let held = Set(vault.tickets.filter(\.isActive).map(\.event.id))
        let live = currentLiveEvent(wallet: wallet, vault: vault, now: model.now)
        content
            // Re-evaluated at the next window edge and on every return to the app, not on a polling timer.
            .task(id: TaskKey(held: held, events: wallet.openEvents, active: scenePhase == .active)) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    model.now = Date()
                    guard let next = nextLiveBoundary(heldEventIDs: held, events: wallet.openEvents, now: model.now) else { break }
                    try? await Task.sleep(for: .seconds(min(max(next.timeIntervalSince(model.now), 1), 3600)))
                }
            }
            .onChange(of: live?.eid, initial: true) { _, _ in PayShortcut.publish(live) }
            .onChange(of: shortcut.pending, initial: true) { _, pending in
                // Quick action: open Pay once the wallet is visible; drop it if the wallet is off.
                guard pending else { return }
                shortcut.pending = false
                if wallet.isEnabled { model.showPay = true }
            }
            .onDisappear { PayShortcut.publish(nil) }
            .fullScreenCover(isPresented: $model.showPay) { PayFlowView() }
    }
}

extension View {
    /// The LIVE pay host (once, on the tab view).
    func livePayHost() -> some View { modifier(LivePayHost()) }

    /// The LIVE pay bar just above the tab bar (on each tab's root, so pushed screens keep it, like Android).
    func livePayBarInset() -> some View { safeAreaInset(edge: .bottom, spacing: 0) { LivePayBar() } }
}

/// The LIVE pay bar, shown just above the tab bar while a held pass's event is live and the user has tokens.
struct LivePayBar: View {
    @Environment(WalletStore.self) private var wallet
    @Environment(VaultStore.self) private var vault
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var hider = LivePayBarHider.shared
    private var model = LivePayModel.shared

    var body: some View {
        let live = currentLiveEvent(wallet: wallet, vault: vault, now: model.now)
        Group {
            if let live, !hider.isHidden {
                content(live)
                    .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: live?.eid)
        .animation(.easeOut(duration: 0.2), value: hider.isHidden)
    }

    private func content(_ event: OpenWalletEvent) -> some View {
        Button { model.showPay = true } label: {
            HStack(spacing: RvSpace.m) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: RvSpace.xs) {
                        LiveDot()
                        Text("LIVE").rvStyle(RvType.eyebrow).foregroundStyle(Rv.onRed).lineLimit(1)
                    }
                    Text(event.name).rvStyle(RvType.titleS).foregroundStyle(Rv.onRed).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                RaveTokenAmount(amount: wallet.balance, color: Rv.onRed, unitColor: Rv.onRed)
                Text("PAY ›").rvStyle(RvType.button).foregroundStyle(Rv.onRed).lineLimit(1)
            }
            .padding(.horizontal, RvSpace.l)
            .frame(height: 56)
            .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.redCTA))
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pay with \(RaveTokens.name) at \(event.name), \(RaveTokens.label(wallet.balance)) left")
        .accessibilityAddTraits(.isButton)
        .padding(.horizontal, RvSpace.gutter)
        .padding(.bottom, RvSpace.xs)
    }
}

/// The pulsing live dot; holds still under reduced motion.
private struct LiveDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var dim = false
    var body: some View {
        Circle().fill(Rv.onRed).frame(width: RvSpace.s, height: RvSpace.s)
            .opacity(reduced ? 1 : (dim ? 0.35 : 1))
            .onAppear {
                guard !reduced else { return }
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - "Pay · <EVENT>" quick action (Android A6 app-icon shortcut)

@MainActor
@Observable
final class PayShortcut {
    static let shared = PayShortcut()
    static let type = "in.ravers.wallet_pay"
    /// Set when the quick action was used; the LIVE bar opens Pay and clears it.
    var pending = false

    /// Publishes "Pay · <EVENT>" while `event` is live; removes it otherwise. Safe to call any time.
    static func publish(_ event: OpenWalletEvent?) {
        UIApplication.shared.shortcutItems = event.map { e in
            [UIApplicationShortcutItem(type: type, localizedTitle: "Pay · \(e.name)", localizedSubtitle: nil,
                                       icon: UIApplicationShortcutIcon(systemImageName: "qrcode"))]
        } ?? []
    }

    func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type == Self.type else { return false }
        pending = true
        return true
    }
}

/// Receives Home Screen quick actions (cold launch and while running) for the SwiftUI app.
final class RaversAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { Task { @MainActor in _ = PayShortcut.shared.handle(item) } }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = RaversSceneDelegate.self
        return config
    }
}

final class RaversSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in completionHandler(PayShortcut.shared.handle(shortcutItem)) }
    }
}
