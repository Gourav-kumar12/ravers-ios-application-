//
//  SaveButton.swift
//  Raverse-ios
//
//  The circular Liquid Glass bookmark button on product/event cards.
//

import SwiftUI

struct SaveButton: View {
    @State private var isSaved = false

    var body: some View {
        Button {
            isSaved.toggle()
        } label: {
            Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                .font(.brand(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .glassEffect(RvGlass.standard, in: Circle())
        }
        .buttonStyle(RvGlassPressStyle())
    }
}

#Preview {
    ZStack {
        Color.rvBackground.ignoresSafeArea()
        SaveButton()
    }
}
