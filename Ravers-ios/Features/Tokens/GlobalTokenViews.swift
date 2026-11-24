import SwiftUI

struct GlobalTokenWalletView: View {
    @Environment(GlobalTokenStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var error: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 14) {
                    RaversTokenIcon(size: 54)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(store.available.formatted()) TOKENS").font(.brand(.title2).bold())
                        Text("Available across Raverse").font(.brand(.subheadline)).foregroundStyle(Color.rvTextMuted)
                    }
                }
                if let account = store.snapshot?.account, account.reserved > 0 {
                    Text("\(account.reserved) tokens reserved in payment QRs. Your total balance is \(account.balance).")
                        .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                }
                HStack(spacing: 16) {
                    NavigationLink { GlobalTokenTopupView() } label: { Label("Add tokens", systemImage: "plus.circle") }
                    NavigationLink { GlobalTokenSendView() } label: { Label("Send", systemImage: "qrcode") }
                }.buttonStyle(.borderedProminent).tint(.rvRedDeep)
               
                if let message = store.errorMessage { walletError(message) }
                if store.isLoading { ProgressView("Updating wallet…") }
                if let account = store.snapshot?.account {
                    VStack(spacing: 10) {
                        total("Added", account.total_added)
                        total("Sent", account.total_sent)
                        total("Received", account.total_received)
                        total("Spent on purchases", account.total_spent)
                    }.font(.brand(.subheadline))
                }
                let pending = store.snapshot?.payments.filter { $0.sender_id == store.userID && $0.status == "pending" } ?? []
                if !pending.isEmpty {
                    Text("PAYMENT QRs").font(.brand(.headline))
                    ForEach(pending) { payment in
                        NavigationLink { GlobalTokenPaymentView(paymentID: payment.id) } label: {
                            HStack { Label("\(payment.amount) tokens", systemImage: "qrcode"); Spacer(); Text("Pending").font(.brand(.caption)); Image(systemName: "chevron.right") }
                        }
                        Divider()
                    }
                }
                let topups = store.snapshot?.topups ?? []
                if !topups.isEmpty {
                    Text("TOP-UPS").font(.brand(.headline))
                    ForEach(topups) { topup in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text("+\(topup.amount) tokens"); Spacer(); Text(topup.status.capitalized).font(.brand(.caption)) }
                            Text(topup.id.uuidString).font(.brand(.caption2).monospacedDigit()).textSelection(.enabled).foregroundStyle(Color.rvTextMuted)
                            if topup.status == "pending", let url = topup.checkout_url, url.scheme == "https" {
                                Button("Continue payment") { openURL(url) }
                            } else if topup.status == "pending", topup.funding_source != "gateway" {
                                Button("Cancel request") { Task { do { try await store.cancelTopup(topup.id) } catch { self.error = error.localizedDescription } } }
                                    .disabled(store.isBusy)
                            }
                        }
                        Divider()
                    }
                }
                Text("ACTIVITY").font(.brand(.headline))
                if store.snapshot?.ledger.isEmpty != false { Text("Your confirmed transactions will appear here.").foregroundStyle(Color.rvTextMuted) }
                ForEach(store.snapshot?.ledger ?? []) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.kind == "purchase" ? "Purchase" : entry.kind.capitalized)
                            Spacer()
                            Text("\(entry.amount > 0 ? "+" : "")\(entry.amount) tokens").bold()
                        }
                        Text("Balance after: \(entry.balance_after)").font(.brand(.caption)).foregroundStyle(Color.rvTextMuted)
                        Text(entry.reference_id.uuidString).font(.brand(.caption2).monospacedDigit()).foregroundStyle(Color.rvTextMuted).textSelection(.enabled)
                    }
                    Divider()
                }
            }.padding(20).frame(maxWidth: 440)
        }
        .foregroundStyle(Color.rvText).background(Color.rvBackground)
        .navigationTitle("Ravers Tokens").navigationBarTitleDisplayMode(.inline)
        .task { await store.load() }
        .refreshable { await store.load() }
        .alert("Wallet", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) {} } message: { Text(error ?? "") }
    }
    private func total(_ title: String, _ amount: Int) -> some View { HStack { Text(title).foregroundStyle(Color.rvTextMuted); Spacer(); Text(amount.formatted()) } }
}

