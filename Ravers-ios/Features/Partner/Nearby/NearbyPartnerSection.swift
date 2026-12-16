//
//  NearbyPartnerSection.swift
//  "Nearby now" on the Partner screen: the visibility switch, how phones are connected
//  (internet, or Wi-Fi / Bluetooth only), and everyone close by with Like / Chat.
//

import SwiftUI

struct NearbyPartnerSection: View {
    @Environment(NearbyPartnerService.self) private var nearby
    @Environment(MatchStore.self) private var store
    let onChat: (RaverProfile) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var liking: String?

    var body: some View {
        @Bindable var nearby = nearby
        VStack(alignment: .leading, spacing: RvSpace.m) {
            HStack(alignment: .top, spacing: RvSpace.m) {
                VStack(alignment: .leading, spacing: RvSpace.xxs) {
                    Eyebrow("Nearby now", color: Rv.red)
                    Text(statusLine).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("Visible nearby", isOn: $nearby.isVisible)
                    .labelsHidden()
                    .tint(Rv.red)
                    .accessibilityLabel("Visible to ravers nearby")
            }

            if nearby.isVisible {
                linkChip
                if let problem = nearby.problem {
                    Text(problem).rvStyle(RvType.bodyS).foregroundStyle(Rv.redText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if nearby.ravers.isEmpty {
                    searching
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: RvSpace.m) {
                            ForEach(nearby.ravers) { raver in card(raver) }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollClipDisabled()
                }
            }
        }
        .padding(RvSpace.l)
        .background(Rv.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Rv.border, lineWidth: 1))
        .animation(.smooth(duration: 0.3), value: nearby.ravers.map(\.id))
        .animation(.smooth(duration: 0.3), value: nearby.isVisible)
    }

    private var statusLine: String {
        guard nearby.isVisible else {
            return "Turn on to find ravers at the same party, even with no internet. Uses Wi-Fi and Bluetooth."
        }
        let n = nearby.ravers.filter(\.connected).count
        return n == 0 ? "You're visible to ravers close by." : "\(n) \(n == 1 ? "raver" : "ravers") close to you."
    }

    private var linkChip: some View {
        let online = nearby.isOnline
        return HStack(spacing: 6) {
            Circle().fill(online ? Rv.success : Rv.warning).frame(width: 7, height: 7)
            Text(online ? "Online · nearby uses Wi-Fi & Bluetooth too" : "No internet · working over Wi-Fi & Bluetooth")
                .rvStyle(RvType.label).foregroundStyle(Rv.text)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Rv.surface2, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private var searching: some View {
        HStack(spacing: RvSpace.m) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(Rv.red)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduced)
            Text("Looking for ravers close by…").rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted)
        }
        .padding(.vertical, RvSpace.s)
    }

    private func card(_ raver: NearbyRaver) -> some View {
        let profile = raver.profile
        let matched = store.isMatched(profile)
        let liked = nearby.ledger.likesSent.contains(profile.id)
        return VStack(alignment: .leading, spacing: RvSpace.s) {
            RaverPortrait(raver: profile)
                .frame(width: 132, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        Circle().fill(raver.connected ? Rv.success : Rv.textDim).frame(width: 6, height: 6)
                        Text(raver.connected ? "HERE" : "AWAY").font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(7)
                }
            Text(profile.name).rvStyle(RvType.titleS).foregroundStyle(Rv.text).lineLimit(1)
            Label(raver.verified ? "Verified" : "Not verified yet",
                  systemImage: raver.verified ? "checkmark.seal.fill" : "questionmark.circle")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(raver.verified ? Rv.success : Rv.textDim)
                .lineLimit(1)
                .accessibilityLabel(raver.verified ? "Account verified" : "Account not verified yet; it's checked when you're online")
            Text(profile.genres.prefix(2).joined(separator: " · ").ifEmpty(profile.city ?? "Raver"))
                .rvStyle(RvType.bodyS).foregroundStyle(Rv.textDim).lineLimit(1)
            if matched {
                actionButton("Chat", symbol: "bubble.left.fill", filled: true) { onChat(store.match(for: profile)?.raver ?? profile) }
            } else if liked {
                actionButton("Liked", symbol: "heart.fill", filled: false) {}.disabled(true)
            } else {
                actionButton(liking == profile.id ? "…" : "Like", symbol: "heart", filled: true) {
                    liking = profile.id
                    Task { await store.likeNearby(profile); liking = nil }
                }
                .disabled(liking != nil || !raver.connected)
            }
        }
        .frame(width: 132)
        .accessibilityElement(children: .contain)
    }

    private func actionButton(_ title: String, symbol: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(filled ? Rv.onRed : Rv.text)
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(filled ? Rv.red : Rv.surface2, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The chat header's line about how messages travel right now.
struct ChatLinkBadge: View {
    let link: ChatLink

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(link.label).rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Chat connection: \(link.label)")
    }

    private var color: Color {
        switch link {
        case .online, .both: Rv.success
        case .nearby: Rv.warning
        case .offline: Rv.textDim
        }
    }
}

private extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
