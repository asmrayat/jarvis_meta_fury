// Jarvis - VoiceAgentView.swift
// The one Jarvis screen: a calm orb, what you said, and Jarvis's reply. Everything else
// (settings, history, meeting notes) sits behind the menu button.
//
// Design notes:
// - No animated blur background, particle timer or per-frame orb redraws. Those ran constantly
//   on the GPU and main thread next to the microphone and speech recognizer, and made the whole
//   app stutter. The orb now pulses with Core Animation (scale/opacity only), which costs almost
//   nothing, and stops completely when idle.
// - MVVM: this view only renders state and forwards taps. Session lifecycle, command routing,
//   live video and speech all stay in VoiceAgentViewModel.

import SwiftUI

struct VoiceAgentView: View {
    // MARK: - Environment

    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var glassesManager: GlassesManager
    @EnvironmentObject var conversationManager: ConversationManager

    // MARK: - ViewModel

    @StateObject private var viewModel = VoiceAgentViewModel()

    // MARK: - Observed services
    // Only the services whose @Published state the body reacts to directly. They are the same
    // singletons the ViewModel drives — observed here purely so onChange fires.

    @StateObject private var voiceCommandService = VoiceCommandService.shared
    @StateObject private var ttsService = TTSService.shared
    @StateObject private var kokoroTTS = KokoroTTSService.shared
    @StateObject private var grokTTS = CloudTTSService.grok
    @StateObject private var openAITTS = CloudTTSService.openAI
    @StateObject private var documentFocus = DocumentFocus.shared
    @StateObject private var meetingNotes = MeetingNotesController.shared

    // MARK: - Menu panels

    /// The screens behind the menu button, shown as sheets.
    enum Panel: String, Identifiable {
        case settings, history, meetings
        var id: String { rawValue }
    }

    @State private var panel: Panel?

    // MARK: - Body

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                statusPills
                Spacer(minLength: 16)
                orb
                statusText
                    .padding(.top, 24)
                Spacer(minLength: 16)
                if settingsManager.settings.showTranscripts {
                    conversation
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            if let error = viewModel.errorMessage {
                errorBanner(error)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: viewModel.agentState)
        .animation(.easeInOut(duration: 0.25), value: viewModel.errorMessage)
        .onAppear { viewModel.onAppear() }
        .onDisappear { viewModel.onDisappear() }
        .task {
            await viewModel.requestSpeechAuthorization()
        }
        // Observe TTS state changes
        .onChange(of: ttsService.isSpeaking) { _, isSpeaking in
            viewModel.ttsSpeakingChanged(isSpeaking)
        }
        .onChange(of: kokoroTTS.isSpeaking) { _, speaking in
            viewModel.neuralSpeakingChanged(speaking)
        }
        .onChange(of: grokTTS.isSpeaking) { _, speaking in
            viewModel.neuralSpeakingChanged(speaking)
        }
        .onChange(of: openAITTS.isSpeaking) { _, speaking in
            viewModel.neuralSpeakingChanged(speaking)
        }
        // Control thinking sound based on agent state
        .onChange(of: viewModel.agentState) { _, newState in
            viewModel.agentStateChanged(newState)
        }
        // Observe VoiceCommandService state changes
        .onChange(of: voiceCommandService.state) { _, newState in
            viewModel.voiceStateChanged(newState)
        }
        // Same as the old tabs: the voice screen stops listening while another screen is open,
        // and picks up again when it closes.
        .onChange(of: panel) { _, newPanel in
            if newPanel == nil {
                viewModel.onAppear()
            } else {
                viewModel.onDisappear()
            }
        }
        .sheet(item: $panel) { which in
            Group {
                switch which {
                case .settings: SettingsView()
                case .history: ConversationListView()
                case .meetings: MeetingsView()
                }
            }
            .environmentObject(settingsManager)
            .environmentObject(glassesManager)
            .environmentObject(conversationManager)
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Text(Constants.Assistant.name)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundColor(Theme.textPrimary)

            Spacer()

            // Glasses or phone microphone
            HStack(spacing: 6) {
                Image(systemName: glassesManager.isRegistered ? "eyeglasses" : "iphone")
                if glassesManager.isStreaming {
                    Circle().fill(.red).frame(width: 7, height: 7)
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(glassesManager.isRegistered ? Theme.accent : Theme.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().fill(Theme.bgElevated))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(glassesManager.isRegistered ? "Glasses connected" : "Using the phone microphone")

            Menu {
                Button { panel = .settings } label: { Label("Settings", systemImage: "gearshape") }
                Button { panel = .history } label: { Label("History", systemImage: "clock") }
                Button { panel = .meetings } label: { Label("Meeting notes", systemImage: "note.text") }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.headline)
                    .foregroundColor(Theme.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Theme.bgElevated))
            }
            .accessibilityLabel("Menu")
        }
        .padding(.top, 8)
    }

    // MARK: - Status pills (only when something special is going on)

    @ViewBuilder
    private var statusPills: some View {
        VStack(spacing: 8) {
            if viewModel.isLiveVideoMode {
                pill(icon: "video.fill", text: "Live video · say \"stop video\" to end", color: .red)
            }
            if let doc = documentFocus.activeDocument {
                Button { documentFocus.deactivate() } label: {
                    pill(icon: "book.fill", text: "\(doc.title) · tap to close", color: .indigo)
                }
                .buttonStyle(.plain)
            }
            if meetingNotes.isActive {
                Button { viewModel.toggleMeetingNotes() } label: {
                    pill(icon: "record.circle", text: "Taking notes · tap to stop", color: .orange)
                }
                .buttonStyle(.plain)
            } else if meetingNotes.summarizingID != nil {
                pill(icon: "text.badge.checkmark", text: "Writing meeting notes…", color: Theme.bgElevated)
            }
            if let status = viewModel.recordingStatus {
                pill(icon: "checkmark.circle", text: status, color: Theme.bgElevated)
            }
        }
        .padding(.top, 10)
    }

