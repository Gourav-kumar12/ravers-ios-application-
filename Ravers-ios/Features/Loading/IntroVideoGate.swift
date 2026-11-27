//
//  IntroVideoGate.swift
//  The launch logo intro (Android app/IntroVideo.kt): full-screen, muted, aspect-fit on black.
//  Plays once per process; completion, a tap, an error or a 4 s safety net fade it out over 0.3 s.
//  Place it over the root view: `.overlay { IntroVideoGate() }`. It removes itself when done.
//

import AVFoundation
import SwiftUI
import UIKit

/// Remembers that the intro already ran in this process (Android IntroGate).
@MainActor
enum IntroGate {
    private static var shown = false
    static func shouldShow() -> Bool {
        if shown { return false }
        shown = true
        return true
    }
}

struct IntroVideoGate: View {
    @State private var visible = IntroGate.shouldShow()

    var body: some View {
        if visible {
            IntroVideoView { visible = false }
                .transition(.identity)
        }
    }
}

private let introFade: Double = 0.3
private let introSafetyTimeout: Duration = .seconds(4)

struct IntroVideoView: View {
    let onDone: () -> Void

    @State private var player: AVPlayer? = {
        guard let url = Bundle.main.url(forResource: "ravers_intro", withExtension: "mp4") else { return nil }
        let p = AVPlayer(url: url)
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        return p
    }()
    @State private var finishing = false

    var body: some View {
        ZStack {
            Color.black
            if let player { IntroPlayerLayer(player: player) }
        }
        .ignoresSafeArea()
        .opacity(finishing ? 0 : 1)
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .accessibilityElement()
        .accessibilityLabel("RAVERS.IN intro")
        .accessibilityHint("Double-tap to skip")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { finish() }
        .statusBarHidden()
        .task {
            guard let player else { onDone(); return }
            // Never interrupt the listener's music: the intro is silent.
            let session = AVAudioSession.sharedInstance()
            if session.category == .soloAmbient { try? session.setCategory(.ambient, options: .mixWithOthers) }
            player.play()
        }
        .task {
            try? await Task.sleep(for: introSafetyTimeout)
            finish()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
            if (note.object as? AVPlayerItem) === player?.currentItem { finish() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { note in
            if (note.object as? AVPlayerItem) === player?.currentItem { player?.pause(); onDone() }
        }
    }

    private func finish() {
        guard !finishing else { return }
        withAnimation(.easeInOut(duration: introFade)) { finishing = true }
        Task {
            try? await Task.sleep(for: .seconds(introFade))
            player?.pause()
            onDone()
        }
    }
}

/// AVPlayerLayer host, aspect-fit so the video is never stretched.
private struct IntroPlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}
}
