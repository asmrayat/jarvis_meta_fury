// Jarvis - HomeView.swift
// The one main screen: status at the top, Jarvis in the middle, the conversation below.

import SwiftUI

struct HomeView: View {
    @StateObject private var assistant = Assistant.shared
    @StateObject private var settings = JarvisSettings.shared
    @StateObject private var glasses = GlassesManager.shared
    @StateObject private var audio = AudioHub.shared
    @StateObject private var wake = Assistant.shared.wake

    @State private var showSettings = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                header
                Spacer(minLength: 20)
                Button {
                    assistant.tapOrb()
                } label: {
                    ZStack {
                        MicLevelRing(meter: audio.meter, active: hearing)
                        JarvisOrb(phase: assistant.phase, speaking: assistant.liveSpeaking)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(orbAccessibilityLabel)
                status
                    .padding(.top, 18)
                Spacer(minLength: 20)
                conversation
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            if let error = assistant.errorText {
                errorBanner(error)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: assistant.phase)
        .animation(.easeInOut(duration: 0.25), value: assistant.errorText)
        .task { await assistant.start() }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .preferredColorScheme(.dark)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Jarvis")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.text)
                Text(assistant.activeBrain.title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
            chip(icon: glasses.isRegistered ? "eyeglasses" : "iphone",
                 text: glasses.isRegistered ? (audio.onGlasses ? "Glasses" : "Glasses (no audio)") : "Phone",
                 active: glasses.isRegistered)
            if assistant.seeing {
                chip(icon: "eye.fill", text: "Seeing", active: true)
            }
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Theme.card))
            }
            .accessibilityLabel("Settings")
        }
        .padding(.top, 8)
    }

    private func chip(icon: String, text: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(active ? Theme.accent : Theme.secondary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Theme.card))
    }

    // MARK: - Status

    private var status: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.text)
            Text(hint)
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
            if assistant.phase == .ready && !wake.heard.isEmpty {
                // What the wake-word listener is hearing, so you can see it works.
                Text("“\(wake.heard)”")
                    .font(.footnote)
                    .italic()
                    .foregroundStyle(Theme.secondary.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if let problem = listeningProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
    }

    /// The microphone is on and Jarvis is listening (to the wake word, a request, or live).
    private var hearing: Bool {
        switch assistant.phase {
        case .ready, .listening: return true
        case .live: return !assistant.liveSpeaking
        default: return false
        }
    }

    /// Why Jarvis can't hear, if it can't.
    private var listeningProblem: String? {
        guard assistant.phase == .ready || assistant.phase == .listening else { return nil }
        return audio.problem ?? wake.problem
    }

    private var title: String {
        switch assistant.phase {
        case .starting: return "Starting…"
        case .ready: return "Ready"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking…"
        case .live: return assistant.liveSpeaking ? "Speaking…" : "Listening…"
        }
    }

    private var hint: String {
        switch assistant.phase {
        case .starting: return " "
        case .ready:
            return settings.wakeWordEnabled ? "Say “Hey Jarvis” or tap the circle" : "Tap the circle to talk"
        case .listening: return "Go ahead"
        case .thinking: return "Tap to cancel"
        case .speaking: return "Tap to stop"
        case .live:
            return assistant.liveSpeaking ? "Talk over me or tap to stop" : "Just talk · tap to end · or say “goodbye”"
        }
    }

    private var orbAccessibilityLabel: String {
        switch assistant.phase {
        case .ready, .starting: return "Talk to Jarvis"
        case .live: return "End conversation"
        default: return "Stop"
        }
    }

    // MARK: - Conversation

    private var heardText: String {
        assistant.phase == .listening && !wake.liveText.isEmpty ? wake.liveText : assistant.userText
    }

    private var conversation: some View {
        let hasText = !heardText.isEmpty || !assistant.replyText.isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !heardText.isEmpty {
                    line(label: "You", text: heardText, color: Theme.secondary)
                }
                if !assistant.replyText.isEmpty {
                    line(label: "Jarvis", text: assistant.replyText, color: Theme.text)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .defaultScrollAnchor(.bottom)
        .frame(height: 220)
        .card()
        .opacity(hasText ? 1 : 0)
    }

    private func line(label: String, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Theme.accent)
            Text(text)
                .font(.body)
                .foregroundStyle(color)
                .textSelection(.enabled)
        }
    }

    // MARK: - Error

    private func errorBanner(_ message: String) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Theme.danger)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    assistant.errorText = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.secondary)
                }
                .accessibilityLabel("Dismiss")
            }
            .padding(14)
            .card()
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