    private func pill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(color.opacity(0.85)))
    }

    // MARK: - Orb

    private var orb: some View {
        JarvisOrb(state: viewModel.agentState)
            .frame(width: 210, height: 210)
            .contentShape(Circle())
            .onTapGesture { viewModel.toggleSession() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(viewModel.isSessionActive ? "Stop Jarvis" : "Start Jarvis")
            .accessibilityAddTraits(.isButton)
    }

    // MARK: - Status text

    private var statusText: some View {
        VStack(spacing: 6) {
            Text(statusTitle)
                .font(.title3.weight(.semibold))
                .foregroundColor(Theme.textPrimary)
            Text(statusHint)
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
                .multilineTextAlignment(.center)
        }
    }

    private var statusTitle: String {
        switch viewModel.agentState {
        case .idle: return viewModel.isVoiceReady ? "Ready" : "Starting…"
        case .connecting: return "Connecting…"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking…"
        case .toolRunning: return viewModel.currentToolName.map { "Using \($0)…" } ?? "Working…"
        case .liveVideo: return "Live video"
        }
    }

    private var statusHint: String {
        let wake = settingsManager.settings.wakeWord
        switch viewModel.agentState {
        case .idle:
            return settingsManager.settings.wakeWordEnabled
                ? "Say “\(wake)” or tap the circle"
                : "Tap the circle to talk"
        case .listening: return "Ask me anything"
        case .liveVideo: return "I can see through your glasses"
        case .speaking: return "Tap the circle to stop"
        default: return " "
        }
    }

    // MARK: - Conversation

    private var hasConversation: Bool {
        !viewModel.userTranscript.isEmpty || !viewModel.aiTranscript.isEmpty
    }

    private var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !viewModel.userTranscript.isEmpty {
                    transcriptLine(label: "You", text: viewModel.userTranscript, color: Theme.textSecondary)
                }
                if !viewModel.aiTranscript.isEmpty {
                    transcriptLine(label: Constants.Assistant.name, text: viewModel.aiTranscript, color: Theme.textPrimary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: 240)
        .background(RoundedRectangle(cornerRadius: 20).fill(Theme.bgElevated))
        // Space is kept even when empty, so the orb never jumps when text appears.
        .opacity(hasConversation ? 1 : 0)
    }

    private func transcriptLine(label: String, text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundColor(Theme.accent)
            Text(text)
                .font(.body)
                .foregroundColor(color)
                .textSelection(.enabled)
        }
    }

    // MARK: - Error banner

    private func errorBanner(_ message: String) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    viewModel.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white.opacity(0.7))
                }
                .accessibilityLabel("Dismiss")
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.35, green: 0.08, blue: 0.08)))
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Orb

/// A calm, cheap orb: one gradient circle and a soft ring. A fresh view per state restarts its
/// pulse cleanly; idle doesn't animate at all.
struct JarvisOrb: View {
    var state: VoiceAgentViewModel.AgentState

    var body: some View {
        OrbLayers(
            color: color,
            icon: icon,
            pulseScale: pulseScale,
            pulseDuration: pulseDuration,
            animates: state != .idle
        )
        .id(state)
    }

    private var color: Color {
        switch state {
        case .idle: return Theme.accentDeep
        case .connecting, .thinking, .toolRunning: return Theme.accent
        case .listening, .liveVideo: return Theme.accentBright
        case .speaking: return Theme.glow
        }
    }

    private var icon: String {
        switch state {
        case .idle: return "mic.fill"
        case .connecting, .thinking, .toolRunning: return "ellipsis"
        case .listening: return "waveform"
        case .speaking: return "speaker.wave.2.fill"
        case .liveVideo: return "video.fill"
        }
    }

    private var pulseScale: CGFloat {
        switch state {
        case .idle: return 1.0
        case .connecting, .thinking, .toolRunning: return 1.04
        case .listening, .liveVideo: return 1.07
        case .speaking: return 1.1
        }
    }

    private var pulseDuration: Double {
        switch state {
        case .speaking: return 0.55
        case .connecting, .thinking, .toolRunning: return 0.9
        default: return 1.4
        }
    }
}

private struct OrbLayers: View {
    let color: Color
    let icon: String
    let pulseScale: CGFloat
    let pulseDuration: Double
    let animates: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            // Soft outer ring that breathes out
            Circle()
                .stroke(color.opacity(0.5), lineWidth: 2)
                .scaleEffect(pulse ? pulseScale + 0.12 : 1.0)
                .opacity(animates ? (pulse ? 0.15 : 0.6) : 0.3)

            // Body
            Circle()
                .fill(
                    RadialGradient(
                        colors: [color, color.opacity(0.45), Theme.bg],
                        center: .center,
                        startRadius: 6,
                        endRadius: 115
                    )
                )
                .scaleEffect(pulse ? pulseScale : 1.0)

            Image(systemName: icon)
                .font(.system(size: 36, weight: .semibold))
                .foregroundColor(.white.opacity(0.92))
        }
        .onAppear {
            guard animates, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: pulseDuration).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

#Preview {
    VoiceAgentView()
        .environmentObject(SettingsManager.shared)
        .environmentObject(GlassesManager.shared)
        .environmentObject(ConversationManager.shared)
        .preferredColorScheme(.dark)
}