struct GlobalTokenTopupView: View {
    @Environment(GlobalTokenStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var amount = ""
    @State private var result: GlobalTokenTopup?
    @State private var error: String?
    var body: some View {
        Form {
            Section("Add to your global balance") {
                TextField("Tokens to add", text: $amount).keyboardType(.numberPad)
                Text("₹1 = 1 token. \((try? GlobalTokenStore.amount(amount)).map { "Payment amount: ₹\($0)" } ?? "")")
                Text("Pay securely to add money. Your wallet is credited automatically after payment succeeds.")
                    .foregroundStyle(Color.rvTextMuted)
                if result == nil {
                    Button(store.isBusy ? "Opening payment…" : "Pay ₹\((try? GlobalTokenStore.amount(amount)) ?? 0)") { Task {
                        do {
                            let payment = try await store.startTopupPayment(amountText: amount)
                            result = payment
                            error = nil
                            await runCheckout(payment)
                        }
                        catch { self.error = error.localizedDescription }
                    }}.disabled(store.isBusy || store.isLoading || (try? GlobalTokenStore.amount(amount)) == nil)
                }
            }
            if let result {
                Section(result.status == "pending" ? "Payment in progress" : "Payment \(result.status)") {
                    Text(result.status == "confirmed" ? "\(result.amount) tokens added. Available now: \(store.available)." : (result.status == "pending" ? "Waiting for the payment result. Your balance changes only after a successful payment." : "This payment is \(result.status). No tokens have been added for this payment."))
                    Text("Payment reference:")
                    Text(result.id.uuidString).font(.brand(.footnote).monospacedDigit()).textSelection(.enabled)
                    if result.status == "pending" {
                        Button("Continue payment") { Task { await runCheckout(result) } }.disabled(store.isBusy)
                        Text("If you have already paid, check the status instead of paying again.")
                        Button("Check payment status") { Task {
                            do { self.result = try await store.checkTopupPayment(result.id); error = nil }
                            catch { self.error = error.localizedDescription }
                        }}.disabled(store.isBusy || store.isLoading)
                    }
                }
            }
            if let message = error ?? store.errorMessage { walletError(message) }
        }.navigationTitle("Add tokens")
        .task(id: scenePhase == .active ? result?.id : nil) {
            guard scenePhase == .active, let id = result?.id, result?.status == "pending" else { return }
            while !Task.isCancelled {
                await store.load()
                if let updated = store.snapshot?.topups.first(where: { $0.id == id }) {
                    result = updated
                    if updated.status != "pending" { break }
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
    }

    /// TEST keys → sandbox. Flip to false when you switch to production keys.
    static let sandbox = true

    /// Present Cashfree's native in-app checkout for a pending top-up, then confirm
    /// the outcome with the backend. Falls back to the hosted page only if the SDK
    /// isn't linked or no payment session is available.
    @MainActor private func runCheckout(_ topup: GlobalTokenTopup) async {
        guard topup.status == "pending" else { return }
        do {
            if let session = topup.gateway_session_id, CashfreeCheckout.shared.isAvailable {
                try await CashfreeCheckout.shared.pay(
                    orderID: topup.cashfreeOrderID,
                    paymentSessionID: session,
                    sandbox: Self.sandbox
                )
                // Payment flow finished — confirm server-side (authoritative).
                result = try await store.checkTopupPayment(topup.id)
                error = nil
            } else if let url = topup.checkout_url {
                openURL(url) // Fallback: SDK not linked or no session id.
            } else {
                error = "Payment checkout is unavailable. Please try again."
            }
        } catch {
            // Cancelled or failed: keep the top-up pending so the user can retry or
            // check status. No tokens are added without server confirmation.
            self.error = error.localizedDescription
        }
    }
}

struct GlobalTokenSendView: View {
    @Environment(GlobalTokenStore.self) private var store
    @State private var amount = ""
    @State private var minutes = 5
    @State private var payment: GlobalTokenPayment?
    @State private var error: String?
    var body: some View {
        Form {
            Section("Create a payment QR") {
                Text("Available: \(store.available) tokens")
                TextField("Tokens to send", text: $amount).keyboardType(.numberPad)
                Picker("QR valid for", selection: $minutes) {
                    Text("1 minute").tag(1); Text("5 minutes").tag(5); Text("10 minutes").tag(10); Text("15 minutes").tag(15)
                }
                Text("An approved receiver scans your QR and confirms the amount. The amount is reserved until payment, cancellation or expiry. Keep this QR private.")
                    .foregroundStyle(Color.rvTextMuted)
                Button(store.isBusy ? "Creating…" : "Generate payment QR") { Task {
                    do { payment = try await store.createPayment(amountText: amount, minutes: minutes); error = nil }
                    catch { self.error = error.localizedDescription; await store.load() }
                }}.disabled(store.isBusy || store.isLoading || (try? GlobalTokenStore.amount(amount)) == nil)
            }
            if let error { walletError(error) }
        }
        .navigationTitle("Send tokens")
        .task { await store.load() }
        .navigationDestination(item: $payment) { payment in GlobalTokenPaymentView(paymentID: payment.id) }
    }
}

extension GlobalTokenPayment: Hashable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.status == rhs.status }
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(status) }
}

struct GlobalTokenPaymentView: View {
    @Environment(GlobalTokenStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    let paymentID: UUID
    @State private var error: String?
    @State private var cancelConfirm = false
    private var payment: GlobalTokenPayment? { store.snapshot?.payments.first { $0.id == paymentID } }
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                if let payment {
                    Text("\(payment.amount) tokens").font(.brand(.largeTitle).bold())
                    Text(payment.status.capitalized).font(.brand(.headline))
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if payment.status == "pending", let expiry = payment.expiry {
                            if expiry > context.date, let qr = payment.qr, let image = TokenQRCode.image(qr) {
                                Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 300)
                                    .accessibilityLabel("Payment QR for \(payment.amount) tokens")
                                Text("Expires \(expiry, style: .relative)").font(.brand(.subheadline))
                            } else { Text("QR expired. Refreshing releases the reserved tokens.") }
                        }
                    }
                    if payment.status == "pending" {
                        Text("Only an approved receiver can scan and receive this payment. Waiting for confirmation does not mean payment succeeded.")
                            .font(.brand(.footnote)).foregroundStyle(Color.rvTextMuted)
                        Button("Cancel payment", role: .destructive) { cancelConfirm = true }.disabled(store.isBusy)
                    } else if payment.status == "confirmed" {
                        Label("Payment confirmed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Available now: \(store.available) tokens")
                    } else { Text("The reserved amount is available again.") }
                    Text(payment.id.uuidString).font(.brand(.caption).monospacedDigit()).textSelection(.enabled)
                } else { ProgressView("Looking up payment…") }
                if let message = error ?? store.errorMessage { walletError(message) }
                Button("Refresh status") { Task { await store.load() } }.disabled(store.isBusy)
            }.padding(24).frame(maxWidth: 440)
        }.foregroundStyle(Color.rvText).background(Color.rvBackground)
        .navigationTitle("Payment QR")
        .confirmationDialog("Cancel this payment QR?", isPresented: $cancelConfirm, titleVisibility: .visible) {
            Button("Cancel payment", role: .destructive) { Task { do { try await store.cancelPayment(paymentID) } catch { self.error = error.localizedDescription } } }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await store.load()
                if let payment, payment.status != "pending" { break }
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
    }
}

