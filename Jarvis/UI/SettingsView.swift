// Jarvis - SettingsView.swift
// Five short sections: AI, Voice, Glasses, Listening, Memory.

import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    BrainSection()
                    VoiceSection()
                    GlassesSection()
                    ListeningSection()
                    MemorySection()
                    footer
                }
                .padding(20)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private var footer: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return Text("Jarvis \(version) (\(build))")
            .font(.footnote)
            .foregroundStyle(Theme.secondary)
            .padding(.top, 4)
    }
}

// MARK: - Building blocks

struct SettingsCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(Theme.text)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .card()
    }
}

struct HintText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct WideButton: View {
    let title: String
    var role: ButtonRole?
    var prominent = true
    let action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, prominent: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .foregroundStyle(role == .destructive ? Theme.danger : (prominent ? Color.black : Theme.accent))
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(prominent && role != .destructive ? Theme.accent : Color.white.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - AI

struct BrainSection: View {
    @ObservedObject private var settings = JarvisSettings.shared
    @ObservedObject private var chatgpt = ChatGPTClient.shared
    @State private var signingIn = false
    @State private var signInError: String?
    @State private var keyDraft = ""
    @State private var keySaved = false

    var body: some View {
        SettingsCard(title: "AI", icon: "sparkles") {
            Picker("AI", selection: $settings.brain) {
                ForEach(BrainKind.allCases) { brain in
                    Text(brain.title).tag(brain)
                }
            }
            .pickerStyle(.segmented)

            HintText(settings.brain.detail)

            switch settings.brain {
            case .gemini: geminiKey
            case .chatgpt: chatGPTAccount
            }
        }
        .onAppear { keyDraft = settings.geminiKey }
    }

    private var geminiKey: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField("Paste your Gemini key", text: $keyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.07)))
                if settings.hasGeminiKey && keyDraft == settings.geminiKey {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.accent)
                        .accessibilityLabel("Key saved")
                }
            }
            if keyDraft.trimmingCharacters(in: .whitespacesAndNewlines) != settings.geminiKey {
                WideButton("Save key") {
                    settings.geminiKey = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    keyDraft = settings.geminiKey
                }
            }
            Link(destination: URL(string: "https://aistudio.google.com/app/apikey")!) {
                Label("Get a free key from Google AI Studio", systemImage: "arrow.up.right.square")
                    .font(.subheadline.weight(.medium))
            }
            HintText("Sign in with your Google account, tap “Create API key”, copy it and paste it here. It stays on this phone.")
        }
    }

    private var chatGPTAccount: some View {
        VStack(alignment: .leading, spacing: 10) {
            if chatgpt.isSignedIn {
                Label("Signed in to ChatGPT", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.accent)
                WideButton("Sign out", role: .destructive) {
                    chatgpt.signOut()
                }
            } else {
                WideButton(signingIn ? "Opening…" : "Sign in with ChatGPT") {
                    guard !signingIn else { return }
                    signingIn = true
                    signInError = nil
                    Task {
                        do {
                            try await chatgpt.signIn()
                        } catch {
                            signInError = error.localizedDescription
                        }
                        signingIn = false
                    }
                }
                HintText("Needs a ChatGPT Plus or Pro plan. No API key or extra cost.")
            }
            if let signInError {
                Text(signInError)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }
        }
    }
}

// MARK: - Voice

struct VoiceSection: View {
    @ObservedObject private var settings = JarvisSettings.shared
    @ObservedObject private var natural = NaturalVoice.shared

