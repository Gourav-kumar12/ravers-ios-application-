//
//  HomeKit.swift
//  Store-only helpers shared by Home, Product detail and Wishlist (Android HomeView.kt DlPhoto,
//  LoopVideo, PriceStack, PartnerKeyTag, SelectChip, RvToast, displayCase).
//

import AVFoundation
import SwiftUI
import UIKit

// MARK: - Images

enum StoreMedia {
    /// Asset-catalog name, or a loose bundled file (e.g. Features/Home/Media/sin1.jpg).
    static func image(_ name: String) -> UIImage? {
        if let img = UIImage(named: name) { return img }
        for ext in ["jpg", "jpeg", "png", "webp"] {
            if let path = Bundle.main.path(forResource: name, ofType: ext), let img = UIImage(contentsOfFile: path) { return img }
        }
        return nil
    }

    /// The looping clip for a product, when one ships (Android AppVideos: "sin1" -> sin1_loop).
    static func video(for imageName: String) -> URL? {
        Bundle.main.url(forResource: "\(imageName)_loop", withExtension: "mp4")
    }

    static func isRemote(_ name: String) -> Bool { name.hasPrefix("http://") || name.hasPrefix("https://") }
}

/// A product photo: no frame, no radius, centre-cropped. Missing images leave the underexposed
/// lift block; remote ones breathe as a skeleton while they load (Android DlPhoto).
struct DlPhoto: View {
    let name: String?
    var alignment: Alignment = .center
    var label: String? = nil

    var body: some View {
        Color.clear
            .overlay(alignment: alignment) { content }
            .clipped()
            .accessibilityElement()
            .accessibilityLabel(label ?? "")
            .accessibilityAddTraits(.isImage)
            .accessibilityHidden(label == nil)
    }

    @ViewBuilder private var content: some View {
        if let name, let img = StoreMedia.image(name) {
            Image(uiImage: img).resizable().scaledToFill()
        } else if let name, StoreMedia.isRemote(name), let url = URL(string: name) {
            AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.42))) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                case .failure: Dl.lift
                default: StoreSkeleton()
                }
            }
        } else {
            Dl.lift
        }
    }
}

/// Breathing placeholder block (Android DlSkeleton).
struct StoreSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var on = false
    var body: some View {
        Dl.lift2.opacity(reduced ? 0.75 : (on ? 1 : 0.5))
            .onAppear {
                guard !reduced else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

// MARK: - Looping video (Android LoopVideo)

/// A silent, endlessly looping clip, centre-cropped, with the poster underneath until the first
/// frame and every edge feathered into black. Under reduced motion only the poster shows.
struct StoreLoopVideo: View {
    let url: URL
    let poster: String
    var label: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            DlPhoto(name: poster, label: label)
            if !reduced { LoopPlayerView(url: url).accessibilityHidden(true) }
        }
        .overlay { Feather().allowsHitTesting(false) }
    }

    private struct Feather: View {
        var body: some View {
            ZStack {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.16),
                                       .init(color: .clear, location: 0.84), .init(color: .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.14),
                                       .init(color: .clear, location: 0.86), .init(color: .black, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
    }
}

private struct LoopPlayerView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PlayerView { PlayerView(url: url) }
    func updateUIView(_ uiView: PlayerView, context: Context) {}
    static func dismantleUIView(_ uiView: PlayerView, coordinator: ()) { uiView.stop() }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        private let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?
        private var readyObservation: NSKeyValueObservation?

        init(url: URL) {
            super.init(frame: .zero)
            backgroundColor = .clear
            isUserInteractionEnabled = false
            let playerLayer = layer as! AVPlayerLayer
            playerLayer.videoGravity = .resizeAspectFill
            playerLayer.player = player
            // Hidden until the first frame, so the poster never flashes to black.
            alpha = 0
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] l, _ in
                guard l.isReadyForDisplay else { return }
                DispatchQueue.main.async { self?.alpha = 1 }
            }
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            player.play()
            NotificationCenter.default.addObserver(self, selector: #selector(pause), name: UIApplication.didEnterBackgroundNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(resume), name: UIApplication.willEnterForegroundNotification, object: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        @objc private func pause() { player.pause() }
        @objc private func resume() { player.play() }

        func stop() {
            player.pause()
            looper?.disableLooping()
            NotificationCenter.default.removeObserver(self)
        }
    }
}

// MARK: - Text helpers

extension String {
    /// "RAVERS TEE" -> "Ravers tee"; mixed-case names and model codes ("SIN-1") are left alone.
    var displayCase: String {
        let letters = filter(\.isLetter)
        if letters.isEmpty || letters.contains(where: \.isLowercase) || contains(where: \.isNumber) { return self }
        let lower = lowercased()
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }
}

// MARK: - Rv store pieces (Android Components.kt)

/// "● PARTNER KEY" capsule over a photo.
struct StorePartnerTag: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Rv.red).frame(width: 6, height: 6)
            Text("PARTNER KEY").rvStyle(RvType.monoS).foregroundStyle(Rv.text)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(.black.opacity(0.55)))
        .overlay(Capsule().stroke(Rv.red.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }
}

/// Selectable capsule (sizes).
struct StoreSelectChip: View {
    let text: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).rvStyle(RvType.label).foregroundStyle(selected ? Rv.onRed : Rv.text).lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minWidth: 56, minHeight: RvSpace.touch)
                .background(Capsule().fill(selected ? Rv.red : Rv.overlay))
                .overlay(Capsule().stroke(selected ? Rv.red : Rv.border))
                .contentShape(Capsule())
        }
        .buttonStyle(RvPressStyle(scale: 0.95))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// Toast pill: red-tinted icon disc, message and an optional action.
struct StoreToast: View {
    let message: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: RvSpace.m) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(Rv.red)
                .frame(width: 28, height: 28).background(Circle().fill(Rv.redTint))
            Text(message).rvStyle(RvType.titleS).foregroundStyle(Rv.text).padding(.vertical, RvSpace.m)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let onAction { TextAction(actionTitle.uppercased(), action: onAction).padding(.trailing, RvSpace.s) }
        }
        .padding(.leading, RvSpace.l).padding(.trailing, RvSpace.xs).padding(.vertical, RvSpace.xs)
        .background(RoundedRectangle(cornerRadius: RvRadius.m).fill(Rv.surface2))
        .overlay(RoundedRectangle(cornerRadius: RvRadius.m).stroke(Rv.border))
        .padding(.horizontal, RvSpace.gutter)
        .accessibilityElement(children: .combine)
    }
}