struct GlobalTokenReceiveView: View {
    @Environment(GlobalTokenStore.self) private var store
    @State private var showScanner = false
    @State private var qr = ""
    @State private var preview: GlobalTokenPayment?
    @State private var receipt: GlobalTokenPayment?
    @State private var error: String?
    var body: some View {
        Form {
            if store.canReceive {
                Section("Receive tokens") {
                    Text("Received so far: \(store.snapshot?.account.total_received ?? 0) tokens")
                    if preview == nil {
                        Button { receipt = nil; qr = ""; error = nil; showScanner = true } label: { Label("Scan payment QR", systemImage: "qrcode.viewfinder") }
                            .disabled(store.isBusy || store.isLoading)
                    }
                    Text("Scan the sender’s payment QR, check the amount, then confirm. An internet connection is required.")
                }
                if let preview {
                    Section("Confirm receipt") {
                        Text("Receive \(preview.amount) tokens?").font(.brand(.headline))
                        Text("Sender ID: \(preview.sender_id.uuidString)").font(.brand(.caption).monospacedDigit())
                        if preview.status == "pending" {
                            Button(store.isBusy ? "Confirming…" : "Confirm and receive") { Task {
                                do {
                                    let result = try await store.redeem(qr, confirm: true)
                                    if result.status == "confirmed" { receipt = result; self.preview = nil; qr = ""; error = nil }
                                    else { error = "This payment is \(result.status). Ask the sender for a new QR."; self.preview = nil }
                                } catch { self.error = error.localizedDescription }
                            }}.disabled(store.isBusy || store.isLoading)
                        } else { Text("This payment is \(preview.status).") }
                        Button("Discard scan") { self.preview = nil; qr = "" }.disabled(store.isBusy)
                    }
                }
                if let receipt { Section { Label("Received \(receipt.amount) tokens", systemImage: "checkmark.circle.fill"); Text(receipt.id.uuidString).font(.brand(.caption).monospacedDigit()).textSelection(.enabled) } }
            } else {
                Text(store.isLoading ? "Checking receiver approval…" : "Receiving is unavailable. Your administrator must approve this account, and your phone must be online.")
            }
            if let message = error ?? store.errorMessage { walletError(message) }
            Button("Refresh permission and balance") { Task { await store.load() } }.disabled(store.isBusy)
        }
        .navigationTitle("Receive tokens")
        .task { await store.load() }
        .sheet(isPresented: $showScanner, onDismiss: { if !qr.isEmpty { Task { await inspect() } } }) {
            TokenScanSheet(title: "Receive tokens", instructions: "Scan the payment QR shown by the sender.", codePlaceholder: "Paste a Ravers payment QR code") { value in
                guard value.hasPrefix("ravers-pay:v2:"), value.count < 200 else { throw TokenError.message("Scan a Ravers payment QR.") }
                qr = value; showScanner = false
            }
        }
        .onChange(of: store.canReceive) { _, allowed in if !allowed { showScanner = false; preview = nil } }
    }
    private func inspect() async {
        do {
            let value = try await store.redeem(qr, confirm: false)
            if value.status == "confirmed" { receipt = value; qr = "" }
            else if value.status == "pending" { preview = value }
            else { error = "This payment is \(value.status). Ask the sender for a new QR."; qr = "" }
        } catch { self.error = error.localizedDescription }
    }
}

