//
//  Raverse_iosApp.swift
//  Raverse-ios
//
//  Created by Gourav  on 05/08/26.
//

import SwiftUI

@main
struct Raverse_iosApp: App {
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
