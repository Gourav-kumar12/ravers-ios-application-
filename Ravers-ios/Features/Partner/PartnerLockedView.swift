import SwiftUI

/// The Rave Sync paywall (Android PartnerViews.kt PartnerLockedView): how to unlock, what's inside,
/// over the red Signal background. Membership is earned with an order or a party pass.
struct PartnerLockedView: View {
    /// Lets the paywall's CTAs jump the user to another tab (Home / Party).
    var goToStore: () -> Void = {}
    var goToParties: () -> Void = {}

    var body: some View {
        ZStack(alignment: .top) {
            SignalBloomBackground(intensity: 0.8)
            ScrollView {
                VStack(alignment: .leading, spacing: RvSpace.xl) {
                    brand
                    VStack(alignment: .leading, spacing: RvSpace.m) {
                        Text("FIND YOUR\nTECHNO PARTNERS").rvStyle(RvType.displayL).foregroundStyle(Rv.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text("Rave Sync pairs you with people on your frequency: the same genres, the same venues, the same nights out. It isn't sold on its own. You get in by being part of the scene.")
                            .rvStyle(RvType.body).foregroundStyle(Rv.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    SectionHeader("How to unlock")
                    UnlockOption(number: "01", title: "Order from the drop",
                                 bodyText: "Any RAVERS.IN order unlocks Rave Sync as soon as it's placed. Partner Key pieces carry the tag below.",
                                 showTag: true) {
                        RvButton("SHOP THE DROP", symbol: "bag", action: goToStore)
                    }
                    UnlockOption(number: "02", title: "Book a party pass",
                                 bodyText: "A paid, confirmed pass unlocks Rave Sync while it's active, and puts you in that night's group chat.") {
                        RvButton("BOOK A PASS", variant: .secondary, symbol: "ticket", action: goToParties)
                    }

                    SectionHeader("What's inside")
                    RvCard(color: Rv.glass) {
                        PerkRow(icon: "waveform", title: "Taste-matched crew",
                                subtitle: "Paired on the music you live in, never on a photo grid.")
                        RvDivider().padding(.vertical, RvSpace.m)
                        PerkRow(icon: "antenna.radiowaves.left.and.right", title: "See who's on the same floor",
                                subtitle: "Spot ravers heading to the parties you hold passes for.")
                        RvDivider().padding(.vertical, RvSpace.m)
                        PerkRow(icon: "bubble.left.and.bubble.right.fill", title: "Chats that open on a match",
                                subtitle: "Chat opens only when you both swipe right, so it's about the music first.")
                        RvDivider().padding(.vertical, RvSpace.m)
                        PerkRow(icon: "checkmark.seal.fill", title: "Members only",
                                subtitle: "Everyone here bought a drop or booked a pass. Ghost mode keeps you hidden whenever you want.")
                    }
                    Text("NO SUBSCRIPTION · MEMBERSHIP IS EARNED")
                        .rvStyle(RvType.monoS).foregroundStyle(Rv.textDim)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
                .padding(.horizontal, RvSpace.gutter)
                .padding(.top, RvSpace.xl)
                .padding(.bottom, RvSpace.xxl)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var brand: some View {
        HStack(spacing: RvSpace.m) {
            Image("subscription-logo").resizable().scaledToFit().frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RvSpace.xs) {
                Eyebrow("Rave sync", color: Rv.redText)
                HStack(spacing: RvSpace.xs + RvSpace.xxs) {
                    Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Rv.textMuted)
                    Text("MEMBERS ONLY").rvStyle(RvType.monoS).foregroundStyle(Rv.textMuted)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("RAVERS.IN Rave Sync, members only")
    }
}

private struct UnlockOption<Action: View>: View {
    let number: String
    let title: String
    let bodyText: String
    var showTag = false
    @ViewBuilder var action: Action

    var body: some View {
        RvCard(color: Rv.glass) {
            HStack(alignment: .top, spacing: RvSpace.m) {
                Text(number).rvStyle(RvType.price).foregroundStyle(Rv.redText).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RvSpace.s) {
                    Text(title).rvStyle(RvType.titleM).foregroundStyle(Rv.text)
                    Text(bodyText).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if showTag { RaveSyncKeyTag() }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            Spacer().frame(height: RvSpace.l)
            action
        }
    }
}

/// Android PartnerKeyTag: red dot and mono label in a dark capsule with a red rim.
private struct RaveSyncKeyTag: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Rv.red).frame(width: 6, height: 6)
            Text("PARTNER KEY").rvStyle(RvType.monoS).foregroundStyle(Rv.text)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(.black.opacity(0.55)))
        .overlay(Capsule().stroke(Rv.red.opacity(0.6), lineWidth: 1))
    }
}

private struct PerkRow: View {
    let icon: String
    let title: String
    let subtitle: String
    var body: some View {
        HStack(alignment: .top, spacing: RvSpace.m) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Rv.red)
                .frame(width: 28, height: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RvSpace.xxs) {
                Text(title).rvStyle(RvType.titleS).foregroundStyle(Rv.text)
                Text(subtitle).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    PartnerLockedView()
}
