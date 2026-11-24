import SwiftUI

struct TokenReceiveView: View {
    @Environment(TokenWalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let transport: TokenNearbyTransport
    @State private var error: String?
    var body: some View {
        NavigationStack {
            ZStack {
                Color.rvBackground.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 22) {
                        RaversTokenIcon(size: 64)
                        Text(store.identity?.display_name ?? "Your Receive QR")
                            .font(.rvDisplay(25)).foregroundStyle(Color.rvText).multilineTextAlignment(.center)
                        if let qr = store.receiveQR, let image = TokenQRCode.image(qr) {
                            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                                .padding(20).frame(maxWidth: 300).background(.white, in: RoundedRectangle(cornerRadius: 20))
                                .accessibilityLabel("Your personal Ravers Receive QR code")
                            ShareLink(item: Image(uiImage: image), preview: SharePreview("Receive Ravers tokens", image: Image(uiImage: image))) {
                                Label("Share my QR", systemImage: "square.and.arrow.up")
                            }.foregroundStyle(Color.rvText)
                            ShareLink("Share Receive code", item: qr).font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                        }
                        Text(receiveStatus).font(.rvBody(14)).foregroundStyle(Color.rvText).multilineTextAlignment(.center)
                        if let error { Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvRed) }
                        if let id = transport.lastReceivedID {
                            NavigationLink("View received transfer") { TokenTransferReceiptView(transferID: id) }
                                .buttonStyle(.borderedProminent).tint(.rvRedDeep)
                        }
                        Text("Your QR is saved in Ravers. Keep this screen open with Bluetooth on to receive nearby. Received tokens stay linked to their original event.")
                            .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center)
                    }.padding(24).frame(maxWidth: 440)
                }
            }
            .navigationTitle("My Receive QR").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .tint(.rvRed)
            .task { start() }
            .onDisappear { transport.stopReceiving() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { start() } else { transport.stopReceiving() } }
        }
    }
    private var receiveStatus: String {
        if let id = transport.lastReceivedID, let entry = store.entry(id) {
            if entry.state == .confirmed { return "Tokens received and verified." }
            if entry.state == .rejected { return entry.reason ?? "This incoming transfer was rejected." }
        }
        return transport.status
    }
    private func start() { do { try transport.startReceiving(); error = nil } catch { self.error = error.localizedDescription } }
}

struct TokenPrepareView: View {
    @Environment(TokenWalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let wallet: TokenAccount
    @State private var amount = ""
    @State private var error: String?
    @FocusState private var amountFocused: Bool
    var body: some View {
        NavigationStack {
            ZStack {
                Color.rvBackground.ignoresSafeArea()
                ScrollView {
                  VStack(alignment: .leading, spacing: 20) {
                    Text(wallet.event_name).font(.rvDisplay(24)).foregroundStyle(Color.rvText)
                    Text("Available online: \(wallet.available()) tokens").foregroundStyle(Color.rvTextMuted)
                    TextField("Tokens to prepare", text: $amount).keyboardType(.numberPad)
                        .focused($amountFocused)
                        .font(.brand(size: 30, weight: .bold)).padding(18).background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityIdentifier("tokenPrepareAmount")
                    Text("This moves tokens into a device-specific offline allowance. Unused funds stay reserved until its redemption period ends. They remain subject to event expiry.")
                        .font(.rvBody(14)).foregroundStyle(Color.rvTextMuted)
                    if let error { Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvRed) }
                    Button {
                        Task {
                            do { try await store.prepareOffline(walletID: wallet.id, amountText: amount); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    } label: {
                        HStack { if store.isPreparing { ProgressView().tint(.rvText) }; Text("Prepare tokens").bold() }
                            .frame(maxWidth: .infinity).frame(height: 54).background(Color.rvRedDeep, in: RoundedRectangle(cornerRadius: 16))
                    }.foregroundStyle(Color.rvText).disabled(store.isPreparing || store.isLoading || amount.isEmpty)
                  }.padding(24).frame(maxWidth: 440)
                }.scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("Prepare for offline").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(store.isPreparing) } }
            .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { amountFocused = false } } }
            .interactiveDismissDisabled(store.isPreparing)
            .tint(.rvRed)
        }
    }
}

