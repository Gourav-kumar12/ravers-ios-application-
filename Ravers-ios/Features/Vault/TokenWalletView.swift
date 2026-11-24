import SwiftUI

struct RaversTokenIcon: View {
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.rvSurface, Color.rvRedDeep.opacity(0.45), Color.rvBackground],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Circle()
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.rvText.opacity(0.65), location: 0),
                            .init(color: Color.rvRed.opacity(0.8), location: 0.32),
                            .init(color: Color.rvRedDeep.opacity(0.3), location: 0.65),
                            .init(color: Color.rvText.opacity(0.3), location: 1)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: max(0.75, size * 0.02)
                )
            Circle()
                .inset(by: size * 0.09)
                .strokeBorder(Color.rvText.opacity(0.08), lineWidth: 0.5)

            // The paired A/V triangles from the Raverse wordmark, drawn as
            // vectors so the brand mark stays crisp at every wallet size.
            RaversTokenBrandMark()
                .fill(
                    LinearGradient(
                        colors: [Color.rvText, Color.rvText.opacity(0.8)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: size * 0.59, height: size * 0.34)
                .shadow(color: Color.rvRed.opacity(0.35), radius: size * 0.1)
        }
        .frame(width: size, height: size)
        .shadow(color: .rvRed.opacity(0.2), radius: size * 0.18, x: 0, y: 2)
        .accessibilityHidden(true)
    }
}

