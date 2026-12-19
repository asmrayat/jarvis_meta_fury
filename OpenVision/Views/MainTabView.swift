// Jarvis - MainTabView.swift
// Jarvis has one screen (VoiceAgentView). Settings, History and Meeting notes open from its menu
// button, so there's no tab bar. The type keeps its old name so the app entry point is unchanged.

import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var glassesManager: GlassesManager
    @EnvironmentObject var conversationManager: ConversationManager

    var body: some View {
        VoiceAgentView()
            .tint(Theme.accent)
    }
}

#Preview {
    MainTabView()
        .environmentObject(SettingsManager.shared)
        .environmentObject(GlassesManager.shared)
        .environmentObject(ConversationManager.shared)
        .preferredColorScheme(.dark)
}