struct GlobalTokenAdminView: View {
    @Environment(GlobalTokenStore.self) private var store
    @State private var identifier = ""
    @State private var enabled = true
    @State private var error: String?
    @State private var message: String?
    var body: some View {
        Form {
            Section("Receiver approval") {
                TextField("Registered email or user ID", text: $identifier).textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("Allow receiving tokens", isOn: $enabled)
                Button("Save permission") { run { try await store.setReceiver(identifier: identifier, enabled: enabled); message = "Receiver permission saved." } }
                    .disabled(store.isBusy || identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let message { Text(message) }
            Section("Receivers") {
                ForEach(store.adminData?.receivers ?? []) { receiver in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(receiver.email).font(.brand(.headline))
                        Text(receiver.enabled ? "Approved" : "Receiving blocked")
                        Text("Total received: \(receiver.total_received ?? 0) · Balance: \(receiver.balance ?? 0)").font(.brand(.caption))
                        Text(receiver.user_id.uuidString).font(.brand(.caption2).monospacedDigit()).textSelection(.enabled)
                        Button(receiver.enabled ? "Revoke receiving" : "Approve receiving") { run { try await store.setReceiver(identifier: receiver.user_id.uuidString, enabled: !receiver.enabled) } }.disabled(store.isBusy)
                    }
                }
            }
            if let error { walletError(error) }
            Button("Refresh") { run { try await store.loadAdmin() } }.disabled(store.isBusy)
        }
        .navigationTitle("Token administration")
        .task { run { try await store.loadAdmin() } }
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task { do { error = nil; try await action() } catch { self.error = error.localizedDescription } }
    }
}

private func walletError(_ message: String) -> some View {
    Text(message).font(.brand(.footnote)).foregroundStyle(Color.rvRed).accessibilityAddTraits(.updatesFrequently)
}