    var body: some View {
        SettingsCard(title: "Voice", icon: "waveform") {
            switch settings.brain {
            case .gemini:
                row("Jarvis's voice") {
                    Picker("Voice", selection: $settings.geminiVoice) {
                        ForEach(JarvisSettings.geminiVoices, id: \.self) { Text($0).tag($0) }
                    }
                }
                HintText("Charon and Orus sound most like a calm butler. Changes apply to the next conversation.")
            case .chatgpt:
                Picker("Voice type", selection: $settings.replyVoice) {
                    ForEach(ReplyVoiceKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                if settings.replyVoice == .natural {
                    row("Voice") {
                        Picker("Voice", selection: $settings.naturalVoice) {
                            ForEach(JarvisSettings.naturalVoices) { Text($0.name).tag($0.id) }
                        }
                    }
                    naturalDownload
                } else {
                    HintText("Uses the best English voice on your iPhone. For a better one, download an “Enhanced” or “Premium” voice in iPhone Settings → Accessibility → Spoken Content → Voices.")
                }
            }
        }
    }

    @ViewBuilder
    private var naturalDownload: some View {
        if natural.isDownloading {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: natural.downloadProgress)
                HintText("Downloading the voice… \(Int(natural.downloadProgress * 100))%")
            }
        } else if natural.isReady {
            Label("Natural voice ready (works offline)", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Theme.accent)
            WideButton("Remove download", role: .destructive) {
                natural.deleteDownload()
            }
        } else {
            WideButton("Download natural voice (about 330 MB)") {
                Task { await natural.download(voice: settings.naturalVoice) }
            }
            HintText("A one-time download over Wi-Fi. Until then Jarvis uses the Apple voice.")
        }
        if let error = natural.downloadError {
            Text(error)
                .font(.footnote)
                .foregroundStyle(Theme.danger)
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.text)
            Spacer()
            content()
        }
    }
}

// MARK: - Glasses

struct GlassesSection: View {
    @ObservedObject private var glasses = GlassesManager.shared
    @ObservedObject private var audio = AudioHub.shared
    @State private var working = false

    var body: some View {
        SettingsCard(title: "Glasses", icon: "eyeglasses") {
            if glasses.isRegistered {
                Label(glasses.connectedDeviceCount > 0 ? "Glasses connected" : "Linked — turn on your glasses",
                      systemImage: glasses.connectedDeviceCount > 0 ? "checkmark.circle.fill" : "circle.dotted")
                    .foregroundStyle(glasses.connectedDeviceCount > 0 ? Theme.accent : Theme.secondary)
                HintText(audio.onGlasses
                     ? "Jarvis is using the glasses' microphone and speakers."
                     : "Jarvis uses the glasses' mic and speakers when they're connected to this iPhone by Bluetooth.")
                WideButton("Unlink glasses", role: .destructive) {
                    working = true
                    Task {
                        await glasses.unregister()
                        working = false
                    }
                }
            } else {
                WideButton(working ? "Opening Meta AI…" : "Link my glasses") {
                    guard !working else { return }
                    working = true
                    Task {
                        do {
                            try await glasses.register()
                        } catch {
                            glasses.errorMessage = error.localizedDescription
                        }
                        working = false
                    }
                }
                HintText("Opens the Meta AI app to allow Jarvis. First turn on Developer Mode in Meta AI (Settings → App Info → tap the version 5 times). Your Meta developer account must be verified.")
            }
            if let error = glasses.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }
        }
    }
}

// MARK: - Listening

struct ListeningSection: View {
    @ObservedObject private var settings = JarvisSettings.shared
    @ObservedObject private var audio = AudioHub.shared
    @ObservedObject private var wake = Assistant.shared.wake

    var body: some View {
        SettingsCard(title: "Listening", icon: "ear") {
            Toggle(isOn: $settings.wakeWordEnabled) {
                Text("Wake up on “Hey Jarvis”").foregroundStyle(Theme.text)
            }

            // Microphone test: the bar moves when Jarvis hears sound, and the words show up.
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Microphone").foregroundStyle(Theme.text)
                    Spacer()
                    Text(audio.inputName.isEmpty ? "Not started" : audio.inputName)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                MicLevelBar(meter: audio.meter)
                Text(heardLine)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }

            if let problem = audio.problem ?? wake.problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HintText(wake.engineName == "online"
                     ? "Speech recognition is using Apple's online service."
                     : "Listening for the wake word happens on your iPhone. Nothing is sent anywhere until you say it.")
        }
    }

    private var heardLine: String {
        wake.heard.isEmpty
            ? "Say something: the bar should move and your words appear here."
            : "Heard: “\(wake.heard)”"
    }
}

// MARK: - Memory

struct MemorySection: View {
    @ObservedObject private var memory = MemoryStore.shared

    var body: some View {
        SettingsCard(title: "Memory", icon: "brain") {
            NavigationLink {
                MemoriesView()
            } label: {
                HStack {
                    Text(memory.items.isEmpty ? "Nothing saved yet" : "\(memory.items.count) saved")
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .foregroundStyle(Theme.secondary)
                }
            }
            HintText("Say “Jarvis, remember that my car is on level 3.” Ask “What do you remember?” or say “Forget that.”")
        }
    }
}
