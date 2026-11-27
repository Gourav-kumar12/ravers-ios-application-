//
//  Raverse_iosApp.swift
//  Raverse-ios
//
//  Created by Gourav  on 05/08/26.
//

import SwiftUI

@main
struct Raverse_iosApp: App {
    /// Home Screen quick actions ("Pay · <EVENT>").
    @UIApplicationDelegateAdaptor(RaversAppDelegate.self) private var appDelegate

    init() {
        // Remote images (AsyncImage) go through URLCache. The default is tiny (~10 MB disk), so posters and
        // profile photos were downloaded again and again. Keep them like Android's Coil cache does.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 256 * 1024 * 1024)
    }

    var body: some Scene {
        WindowGroup {
//            WelcomeView()
//            LoadingScreen()
//            PhoneLoginView() error
//            OTPVerifyView()
//            MainTabView()
            RootView()
                // Same as Android: the app is always dark, so the Liquid Glass tab bar is dark glass too.
                .preferredColorScheme(.dark)
            //
        }
    }
}
