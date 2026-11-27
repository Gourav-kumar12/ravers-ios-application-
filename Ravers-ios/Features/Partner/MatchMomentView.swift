import SwiftUI

/// Full-screen celebration when a like becomes a match (Android `MatchMoment`): the two photos swing
/// together, "IT'S A MATCH", then Send a message / View match and Keep swiping. Static under reduced motion.
struct MatchMomentView: View {
    let raver: RaverProfile
    let me: UserProfile?
    let unlock: Date?
    let onMessage: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var together: CGFloat = 0
    @State private var now = Date()

    private var open: Bool { (unlock ?? .distantPast) <= now }

    var body: some View {
        ZStack {
            Rv.background.ignoresSafeArea()
            SignalBloomBackground(intensity: 1.1).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    CircleIconButton("xmark", label: "Close", background: .black.opacity(0.35), action: onDismiss)
                }
                Spacer()
                GeometryReader { geo in
                    let tile = min(geo.size.width * 0.42, 168)
                    let rest = tile * 0.36
                    let far = geo.size.width
                    ZStack {
                        tileView(accent: Rv.text) { mine }
                            .frame(width: tile, height: tile)
                            .rotationEffect(.degrees(-7 * together))
                            .offset(x: -rest - (1 - together) * far)
                        tileView(accent: Rv.red) { RaverPortrait(raver: raver) }
                            .frame(width: tile, height: tile)
                            .rotationEffect(.degrees(7 * together))
                            .offset(x: rest + (1 - together) * far)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(height: 240)
                VStack(spacing: RvSpace.s) {
                    Eyebrow("Signal locked", color: Rv.redText)
                    Text("IT'S A MATCH").rvStyle(RvType.displayXL).foregroundStyle(Rv.text).multilineTextAlignment(.center)
                    Text("You and \(raver.name) both swiped right.")
                        .rvStyle(RvType.body).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                    if let unlock { ChatUnlockLabel(date: unlock, color: open ? Rv.success : Rv.text) }
                }
                .opacity(Double(min(max(together, 0), 1)))
                .padding(.top, RvSpace.xl)
                .accessibilityElement(children: .combine)
                Spacer()
                VStack(spacing: RvSpace.s) {
                    RvButton(open ? "SEND A MESSAGE" : "VIEW MATCH", symbol: open ? "paperplane.fill" : "lock.fill", action: onMessage)
                    if !open {
                        Text("Chat opens soon. We'll keep the countdown in your matches.")
                            .rvStyle(RvType.bodyS).foregroundStyle(Rv.textMuted).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    RvButton("KEEP SWIPING", variant: .ghost, action: onDismiss)
                }
            }
            .padding(.horizontal, RvSpace.gutter)
            .padding(.vertical, RvSpace.m)
        }
        .sensoryFeedback(.success, trigger: raver.id)
        .onAppear {
            if reduced { together = 1 } else {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.62)) { together = 1 }
            }
        }
        .task {
            while !Task.isCancelled && !open {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
        }
    }

    @ViewBuilder private var mine: some View {
        if let data = me?.primaryPhoto, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
        } else if let name = me?.avatarName, !name.isEmpty, UIImage(named: name) != nil {
            Image(name).resizable().scaledToFill()
        } else {
            let initial = String((me?.displayName.isEmpty == false ? me!.displayName : "You").prefix(1)).uppercased()
            ZStack {
                Rv.surface
                Text(initial).rvStyle(RvType.displayXL).foregroundStyle(Rv.text)
            }
        }
    }

    private func tileView<Content: View>(accent: Color, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Rv.surface)
            .clipShape(RoundedRectangle(cornerRadius: RvRadius.l))
            .overlay(RoundedRectangle(cornerRadius: RvRadius.l).stroke(accent, lineWidth: 2))
    }
}
