

import SwiftUI

struct RootView: View {
    @State private var auth = AuthViewModel()
    @State private var showJailbreakWarning = false
    /// First launch shows the two welcome pages before sign-up; once seen (or skipped) never again.
    @AppStorage("onboarding.seen") private var onboardingSeen = false

    var body: some View {
        Group {
            switch auth.step {
            case .launching:
                LoadingScreen()

            case .email, .code:
                if onboardingSeen {
                    EmailLoginView()
                        .transition(.opacity)
                } else {
                    OnboardingView {
                        withAnimation(.easeInOut(duration: 0.35)) { onboardingSeen = true }
                    }
                    .transition(.opacity)
                }

            case .signedIn:
                if let userID = auth.userID {
                    AuthenticatedAppView(userID: userID)
                        .id(userID)
                }
            }
        }
        .overlay { IntroVideoGate() }
        .environment(auth)
        .task { await auth.start() }
        .task {
            #if !DEBUG
            if JailbreakDetector.isJailbroken { showJailbreakWarning = true }
            #endif
        }
        .alert("You're signed in", isPresented: $auth.showLoginSuccess) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Your email is verified and your profile has been saved.")
        }
        .alert("Security Warning", isPresented: $showJailbreakWarning) {
            Button("Continue Anyway", role: .cancel) { }
        } message: {
            Text("This device appears to be jailbroken. Keychain and payment security may be weaker than expected. Proceed with caution.")
        }
    }
}

private struct AuthenticatedAppView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var vault: VaultStore

    @State private var wishlist = WishlistStore()
    @State private var matches: MatchStore
    @State private var nearby: NearbyPartnerService
    @State private var squads: SquadStore
    @State private var payments: PaymentMethodStore
    @State private var profile = ProfileViewModel()
    @State private var organizer = OrganizerStore()
    @State private var wallet: WalletStore
    @State private var ageGate: AgeGateStore
    @Environment(AuthViewModel.self) private var auth

    init(userID: UUID) {
        _ageGate = State(initialValue: AgeGateStore(userID: userID))
        _wallet = State(initialValue: WalletStore(userID: userID))
        PartyBookmarks.shared.use(userID: userID)
        _vault = State(initialValue: VaultStore(userID: userID))
        _matches = State(initialValue: MatchStore(userID: userID))
        let nearby = NearbyPartnerService(userID: userID)
        _nearby = State(initialValue: nearby)
        // Offline Groups prove the same identity as Nearby Partner (one key per account on this phone).
        _squads = State(initialValue: SquadStore(userID: userID, identity: nearby.signer))
        _payments = State(initialValue: PaymentMethodStore(userID: userID))
    }

    var body: some View {
        // 18+ gate before anything else (the server also enforces it for Partner).
        if ageGate.state != .adult {
            AgeGateView(store: ageGate, onSignOut: { Task { await auth.signOut() } })
                .task { await ageGate.refresh() }
        } else {
            app.task { await ageGate.refresh() }
        }
    }

    private var app: some View {
        MainTabView()
            .environment(vault)
            .environment(wishlist)
            .environment(matches)
            .environment(nearby)
            .environment(squads)
            .environment(profile)
            .environment(payments)
            .environment(organizer)
            .environment(wallet)
            .task { await wallet.refresh() }
            .task { await organizer.refreshRole() }
            .task { await profile.load() }
            .task { await vault.load() }
            .task { matches.attach(nearby); await matches.load(); await matches.syncNearby() }
            .task { squads.setActive(scenePhase == .active); await squads.run() }
            .task {
                await GatewayCheckout.confirmPending()
                await vault.load()
                await wallet.refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                nearby.setActive(phase == .active)
                squads.setActive(phase == .active)
                if phase == .active {
                    Task { await vault.load() }
                    Task { await matches.load(); await matches.syncNearby() }
                    Task { await wallet.refresh() }
                }
            }
            .onOpenURL { url in
                // raverse://payment-return?order_id=<uuid> — Cashfree redirect after checkout
                if url.scheme == "raverse", url.host == "payment-return" {
                    Task { await wallet.refresh() }
                }
            }
    }
}

#Preview {
    RootView()
}
