// Jarvis - OnboardingView.swift
// Three quick steps the first time: hello, pick the AI, link the glasses (optional).

import SwiftUI

struct OnboardingView: View {
    @ObservedObject private var settings = JarvisSettings.shared
    @State private var step = 0

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                progress
                    .padding(.top, 12)
                ScrollView {
                    Group {
                        switch step {
                        case 0: welcome
                        case 1: chooseAI
                        default: linkGlasses
                        }
                    }
                    .padding(.top, 28)
                    .transition(.opacity)
                }
                .scrollBounceBehavior(.basedOnSize)
                buttons
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .animation(.easeInOut(duration: 0.25), value: step)
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(0..<3) { index in
                Capsule()
                    .fill(index <= step ? Theme.accent : Color.white.opacity(0.12))
                    .frame(height: 4)
            }
        }
    }

    // MARK: - Steps

    private var welcome: some View {
        VStack(spacing: 22) {
            JarvisOrb(phase: .ready, speaking: false)
                .allowsHitTesting(false)
            Text("Hi, I'm Jarvis")
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.text)
            Text("Your voice assistant for Meta glasses. Say “Hey Jarvis”, ask anything, ask me to look at what you see, or to remember things for you.")
                .font(.body)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var chooseAI: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose the AI")
                .font(.title.weight(.bold))
                .foregroundStyle(Theme.text)
            Text("Both are free to use with what you already have. You can switch any time in Settings.")
                .foregroundStyle(Theme.secondary)
            BrainSection()
        }
    }

    private var linkGlasses: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Link your glasses")
                .font(.title.weight(.bold))
                .foregroundStyle(Theme.text)
            Text("Optional. Jarvis works on the iPhone too. Link the glasses so it can use their camera.")
                .foregroundStyle(Theme.secondary)
            GlassesSection()
        }
    }

    // MARK: - Buttons

    private var buttons: some View {
        VStack(spacing: 10) {
            WideButton(step == 2 ? "Start Jarvis" : "Continue") {
                if step < 2 {
                    step += 1
                } else {
                    settings.hasOnboarded = true
                }
            }
            if step == 1 && !(settings.brain == .gemini ? settings.hasGeminiKey : ChatGPTClient.shared.isSignedIn) {
                HintText("You can also do this later in Settings.")
            }
            if step == 2 {
                Button("Skip for now") { settings.hasOnboarded = true }
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
            }
        }
        .padding(.top, 12)
    }
}
