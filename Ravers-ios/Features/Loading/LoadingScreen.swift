//
//  LoadingScreen.swift
//  Ravers-ios
//
//  Android LoadingScreen: a plain black screen at first (the launch intro usually covers session
//  restore). If it is still loading after 0.8 s, the brand loader shows so it never looks stuck.
//

import SwiftUI

struct LoadingScreen: View {
    @State private var showLoader = false

    var body: some View {
        ZStack {
            Rv.background.ignoresSafeArea()
            if showLoader { RvLoader(color: Rv.red, height: 32).transition(.opacity) }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(800))
            withAnimation(.easeOut(duration: 0.2)) { showLoader = true }
        }
    }
}

#Preview {
    LoadingScreen()
}