struct TokenSendView: View {
    @Environment(TokenWalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let recipient: TokenDocument
    let transport: TokenNearbyTransport
    @State private var walletID = ""
    @State private var amount = ""
    @State private var error: String?
    @State private var submitting = false
    @State private var result: ReceiptSelection?
    @State private var outgoingID: String?
    @State private var closeAfterReceipt = false
    @FocusState private var amountFocused: Bool
    private struct ReceiptSelection: Identifiable { let id: String }
    private var receiver: TokenIdentity? { try? recipient.value(TokenIdentity.self) }
    private var activeWallets: [TokenAccount] { store.wallets.filter { $0.expires_at > .now } }
    var body: some View {
        ZStack {
            Color.rvBackground.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SEND TO").font(.rvMono(12)).tracking(1).foregroundStyle(Color.rvTextMuted)
                        Text(receiver?.display_name ?? "Receiver").font(.rvDisplay(28)).foregroundStyle(Color.rvText)
                        Text("Verify this name with the person receiving.").font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                    }
                    if activeWallets.isEmpty {
                        Text("You need an active event token wallet to send tokens.").foregroundStyle(Color.rvTextMuted)
                    } else {
                        Picker("Event wallet", selection: $walletID) {
                            ForEach(activeWallets) { wallet in Text("\(wallet.event_name) · \(wallet.kind == "demo" ? "Demo" : wallet.kind == "ticket" ? "Ticket" : "Received")").tag(wallet.id) }
                        }.tint(.rvText).pickerStyle(.menu).disabled(outgoingID != nil || submitting)
                        Text("Ready offline: \(store.offlineAvailable(walletID: walletID)) tokens")
                            .font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
                        TextField("0", text: $amount).keyboardType(.numberPad)
                            .focused($amountFocused)
                            .font(.brand(size: 52, weight: .bold)).foregroundStyle(Color.rvText)
                            .padding(20).background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 20))
                            .accessibilityLabel("Token amount").accessibilityIdentifier("tokenSendAmount")
                            .disabled(outgoingID != nil || submitting)
                        Text("Tokens, not rupees. This payment stays tied to the selected event. Keep the receiver's Receive screen open nearby.")
                            .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                        if submitting { ProgressView(transport.status).tint(.rvRed).foregroundStyle(Color.rvTextMuted) }
                        if let error { Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvRed) }
                        Button(action: send) {
                            Label(submitting ? "Sending…" : outgoingID == nil ? "Send tokens" : "Retry or view receipt", systemImage: "arrow.up.right")
                                .font(.brand(.headline)).frame(maxWidth: .infinity).frame(height: 56)
                                .foregroundStyle(Color.rvText).background(Color.rvRedDeep, in: RoundedRectangle(cornerRadius: 16))
                        }.disabled(submitting || amount.isEmpty || walletID.isEmpty || store.isLoading)
                            .accessibilityIdentifier("tokenSendConfirm")
                    }
                }.padding(24).frame(maxWidth: 440)
            }.scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("Send tokens").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { amountFocused = false } } }
        .onAppear { if walletID.isEmpty { walletID = activeWallets.first?.id ?? "" } }
        .onDisappear { transport.stop() }
        .onChange(of: outgoingID.flatMap { store.entry($0)?.state }) { _, state in
            if state == .confirmed, let outgoingID, result == nil { result = ReceiptSelection(id: outgoingID) }
        }
        .fullScreenCover(item: $result, onDismiss: { if closeAfterReceipt { dismiss() } }) { selection in
            NavigationStack {
                TokenTransferReceiptView(transferID: selection.id)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { closeAfterReceipt = true; result = nil } } }
            }.tint(.rvRed)
        }
    }
    private func send() {
        guard !submitting, let receiver else { return }
        amountFocused = false
        submitting = true; error = nil
        Task { @MainActor in
            defer { submitting = false }
            do {
                let packet: TokenPacket
                if let outgoingID, let existing = store.entry(outgoingID) {
                    if existing.state != .prepared {
                        result = ReceiptSelection(id: outgoingID)
                        return
                    }
                    packet = existing.packet
                } else {
                    // Reject unsupported simulator delivery before reserving a debit.
                    try TokenNearbyTransport.requirePhysicalDevice()
                    packet = try store.preparePayment(recipient: recipient, walletID: walletID, amountText: amount)
                    outgoingID = try packet.payment().id
                }
                let id = try await transport.send(packet, to: receiver)
                result = ReceiptSelection(id: id)
                await store.load()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct TokenTransferReceiptView: View {
    @Environment(TokenWalletStore.self) private var store
    let transferID: String
    private var entry: TokenLocalTransfer? { store.entry(transferID) }
    private var payment: TokenPayment? { try? entry?.packet.payment() }
    private var confirmed: Bool { entry?.state == .confirmed }
    private var rejected: Bool { entry?.state == .rejected }
    private var title: String {
        if confirmed { return store.isDemo ? "Demo transfer complete" : "Transfer successful" }
        if rejected { return "Transfer rejected" }
        return entry?.state == .prepared ? "Delivery unconfirmed" : "Pending verification"
    }
    var body: some View {
        ZStack {
            Color.rvBackground.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 24) {
                    if store.isDemo {
                        Text("DEMO · LOCAL TEST ONLY").font(.rvMono(11)).foregroundStyle(Color.orange)
                    }
                    Image(systemName: confirmed ? "checkmark.circle.fill" : rejected ? "xmark.circle.fill" : "clock.fill")
                        .font(.brand(size: 82, weight: .medium))
                        .foregroundStyle(confirmed ? Color.green : rejected ? Color.rvRed : Color.orange)
                        .padding(.top, 36)
                    Text(title).font(.rvDisplay(28)).foregroundStyle(Color.rvText).multilineTextAlignment(.center)
                    if let payment, let entry {
                        Text("\(payment.amount.formatted()) tokens").font(.brand(size: 38, weight: .bold)).foregroundStyle(Color.rvText)
                        let outgoing = payment.sender_id == store.userID
                        let person = try? (outgoing ? entry.packet.recipient : entry.packet.sender).value(TokenIdentity.self)
                        Text("\(outgoing ? "To" : "From") \(person?.display_name ?? "Ravers member")")
                            .font(.brand(.headline)).foregroundStyle(Color.rvText)
                        Text(store.wallets.first(where: { $0.event_id == payment.event_id })?.event_name ?? payment.event_id)
                            .font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
                        Text(confirmed ? (store.isDemo ? "The signed demo exchange was saved locally. No Supabase payment or real balance changed."
                                          : "Verified and saved. Both wallets reflect this transfer after syncing.")
                             : rejected ? (entry.reason ?? "This offline transfer couldn't be settled.")
                             : entry.state == .prepared ? "Delivery was not confirmed. The amount stays reserved. Retry the same recipient and amount, or check status before creating another payment."
                             : "The receiver saved the payment. Tokens remain pending and cannot be spent until verification completes online.")
                            .font(.rvBody(15)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center)
                        VStack(spacing: 8) {
                            Text("TRANSFER REFERENCE").font(.rvMono(10)).tracking(1)
                            Text(transferID).font(.brand(size: 11, design: .monospaced)).textSelection(.enabled)
                            Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.brand(.footnote))
                        }.foregroundStyle(Color.rvTextMuted).padding(.top, 12)
                    }
                    if !confirmed && !rejected {
                        Button("Check status") { Task { await store.load() } }
                            .buttonStyle(.borderedProminent).tint(.rvRedDeep).disabled(store.isLoading)
                        if let error = store.errorMessage { Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center) }
                    }
                }.padding(24).frame(maxWidth: 440)
            }
        }
        .navigationTitle("Transfer receipt").navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: confirmed)
        .animation(.easeOut(duration: 0.25), value: confirmed)
        .task { await store.load() }
    }
}
