import SwiftUI

/// Help & Support (Android SettingsAndHelp.kt HelpSupportView).
struct HelpSupportView: View {
    @Environment(\.showVaultPasses) private var showVaultPasses
    /// Which FAQ / legal section is open (nil = all collapsed).
    @State private var openSection: String?
    @State private var alertMessage: String?

    var body: some View {
        ProfileSubpage("Help & Support") {
            VStack(alignment: .leading, spacing: RvSpace.s) {
                Eyebrow("SUPPORT", color: Rv.red)
                Text("WE'VE GOT YOU.").rvStyle(RvType.displayM).foregroundStyle(Rv.text).accessibilityAddTraits(.isHeader)
                Text("Trouble with a pass, an order or your account? Email the crew or check the common questions below.")
                    .rvStyle(RvType.body).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
            }
            ProfileMenuCard {
                ProfileMenuRow(symbol: "envelope.fill", title: "Email us", subtitle: ProfileSupport.email, iconTint: Rv.red) {
                    ProfileSupport.open(subject: "RAVERS.IN support") { alertMessage = ProfileSupport.noEmailApp }
                }
                ProfileMenuDivider()
                ProfileMenuRow(symbol: "ticket.fill", title: "Find your passes", subtitle: "Vault › Passes, with the QR for the door",
                               iconTint: Rv.red) { showVaultPasses?() }
            }
            VStack(alignment: .leading, spacing: RvSpace.m) {
                SectionHeader("Common questions")
                ProfileMenuCard {
                    ForEach(Array(Self.faqs.enumerated()), id: \.offset) { index, faq in
                        expandable(faq.q, faq.a)
                        if index < Self.faqs.count - 1 { ProfileMenuDivider(inset: false) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: RvSpace.m) {
                SectionHeader("Legal")
                ProfileMenuCard {
                    expandable("Terms & Conditions", Self.termsText)
                    ProfileMenuDivider(inset: false)
                    expandable("Privacy Policy", Self.privacyText)
                }
                Text("RAVERS.IN · v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0") · MADE FOR THE NIGHT")
                    .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.top, RvSpace.s)
            }
        }
        .profileAlert("No email app", message: $alertMessage)
    }

    private func expandable(_ title: String, _ text: String) -> some View {
        ProfileDisclosure(title: title, isOpen: Binding(get: { openSection == title },
                                                        set: { openSection = $0 ? title : nil })) {
            Text(text).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private static let faqs: [(q: String, a: String)] = [
        ("Where is my ticket?",
         "Every pass you hold lives in Vault, under Passes. Open a pass there to show its QR code at the door. No printout needed. Upcoming passes also appear on your Profile."),
        ("Can I get a refund?",
         "Refunds depend on the party's organiser and are handled case by case. Email \(ProfileSupport.email) with your pass code and we'll help."),
        ("How do I change my phone number or email?",
         "Go to Profile, tap Edit profile, update your contact details and save."),
        ("A payment failed. What now?",
         "No money leaves your account on a failed charge. Try again with another method, or email us with the time of the payment."),
    ]

    private static let termsText = """
    By creating an account and using RAVERS.IN you agree to these terms.
    1. Passes & Entry. A pass grants entry to a single event for a single person, subject to the venue's age and conduct rules. Management reserves the right to refuse entry. Passes are non-transferable once scanned.
    2. Payments. All charges are processed by our payment partners. Prices include applicable taxes unless stated. You are responsible for keeping your payment details accurate.
    3. Conduct. We run a zero-tolerance policy on harassment and unsafe behaviour. Breaching venue or community rules may result in removal without refund and suspension of your account.
    4. Content & Privacy. Photos and video may be captured at events for promotion. Your personal data is handled per our Privacy Policy.
    5. Changes. Events may be rescheduled or cancelled. In the event of a cancellation you will be offered a credit or refund to the original payment method.
    6. Liability. RAVERS.IN is not liable for personal belongings, or for injury arising from misuse of a venue or its facilities.
    These terms may be updated from time to time. Continued use of the app means you accept the current version.
    """

    private static let privacyText = """
    RAVERS.IN is for adults aged 18 and over. We collect what we need to run the app: your email (to sign in), your name, phone number and delivery address (for orders and payment receipts), your date of birth (to confirm you're 18+; matches only see your age), and the profile, photos, music taste and messages you choose to share in Partner and event chats.
    Payments are processed by Cashfree Payments. Your card and UPI details go to Cashfree and are never stored on our servers. We never sell your data.
    If you report someone, we keep the report so our team can review it. You can delete your account at any time from Accounts & Settings, or request deletion or a copy of your data at \(ProfileSupport.privacyURL) or by emailing \(ProfileSupport.email).
    Full policy: \(ProfileSupport.privacyURL)
    """
}

#Preview {
    NavigationStack { HelpSupportView() }
}