private struct RaversTokenBrandMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.56, y: rect.maxY))
        path.closeSubpath()

        path.move(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.72, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct TokenWalletView: View {
    @Environment(TokenWalletStore.self) private var liveStore
    #if DEBUG
    @Environment(ProfileViewModel.self) private var profile
    @AppStorage("ravers.token-demo-enabled") private var demoEnabled = true
    @State private var demoStore: TokenWalletStore?
    @State private var demoBusy = false
    @State private var demoError: String?
    #endif

    var body: some View {
        #if DEBUG
        Group {
            if demoEnabled {
                if let demoStore {
                    TokenWalletContentView().environment(demoStore).id(ObjectIdentifier(demoStore))
                } else {
                    ZStack {
                        Color.rvBackground.ignoresSafeArea()
                        ProgressView("Preparing demo wallet…").tint(.rvRed).foregroundStyle(Color.rvText)
                    }
                }
            } else { TokenWalletContentView().environment(liveStore).id(ObjectIdentifier(liveStore)) }
        }
        .navigationTitle("Ravers Tokens").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Use 200-token demo") { Task { await activateDemo() } }
                    Button("Use live wallet") { demoEnabled = false; demoStore = nil }
                } label: { Label("Wallet mode", systemImage: "flask") }
                .disabled(demoBusy)
            }
        }
        .task { if demoEnabled && demoStore == nil { await activateDemo() } }
        .alert("Demo wallet", isPresented: Binding(get: { demoError != nil }, set: { if !$0 { demoError = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(demoError ?? "") }
        #else
        TokenWalletContentView()
        #endif
    }

    #if DEBUG
    private func activateDemo() async {
        guard !demoBusy else { return }
        demoBusy = true
        defer { demoBusy = false }
        do {
            let demo = try TokenDemoWalletService.makeStore(userID: liveStore.userID, displayName: profile.profile?.displayName ?? "Demo Raver")
            try await demo.addDemoTokens()
            if let wallet = demo.wallets.first(where: { $0.kind == "demo" }), wallet.available() >= 200,
               demo.offlineAvailable(walletID: wallet.id) < 200 {
                try await demo.prepareOffline(walletID: wallet.id, amountText: "200")
            }
            demoStore = demo; demoEnabled = true
        } catch { demoError = error.localizedDescription; demoEnabled = false }
    }
    #endif
}

private struct TokenWalletContentView: View {
    @Environment(TokenWalletStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var transport: TokenNearbyTransport?
    @State private var showScanner = false
    @State private var showReceive = false
    @State private var showSend = false
    @State private var recipient: TokenDocument?
    @State private var preparingWallet: TokenAccount?
    @State private var clock = Date.now
    private var nextExpiry: Date? {
        let dates = store.wallets.map(\.expires_at) + store.journal.snapshot.allowances.compactMap {
            $0.value.map { Date(timeIntervalSince1970: Double($0.expires_at)) }
        }
        return dates.filter { $0 > clock }.min()
    }

    var body: some View {
        ZStack {
            Color.rvBackground.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if store.isDemo {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("DEMO WALLET · LOCAL TEST").font(.rvMono(11)).tracking(0.8).foregroundStyle(Color.orange)
                            Text("200 test tokens to try sharing. Both phones must use Demo mode. These credits have no real value and do not change Supabase balances.")
                                .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 14))
                    }
                    HStack(spacing: 14) {
                        RaversTokenIcon(size: 56)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("YOUR EVENT TOKENS").font(.rvDisplay(23)).foregroundStyle(Color.rvText)
                            Text("Scan. Share. Keep the night moving.").font(.rvBody(13)).foregroundStyle(Color.rvTextMuted)
                        }
                    }
                    HStack(spacing: 12) {
                        Button { recipient = nil; showScanner = true } label: {
                            Label("Scan & Pay", systemImage: "qrcode.viewfinder")
                                .font(.brand(size: 15, weight: .bold)).frame(maxWidth: .infinity).frame(height: 54)
                                .foregroundStyle(Color.rvText).background(Color.rvRedDeep, in: RoundedRectangle(cornerRadius: 16))
                        }.accessibilityIdentifier("tokenScanPay")
                        Button { showReceive = true } label: {
                            Label("Receive", systemImage: "qrcode")
                                .font(.brand(size: 15, weight: .bold)).frame(maxWidth: .infinity).frame(height: 54)
                                .foregroundStyle(Color.rvText).background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.rvBorder))
                        }.accessibilityIdentifier("tokenReceive")
                    }
                    .buttonStyle(.plain)
                    .disabled(store.identity == nil || transport == nil)
                    if store.isLoading { ProgressView("Syncing tokens…").tint(.rvRed).foregroundStyle(Color.rvTextMuted) }
                    if let error = store.errorMessage {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                            Button("Retry wallet sync") { Task { await store.load() } }.foregroundStyle(Color.rvRed)
                        }
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        Text("EVENT WALLETS").font(.rvMono(12)).tracking(1).foregroundStyle(Color.rvTextMuted)
                        if store.wallets.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                Text("No event tokens yet").font(.brand(.headline)).foregroundStyle(Color.rvText)
                                Text("Tokens appear after an eligible event ticket's payment is confirmed. Each event has its own balance and expiry.")
                                    .font(.rvBody(14)).foregroundStyle(Color.rvTextMuted)
                            }.padding(.vertical, 14)
                        }
                        ForEach(store.wallets) { wallet in
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(wallet.event_name).font(.brand(size: 18, weight: .bold)).foregroundStyle(Color.rvText)
                                        Text(wallet.kind == "demo" ? "Demo credits" : wallet.kind == "ticket" ? "Ticket tokens" : "Received tokens · this event only")
                                            .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                                    }
                                    Spacer()
                                    if wallet.expires_at <= .now { Text("EXPIRED").font(.rvMono(10)).foregroundStyle(Color.rvRed) }
                                }
                                HStack {
                                    walletValue("Available online", amount: wallet.available())
                                    Spacer()
                                    walletValue("Ready offline", amount: store.offlineAvailable(walletID: wallet.id))
                                }
                                Text("Expires \(wallet.expires_at.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                                if wallet.available() > 0 {
                                    Button("Prepare offline tokens") { preparingWallet = wallet }
                                        .font(.brand(.subheadline).bold()).foregroundStyle(Color.rvRed)
                                        .disabled(store.isLoading || store.isPreparing)
                                }
                            }
                            .padding(18).background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 20))
                            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.rvBorder))
                        }
                    }
                    history
                    Text("Offline receipts stay pending until verified. Pending incoming tokens cannot be spent. Keep both apps open during nearby transfers.")
                        .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                }.padding(20).frame(maxWidth: 440)
            }
        }
        .refreshable { await store.load() }
        .navigationTitle("Ravers Tokens")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(Color.rvBackground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .tint(.rvRed)
        .task {
            if transport == nil { transport = TokenNearbyTransport(store: store) }
            await store.load()
        }
        .task(id: nextExpiry) {
            guard let expiry = nextExpiry else { return }
            do { try await Task.sleep(for: .seconds(max(0.1, expiry.timeIntervalSinceNow))) }
            catch { return }
            clock = .now
            await store.load()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.load() } }
            else { transport?.stop() }
        }
        .sheet(isPresented: $showScanner, onDismiss: { if recipient != nil { showSend = true } }) {
            TokenScanSheet { code in
                let (document, _) = try store.recipient(from: code)
                recipient = document; showScanner = false
            }
        }
        .sheet(isPresented: $showReceive) {
            if let transport { TokenReceiveView(transport: transport) }
        }
        .sheet(item: $preparingWallet) { wallet in TokenPrepareView(wallet: wallet) }
        .navigationDestination(isPresented: $showSend) {
            if let recipient, let transport { TokenSendView(recipient: recipient, transport: transport) }
        }
    }

    private func walletValue(_ label: String, amount: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(amount.formatted()).font(.brand(size: 24, weight: .bold)).foregroundStyle(Color.rvText)
            Text(label).font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
        }
    }
    private var history: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("ACTIVITY").font(.rvMono(12)).tracking(1).foregroundStyle(Color.rvTextMuted)
            if store.transfers.isEmpty && store.journal.snapshot.transfers.isEmpty {
                Text("Your sent and received tokens will appear here.").font(.rvBody(14)).foregroundStyle(Color.rvTextMuted)
            }
            ForEach(store.transfers) { entry in
                if let payment = try? entry.packet.payment() {
                    NavigationLink { TokenTransferReceiptView(transferID: entry.id) } label: {
                        TokenHistoryRow(amount: payment.amount, outgoing: payment.sender_id == store.userID,
                                        status: entry.state.rawValue, date: entry.createdAt)
                    }.buttonStyle(.plain)
                }
            }
            ForEach(store.journal.snapshot.transfers.filter { saved in !store.transfers.contains(where: { $0.id == saved.id }) }) { entry in
                TokenHistoryRow(amount: entry.amount, outgoing: entry.sender_id == store.userID, status: entry.status, date: entry.created_at)
            }
        }
    }
}

private struct TokenHistoryRow: View {
    let amount: Int
    let outgoing: Bool
    let status: String
    let date: Date
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: outgoing ? "arrow.up.right" : "arrow.down.left")
                .foregroundStyle(Color.rvRed).frame(width: 36, height: 36).background(Color.rvSurface, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(outgoing ? "Sent tokens" : "Received tokens").font(.brand(.subheadline).bold()).foregroundStyle(Color.rvText)
                Text(status == "confirmed" ? "Confirmed" : status == "rejected" ? "Rejected" : status == "prepared" ? "Delivery unconfirmed" : "Pending verification")
                    .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.brand(.caption2)).foregroundStyle(Color.rvTextMuted)
            }
            Spacer()
            Text("\(outgoing ? "−" : "+")\(amount)").font(.brand(.headline)).foregroundStyle(Color.rvText)
        }
    }
}
