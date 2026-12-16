import SwiftUI
import CoreImage.CIFilterBuiltins

/// The screens the Profile tab can push.
enum ProfileRoute: Hashable {
    case editProfile, hostRave, djApply, helpSupport, accountSettings, organizer, wallet, till, findParty
    /// Super admins: the Host a Party review queue and every organizer with their takings.
    case partyRequests, organizers
}

/// Profile tab, matching Android features/profile/ProfileView.kt.
struct ProfileView: View {
    @Environment(\.jumpToTab) private var jumpToTab
    @Environment(VaultStore.self) private var vault
    @Environment(ProfileViewModel.self) private var model
    @Environment(AuthViewModel.self) private var auth
    @Environment(OrganizerStore.self) private var organizer
    @Environment(WalletStore.self) private var wallet
    @Environment(\.showVaultPasses) private var showVaultPasses
    @State private var path: [ProfileRoute] = []
    @State private var openTicket: Ticket?
    @State private var confirmSignOut = false
    /// Super admins: Host a Party requests waiting for review (nil until loaded).
    @State private var pendingRequests: Int?
    private let dj = DjApplicationService.shared

    private var upcoming: [Ticket] {
        let now = Date()
        return vault.tickets.filter { $0.isActive && $0.event.date > now }.sorted { $0.event.date < $1.event.date }
    }
    private var parties: Int { Set(vault.tickets.filter(\.grantsEventChat).map(\.event.id)).count }
    private var crew: Int { model.profile?.crewCount ?? 0 }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    TabHeader("Profile") {
                        CircleIconButton("gearshape", label: "Accounts and settings") { path.append(.accountSettings) }
                            .offset(x: RvSpace.xs)
                    }
                    identitySection
                    upcomingSection
                    creatorCard(
                        symbol: "mic.fill", status: nil,
                        title: "HOST A PARTY",
                        message: "Send your party for review. RAVERS.IN sets up the page and tickets and publishes it."
                    ) { path.append(.hostRave) }
                    creatorCard(
                        symbol: "headphones", status: dj.current?.status.uppercased(), statusDim: dj.current?.status == "declined",
                        title: dj.current == nil ? "APPLY AS A DJ" : "YOUR DJ APPLICATION",
                        message: dj.current.map { djStatusLine($0.status) }
                            ?? "Showcase your sound on RAVERS.IN and get booked for parties."
                    ) { path.append(.djApply) }
                    ProfileSettingsCard(model: model).padding(.top, RvSpace.l)
                    menuCard.padding(.top, RvSpace.l)
                    RvButton("SIGN OUT", variant: .destructive, loading: auth.isLoading,
                             symbol: "rectangle.portrait.and.arrow.right", height: 52) { confirmSignOut = true }
                        .padding(.top, RvSpace.xl)
                        .padding(.horizontal, RvSpace.gutter)
                }
                .frame(maxWidth: 560)
                .padding(.bottom, RvSpace.xxxl)
                .frame(maxWidth: .infinity)
            }
            // Like Android's statusBarsPadding: scrolled content stops below the status bar.
            .clipped()
            .background(Rv.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ProfileRoute.self) { route in
                switch route {
                case .editProfile: EditProfileView(model: model)
                case .hostRave: HostPartyView()
                case .djApply: DjApplyView(model: model)
                case .helpSupport: HelpSupportView()
                case .accountSettings: AccountSettingsView(onEditProfile: { path.append(.editProfile) })
                case .organizer: OrganizerView()
                case .wallet: WalletView()
                case .till: TillView().hidesLivePayBar()
                case .findParty: PartyView()
                case .partyRequests: HostPartyRequestsView()
                case .organizers: OrganizersView()
                }
            }
            .sheet(item: $openTicket) { ticket in
                ProfileTicketQRSheet(ticket: ticket).presentationDetents([.medium, .large])
            }
        }
        .task { await model.load(forceRefresh: true) }
        .task { _ = try? await dj.mine() }
        .task(id: organizer.role) { await loadPendingRequests() }
        .onChange(of: path) { _, now in if now.isEmpty { Task { await loadPendingRequests() } } }
        .refreshable {
            await wallet.refresh(); await organizer.refreshRole(); await model.load(forceRefresh: true)
            await loadPendingRequests()
        }
        .onChange(of: model.settings) { _, _ in model.scheduleSettingsSave() }
        .alert("Sign out?", isPresented: $confirmSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign out", role: .destructive) { dj.reset(); Task { await auth.signOut() } }
        } message: {
            Text("You'll need a new code from your email to sign back in. Your passes and profile stay saved to your account.")
        }
        .profileAlert("Settings not saved", message: Binding(get: { model.errorMessage }, set: { model.errorMessage = $0 }))
    }

    // MARK: - Identity

    @ViewBuilder
    private var identitySection: some View {
        if let profile = model.profile {
            if let error = model.loadError {
                RvBanner(message: "Couldn't refresh your profile. Showing what was last synced.", actionTitle: "RETRY",
                         onAction: { Task { await model.load(forceRefresh: true) } })
                    .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.s)
                    .accessibilityHint(error)
            }
            identityHeader(profile)
            if parties == 0 && vault.count == 0 && crew == 0 {
                // With passes already booked, "No parties yet" would contradict Upcoming below.
                if upcoming.isEmpty { noPartiesLine }
            } else {
                statReadouts
            }
            let email = profile.email.trimmingCharacters(in: .whitespacesAndNewlines)
            let phone = profile.phone.trimmingCharacters(in: .whitespacesAndNewlines)
            if email.isEmpty || phone.isEmpty { contactPrompt(email: email, phone: phone) }
        } else if let error = model.loadError, !model.isLoading {
            RvErrorState(message: error, onRetry: { Task { await model.load(forceRefresh: true) } })
        } else {
            headerSkeleton
        }
    }

    private func identityHeader(_ profile: UserProfile) -> some View {
        let name = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = profile.handle.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let hasName = !name.isEmpty
        let headline = hasName ? name.uppercased() : (handle.isEmpty ? "Raver" : "@\(handle)")
        return VStack(alignment: .leading, spacing: RvSpace.l) {
            HStack(spacing: RvSpace.l) {
                ProfileAvatar(name: name, photo: profile.primaryPhoto)
                VStack(alignment: .leading, spacing: RvSpace.xs) {
                    // A handle is an identifier, not a name: original case, never broken across lines.
                    Text(headline).rvStyle(hasName ? RvType.displayM : RvType.readoutM).foregroundStyle(Rv.text)
                        .lineLimit(hasName ? 2 : 1).truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                    if hasName && !handle.isEmpty {
                        Text("@\(handle)").rvStyle(RvType.mono).foregroundStyle(Rv.textMuted).lineLimit(1)
                    }
                    if !hasName {
                        TextAction("Add your name") { path.append(.editProfile) }.offset(x: -RvSpace.xs)
                    }
                    if !profile.city.isEmpty {
                        HStack(spacing: RvSpace.xs) {
                            Image(systemName: "mappin").font(.system(size: 12)).foregroundStyle(Rv.red)
                            Text(profile.city).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
                        }
                    }
                    Eyebrow("MEMBER SINCE \(profile.memberSince.uppercased())", color: Rv.textDim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            RvButton("EDIT PROFILE", variant: .secondary, symbol: "pencil", height: 48) { path.append(.editProfile) }
        }
        .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.m).padding(.bottom, RvSpace.l)
    }

    private var headerSkeleton: some View {
        VStack(spacing: RvSpace.l) {
            HStack(spacing: RvSpace.l) {
                RvSkeleton(radius: 44).frame(width: 88, height: 88)
                VStack(alignment: .leading, spacing: RvSpace.s) {
                    RvSkeleton().frame(height: 26)
                    RvSkeleton().frame(width: 120, height: 14)
                    RvSkeleton().frame(width: 100, height: 14)
                }
            }
            RvSkeleton(radius: RvRadius.m).frame(height: 84)
        }
        .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.l)
    }

    /// Replaces the stats card while every count is zero: "00 / 00 / 00" reads as a placeholder.
    private var noPartiesLine: some View {
        Button { if let jumpToTab { jumpToTab(.party) } else { path.append(.findParty) } } label: {
            HStack(spacing: 0) {
                Text("No parties yet · ").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                Text("Find one →").rvStyle(RvType.label).foregroundStyle(Rv.redText)
                Spacer(minLength: 0)
            }
            .frame(minHeight: RvSpace.touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.985))
        .padding(.horizontal, RvSpace.gutter)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open Party")
    }

    private var statReadouts: some View {
        RvCard(padding: 0) {
            HStack(spacing: 0) {
                readout(parties, "PARTIES")
                Rectangle().fill(Rv.hairline).frame(width: 1, height: 40)
                readout(vault.count, "PIECES")
                Rectangle().fill(Rv.hairline).frame(width: 1, height: 40)
                readout(crew, "CREW")
            }
            .padding(.vertical, RvSpace.l)
        }
        .padding(.horizontal, RvSpace.gutter)
    }

    private func readout(_ value: Int, _ label: String) -> some View {
        VStack(spacing: RvSpace.xs) {
            Text("\(value)").rvStyle(RvType.readoutL).foregroundStyle(Rv.text)
            Eyebrow(label, color: Rv.textDim)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(label.lowercased())")
    }

    private func contactPrompt(email: String, phone: String) -> some View {
        let missing = email.isEmpty && phone.isEmpty ? "Add your email and phone"
            : (email.isEmpty ? "Add your email address" : "Add your phone number")
        return Button { path.append(.editProfile) } label: {
            HStack(spacing: RvSpace.m) {
                Image(systemName: "envelope.fill").font(.system(size: 18)).foregroundStyle(Rv.red)
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text(missing).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                    Text("We send pass confirmations and receipts here.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ProfileChevron()
            }
            .padding(.horizontal, RvSpace.l).padding(.vertical, RvSpace.m)
            .frame(minHeight: 56)
            .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.redTint))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.red.opacity(0.35)))
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.985))
        .padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.s)
    }

    // MARK: - Upcoming passes

    @ViewBuilder
    private var upcomingSection: some View {
        if !upcoming.isEmpty {
            SectionHeader("Upcoming", action: "All passes") { showVaultPasses?() }
                .padding(.leading, RvSpace.gutter).padding(.trailing, RvSpace.gutter - RvSpace.xs)
                .padding(.top, RvSpace.xl).padding(.bottom, RvSpace.s)
            ForEach(upcoming) { ticket in
                upcomingRow(ticket).padding(.horizontal, RvSpace.gutter).padding(.vertical, RvSpace.xs)
            }
        }
    }

    private func upcomingRow(_ ticket: Ticket) -> some View {
        Button { openTicket = ticket } label: {
            HStack(spacing: RvSpace.m) {
                VStack(spacing: 0) {
                    Text(profileDatePattern(ticket.event.date, "d")).rvStyle(RvType.readoutM).foregroundStyle(Rv.text)
                    Text(profileDatePattern(ticket.event.date, "MMM").uppercased()).rvStyle(RvType.monoS)
                        .foregroundStyle(Rv.redText)
                }
                .frame(width: 56).padding(.vertical, RvSpace.s)
                .glassEffect(RvGlass.standard, in: RoundedRectangle(cornerRadius: RvRadius.s, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: RvRadius.s).stroke(Rv.border))
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Text(ticket.event.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
                    Text("\(profileDatePattern(ticket.event.date, "EEE · HH:mm").uppercased()) · \(ticket.tier.name.uppercased())\(ticket.quantity > 1 ? " ×\(ticket.quantity)" : "")")
                        .rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted).lineLimit(1)
                    Text(ticket.event.venue).rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "qrcode").font(.system(size: 22)).foregroundStyle(Rv.text).frame(width: RvSpace.touch, height: RvSpace.touch)
            }
            .padding(RvSpace.m)
            .glassEffect(RvGlass.standard, in: RoundedRectangle(cornerRadius: RvRadius.m, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(RvPressStyle(scale: 0.985))
        .accessibilityHint("Show entry QR")
    }

    // MARK: - Creator cards (Host a rave, Apply as a DJ)

    private func creatorCard(symbol: String, status: String?, statusDim: Bool = false, title: String, message: String,
                             action: @escaping () -> Void) -> some View {
        let enabled = model.profile != nil
        let shape = RoundedRectangle(cornerRadius: RvRadius.m)
        return Button(action: action) {
            HStack(spacing: RvSpace.l) {
                Image(systemName: symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(Rv.red)
                    .frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: RvRadius.s).fill(Rv.redTint))
                VStack(alignment: .leading, spacing: RvSpace.xs) {
                    if let status { ProfileStatusEyebrow(text: status, dim: statusDim) }
                    Text(title).rvStyle(RvType.displayS).foregroundStyle(Rv.text)
                    Text(message).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ProfileChevron()
            }
            .padding(RvSpace.l)
            .glassEffect(.regular.tint(Rv.red.opacity(0.045)).interactive(), in: shape)
            .overlay(shape.stroke(Rv.red.opacity(0.32)))
            .contentShape(shape)
        }
        .buttonStyle(RvPressStyle(scale: 0.985))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .padding(.horizontal, RvSpace.gutter).padding(.top, RvSpace.l)
    }

    /// Super admins: how many Host a Party requests wait for review, for the Party requests row.
    private func loadPendingRequests() async {
        guard organizer.role == .superAdmin else { pendingRequests = nil; return }
        if let n = try? await HostPartyService.list(status: .pending).count { pendingRequests = n }
    }

    // MARK: - Menu

    private var menuCard: some View {
        ProfileMenuCard {
            ProfileMenuRow(symbol: "ticket", title: "Your Passes", subtitle: "Event tickets and entry QR codes") { showVaultPasses?() }
            ProfileMenuDivider()
            if organizer.role.isOrganizer {
                ProfileMenuRow(symbol: "person.text.rectangle", title: "Organizer",
                               subtitle: organizer.role == .superAdmin ? "Parties, organizer requests and earnings"
                                   : "Take payments and see your team's totals") { path.append(.organizer) }
                ProfileMenuDivider()
            }
            if organizer.role == .superAdmin {
                ProfileMenuRow(symbol: "tray.full", title: "Party requests",
                               subtitle: pendingRequests.map { $0 == 0 ? "Nothing waiting for review" : "\($0) waiting for review" }
                                   ?? "Approve or reject Host a Party requests",
                               iconTint: (pendingRequests ?? 0) > 0 ? Rv.warning : nil) { path.append(.partyRequests) }
                ProfileMenuDivider()
                ProfileMenuRow(symbol: "person.2", title: "Organizers",
                               subtitle: "Every organizer, their parties and Rave Tokens collected") { path.append(.organizers) }
                ProfileMenuDivider()
            }
            if wallet.isEnabled {
                ProfileMenuRow(symbol: "circle.hexagongrid", title: "Rave Tokens",
                               subtitle: "\(Fmt.number(wallet.balance)) tokens · Pay at the bar with your QR") { path.append(.wallet) }
                ProfileMenuDivider()
                if wallet.flags.staffCount > 0 {
                    ProfileMenuRow(symbol: "creditcard.and.123", title: "Staff till", subtitle: "Take Rave Tokens at your bar") {
                        path.append(.till)
                    }
                    ProfileMenuDivider()
                }
            }
            ProfileMenuRow(symbol: "questionmark.circle", title: "Help & Support", subtitle: "FAQs and how to reach us") {
                path.append(.helpSupport)
            }
            ProfileMenuDivider()
            ProfileMenuRow(symbol: "gearshape", title: "Accounts & Settings", subtitle: "Payments, your data and account") {
                path.append(.accountSettings)
            }
        }
        .padding(.horizontal, RvSpace.gutter)
    }
}

/// "Pending" etc. for the DJ card and the application screen.
func djStatusLine(_ status: String) -> String {
    switch status {
    case "pending": "Application received. We'll review your mix and get back to you."
    case "reviewing": "We're listening to your mix now."
    case "approved": "You're in. We'll reach out about upcoming bookings."
    case "declined": "Not this time. Keep sharing your sound, and thanks for applying."
    default: "Application sent."
    }
}

// MARK: - Privacy & Notifications

private struct ProfileSettingsCard: View {
    @Bindable var model: ProfileViewModel
    @State private var privacyOpen = false
    @State private var notificationsOpen = false

    var body: some View {
        let ready = model.settingsReady
        ProfileMenuCard {
            ProfileDisclosure(symbol: "shield.lefthalf.filled", title: "Privacy", subtitle: "Ghost mode, visibility and attendance",
                              isOpen: $privacyOpen) {
                ProfileToggleRow(title: "Ghost mode", subtitle: "Hide your profile from Partner discovery", isOn: $model.ghostMode, enabled: ready)
                ProfileToggleRow(title: "Show my area", subtitle: "Partners see your neighbourhood, never your address",
                                 isOn: $model.showMyArea, enabled: ready)
                ProfileToggleRow(title: "Share attendance", subtitle: "Crew can see which parties you hold passes for",
                                 isOn: $model.shareAttendance, enabled: ready)
                if model.ghostMode {
                    Eyebrow("You are invisible on Partner right now", color: Rv.redText).padding(.top, RvSpace.xs)
                }
            }
            ProfileMenuDivider(inset: false)
            ProfileDisclosure(symbol: "bell", title: "Notifications", subtitle: "Drops, party alerts and sync requests",
                              isOpen: $notificationsOpen) {
                ProfileToggleRow(title: "Drops", subtitle: "New hardware and apparel releases", isOn: $model.notifyDrops, enabled: ready)
                ProfileToggleRow(title: "Party alerts", subtitle: "New parties near you and lineup changes",
                                 isOn: $model.notifyPartyAlerts, enabled: ready)
                ProfileToggleRow(title: "Sync requests", subtitle: "When someone wants you in their crew",
                                 isOn: $model.notifySyncRequests, enabled: ready)
            }
            if !ready {
                Text("Settings unlock once your profile has loaded.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim)
                    .padding(.horizontal, RvSpace.l).padding(.bottom, RvSpace.m)
            }
        }
        .padding(.horizontal, RvSpace.gutter)
    }
}

// MARK: - Ticket QR sheet

/// The entry pass for an upcoming ticket: a scannable QR of the pass code, shown at the door.
private struct ProfileTicketQRSheet: View {
    let ticket: Ticket
    private var code: String { ticket.code ?? ticket.id }

    var body: some View {
        VStack(spacing: RvSpace.l) {
            VStack(spacing: RvSpace.xs) {
                Eyebrow("ENTRY PASS", color: Rv.redText)
                Text(ticket.event.name.uppercased()).rvStyle(RvType.displayS).foregroundStyle(Rv.text)
                    .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                Text(Fmt.dateBadge(ticket.event.date)).rvStyle(RvType.mono).foregroundStyle(Rv.textMuted)
                Text(ticket.tier.name.uppercased() + (ticket.quantity > 1 ? " · ADMITS \(ticket.quantity)" : ""))
                    .rvStyle(RvType.monoS).foregroundStyle(Rv.text)
            }
            qrImage.interpolation(.none).resizable().scaledToFit().frame(width: 220, height: 220)
                .padding(RvSpace.l)
                .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(.white))
                .accessibilityLabel("Entry QR code for \(ticket.event.name)")
            Text(code).rvStyle(RvType.mono).tracking(2).foregroundStyle(Rv.text)
            Text("Show this at the door to be scanned.").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RvSpace.xl).padding(.top, RvSpace.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Rv.surface.ignoresSafeArea())
    }

    private var qrImage: Image {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        filter.correctionLevel = "M"
        if let output = filter.outputImage, let cg = CIContext().createCGImage(output, from: output.extent) {
            return Image(decorative: cg, scale: 1)
        }
        return Image(systemName: "qrcode")
    }
}
