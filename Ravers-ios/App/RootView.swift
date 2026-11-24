

import SwiftUI

struct RootView: View {
    @State private var auth = AuthViewModel()

    var body: some View {
        Group {
            switch auth.step {  
            case .launching:
                LoadingScreen()

            case .email, .code:
                EmailLoginView()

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
        .alert("You're signed in", isPresented: $auth.showLoginSuccess) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Your email is verified and your profile has been saved.")
        }
    }
}

private struct AuthenticatedAppView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var vault: VaultStore

    @State private var wishlist = WishlistStore()
    @State private var matches: MatchStore
    @State private var payments: PaymentMethodStore
    @State private var tokens: GlobalTokenStore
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
        _payments = State(initialValue: PaymentMethodStore(userID: userID))
        _tokens = State(initialValue: GlobalTokenStore(userID: userID))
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
            .environment(profile)
            .environment(payments)
            .environment(tokens)
            .environment(organizer)
            .environment(wallet)
            .task { await wallet.refresh() }
            .task { await organizer.refreshRole() }
            .task { await profile.load() }
            .task { await vault.load() }
            .task { await matches.load() }
            .task {
                await GatewayCheckout.confirmPending()
                await vault.load()
                await wallet.refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await vault.load() }
                    Task { await matches.load() }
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
