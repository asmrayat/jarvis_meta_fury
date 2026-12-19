// Jarvis - JarvisApp.swift
// App entry point.

import MWDATCore
import SwiftUI

@main
struct JarvisApp: App {
    @StateObject private var settings = JarvisSettings.shared

    init() {
        // The Meta glasses SDK must be set up before anything touches the glasses.
        do {
            try Wearables.configure()
        } catch {
            print("[Jarvis] Meta glasses SDK setup failed: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if settings.hasOnboarded {
                    HomeView()
                } else {
                    OnboardingView()
                }
            }
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
            .onOpenURL { url in
                // The Meta AI app sends the user back here after connecting the glasses.
                Task {
                    do {
                        _ = try await Wearables.shared.handleUrl(url)
                    } catch {
                        print("[Jarvis] Glasses link failed: \(error)")
                    }
                }
            }
        }
    }
}
