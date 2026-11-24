import SwiftUI

/// Accounts & Settings (Android SettingsAndHelp.kt AccountSettingsView): payment methods, personal details,
/// download my data, delete account.
struct AccountSettingsView: View {
    var onEditProfile: () -> Void = {}

    @Environment(PaymentMethodStore.self) private var payments
    @Environment(ProfileViewModel.self) private var model
    @Environment(AuthViewModel.self) private var auth
    @State private var showEditor = false
    @State private var editingMethod: PaymentMethod?
    @State private var removingMethod: PaymentMethod?
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deletionUnavailable = false
    @State private var alertTitle = ""
    @State private var alertMessage: String?

    private var accountEmail: String {
        let e = model.profile?.email.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return e.isEmpty ? "(not available)" : e
    }

    var body: some View {
        ProfileSubpage("Accounts & Settings") {
            VStack(alignment: .leading, spacing: RvSpace.m) {
                SectionHeader("Payment methods", action: "Add") {
                    guard !payments.isBusy else { return }
                    editingMethod = nil
                    showEditor = true
                }
                if let error = payments.errorMessage {
                    RvBanner(message: error, actionTitle: "RETRY", onAction: { Task { await payments.load() } })
                }
                if payments.methods.isEmpty && payments.isLoading {
                    RvSkeleton().frame(height: 64)
                } else if payments.methods.isEmpty {
                    ProfileMenuCard {
                        VStack(spacing: RvSpace.s) {
                            Image(systemName: "creditcard").font(.system(size: 24)).foregroundStyle(Rv.textDim)
                            Text("No payment methods yet").rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                            Text("Save a UPI ID or a masked card preference for faster checkout.")
                                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, RvSpace.xl).padding(.horizontal, RvSpace.l)
                    }
                } else {
                    ProfileMenuCard {
                        ForEach(Array(payments.methods.enumerated()), id: \.element.id) { index, method in
                            paymentRow(method)
                            if index < payments.methods.count - 1 { ProfileMenuDivider() }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: RvSpace.m) {
                SectionHeader("Account")
                ProfileMenuCard {
                    ProfileMenuRow(symbol: "person.text.rectangle", title: "Personal details",
                                   subtitle: "Name, handle, email, phone and photos", action: onEditProfile)
                    ProfileMenuDivider()
                    ProfileMenuRow(symbol: "arrow.down.circle", title: "Download my data",
                                   subtitle: "Email us to request a copy of your data") {
                        ProfileSupport.open(
                            subject: "Data export request",
                            body: "Hi RAVERS.IN team,\n\nPlease send me a copy of the personal data linked to my account.\n\nAccount email: \(accountEmail)\n"
                        ) { showAlert("No email app", ProfileSupport.noEmailApp) }
                    }
                    ProfileMenuDivider()
                    ProfileMenuRow(symbol: "trash", title: "Delete account", subtitle: "Permanently remove your account and data",
                                   tint: Rv.red, enabled: !deleting) { confirmDelete = true }
                }
                if deleting {
                    HStack(spacing: RvSpace.s) {
                        RvLoader(barWidth: 3, height: 16)
                        Text("Deleting your account…").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    }
                }
            }
        }
        .task { await payments.load() }
        .sheet(isPresented: $showEditor) {
            PaymentPreferenceEditor(method: editingMethod).presentationDetents([.large])
        }
        .alert("Remove payment method?", isPresented: Binding(get: { removingMethod != nil }, set: { if !$0 { removingMethod = nil } }),
               presenting: removingMethod) { method in
            Button("Cancel", role: .cancel) { removingMethod = nil }
            Button("Remove", role: .destructive) { Task { await payments.delete(method); removingMethod = nil } }
        } message: { method in
            Text("\(method.label) (\(method.detail)) will no longer be offered at checkout. You can add it again any time.")
        }
        .alert("Delete your account?", isPresented: $confirmDelete) {
            Button("Keep my account", role: .cancel) {}
            Button("Delete forever", role: .destructive) { deleteAccount() }
        } message: {
            Text("This permanently deletes your profile, photos, passes, orders, saved payment preferences, matches and messages. Passes for upcoming parties will stop working. This can't be undone.")
        }
        .alert("Not available yet", isPresented: $deletionUnavailable) {
            Button("Close", role: .cancel) {}
            Button("Email support") {
                ProfileSupport.open(
                    subject: "Account deletion request",
                    body: "Hi RAVERS.IN team,\n\nPlease delete my account and all data linked to it.\n\nAccount email: \(accountEmail)\n"
                ) { showAlert("No email app", ProfileSupport.noEmailApp) }
            }
        } message: {
            Text("Account deletion isn't available yet. Email \(ProfileSupport.email) and we'll delete it within 30 days.")
        }
        .profileAlert(alertTitle, message: $alertMessage)
    }

    private func paymentRow(_ method: PaymentMethod) -> some View {
        HStack(spacing: RvSpace.m) {
            Image(systemName: method.kind.icon).font(.system(size: 17)).foregroundStyle(Rv.red).frame(width: 24)
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                Text(method.label).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                Text(method.detail).rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CircleIconButton("pencil", label: "Edit \(method.label)") {
                editingMethod = method
                showEditor = true
            }
            .disabled(payments.isBusy).opacity(payments.isBusy ? 0.4 : 1)
            CircleIconButton("trash", label: "Remove \(method.label)", tint: Rv.textMuted) { removingMethod = method }
                .disabled(payments.isBusy).opacity(payments.isBusy ? 0.4 : 1)
        }
        .privacySensitive()
        .padding(.leading, RvSpace.l).padding(.trailing, RvSpace.xs)
        .frame(minHeight: 64)
    }

    private func showAlert(_ title: String, _ message: String) {
        alertTitle = title
        alertMessage = message
    }

    private func deleteAccount() {
        guard !deleting else { return }
        deleting = true
        Task {
            defer { deleting = false }
            do {
                try await ProfileAccountDeletion.deleteAccount()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                DjApplicationService.shared.reset()
                await auth.signOut()
            } catch is ProfileAccountDeletion.Unavailable {
                deletionUnavailable = true
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                let reason = (error as? URLError) != nil ? "Couldn't reach RAVERS.IN." : error.localizedDescription
                showAlert("Couldn't delete account",
                          "\(reason) Your account has not been deleted. Try again, or email \(ProfileSupport.email).")
            }
        }
    }
}
