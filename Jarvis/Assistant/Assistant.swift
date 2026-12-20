// Jarvis - Assistant.swift
// The conversation: wake word → request → answer → follow-up, for both AIs.
//
// Gemini Live:  "Hey Jarvis, …" (or a tap) opens a live conversation. Gemini hears the mic and
//               answers in its own voice; you can keep talking without the wake word. It closes
//               after ~25 s of quiet, on "goodbye", or with a tap.
// ChatGPT:      the request is transcribed on the phone, the answer streams in and is spoken
//               sentence by sentence; then Jarvis listens a few seconds for a follow-up.

import AVFoundation
import Combine
import Foundation
import UIKit

@MainActor
final class Assistant: ObservableObject {
    static let shared = Assistant()

    enum Phase: Equatable {
        case starting
        case ready
        case listening
        case thinking
        case speaking
        case live
    }

    @Published private(set) var phase: Phase = .starting
    @Published private(set) var userText = ""
    @Published private(set) var replyText = ""
    @Published var errorText: String?
    /// In a live conversation: Jarvis is talking right now.
    @Published private(set) var liveSpeaking = false
    /// The glasses camera is feeding Gemini.
    @Published private(set) var seeing = false

    let wake = WakeListener()
    private let settings = JarvisSettings.shared
    private let audio = AudioHub.shared
    private let speaker = ReplySpeaker.shared
    private let gemini = GeminiLiveClient.shared
    private let chatgpt = ChatGPTClient.shared
    private let glasses = GlassesManager.shared
    private let memory = MemoryStore.shared

    private var started = false
    private var speechAuthorized = false
    private var turnTask: Task<Void, Never>?
    private var liveWatch: Task<Void, Never>?
    private var lastLiveActivity = Date()
    private var endWhenQuiet = false
    /// Gemini has finished sending this turn (its audio may still be playing).
    private var liveTurnDone = true
    private var listenAfterSpeaking = true
    private var lastReply = ""
    private var lastFrameForwarded = Date.distantPast
    private var cancellables = Set<AnyCancellable>()

    private init() {
        wire()
    }

    // MARK: - Start

    func start() async {
        guard !started else { return }
        started = true
        let micAllowed = await AVAudioApplication.requestRecordPermission()
        speechAuthorized = await WakeListener.requestAuthorization()
        guard micAllowed else {
            phase = .ready
            errorText = "Jarvis needs the microphone. Turn it on in iPhone Settings → Jarvis."
            started = false
            return
        }
        do {
            try audio.start()
        } catch {
            // AudioHub shows the problem on screen and keeps retrying by itself.
            print("[Assistant] Microphone didn't start yet: \(error)")
        }
        if !speechAuthorized {
            errorText = "Turn on Speech Recognition for Jarvis in iPhone Settings so it can hear \"Hey Jarvis\"."
        }
        backToReady()
    }

    // MARK: - The circle

    func tapOrb() {
        errorText = nil
        switch phase {
        case .starting:
            Task { await start() }
        case .ready:
            beginByTap()
        case .listening:
            wake.stop()
            backToReady()
        case .thinking, .speaking:
            interrupt()
        case .live:
            if liveSpeaking {
                // Cut Jarvis off but keep the conversation open.
                gemini.skipCurrentReply()
                liveTurnDone = true
                liveSpeaking = false
                gemini.setMicMuted(false)
                touchLive()
            } else {
                endLive()
            }
        }
    }

    // MARK: - Wiring

    private func wire() {
        wake.onWake = { [weak self] in self?.heardWakeWord() }
        wake.onCommand = { [weak self] text in self?.handleRequest(text) }
        wake.onNothingHeard = { [weak self] in self?.backToReady() }
        speaker.onFinished = { [weak self] in self?.speakerFinished() }

        gemini.onUserText = { [weak self] text, isFinal in self?.liveUserText(text, isFinal: isFinal) }
        gemini.onReplyText = { [weak self] text in
            guard let self, self.phase == .live else { return }
            self.replyText = text
            self.touchLive()
        }
        gemini.onReplyStarted = { [weak self] in self?.liveReplyStarted() }
        gemini.onTurnComplete = { [weak self] in self?.liveTurnComplete() }
        gemini.onInterrupted = { [weak self] in
            guard let self else { return }
            self.liveTurnDone = true
            self.liveSpeaking = false
            self.gemini.setMicMuted(false)
            self.touchLive()
        }
        gemini.onEnded = { [weak self] reason in self?.liveEnded(reason) }

        audio.onPlaybackFinished("assistant") { [weak self] in self?.playbackFinished() }
        glasses.onVideoFrame = { [weak self] image in self?.forwardFrame(image) }

        // Switching AI mid-conversation ends the conversation; wake-word on/off applies at once.
        settings.$brain.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            if self.phase == .live { self.endLive() }
        }.store(in: &cancellables)
        settings.$wakeWordEnabled.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.phase == .ready else { return }
            self.backToReady()
        }.store(in: &cancellables)
    }

    // MARK: - Ready / requests

    private func backToReady() {
        phase = .ready
        // A connection opened when the wake word was heard but never used: close it.
        if gemini.state != .idle { gemini.disconnect() }
        if settings.wakeWordEnabled && speechAuthorized {
            wake.startWaiting()
        } else {
            wake.stop()
        }
    }

    /// The AI to use right now: the one chosen in Settings, unless it isn't set up and the other
    /// one is (e.g. Gemini chosen but no key saved, while ChatGPT is signed in).
    var activeBrain: BrainKind {
        switch settings.brain {
        case .gemini:
            return !settings.hasGeminiKey && chatgpt.isSignedIn ? .chatgpt : .gemini
        case .chatgpt:
            return !chatgpt.isSignedIn && settings.hasGeminiKey ? .gemini : .chatgpt
        }
    }

    private func beginByTap() {
        userText = ""
        replyText = ""
        if activeBrain == .gemini {
            startLive(firstText: nil)
            return
        }
        guard speechAuthorized else {
            errorText = "Turn on Speech Recognition for Jarvis in iPhone Settings."
            return
        }
        phase = .listening
        wake.startCapturing()
    }

    private func heardWakeWord() {
        cue()
        userText = ""
        replyText = ""
        phase = .listening
        // Gemini: open the connection while the request is still being spoken.
        if activeBrain == .gemini && settings.hasGeminiKey {
            let key = settings.geminiKey
            let voice = settings.geminiVoice
            Task { try? await self.gemini.connect(apiKey: key, voice: voice) }
        }
    }

    private func handleRequest(_ text: String) {
        userText = text
        replyText = ""
        switch activeBrain {
        case .gemini:
            startLive(firstText: text)
        case .chatgpt:
            answerWithChatGPT(text)
        }
    }

    private func answerWithChatGPT(_ text: String) {
        if let command = MemoryCommand.parse(text) {
            handleMemory(command)
        } else {
            askChatGPT(text)
        }
    }

    // MARK: - ChatGPT

    private func askChatGPT(_ text: String) {
        guard chatgpt.isSignedIn else {
            showError(ChatGPTError.notSignedIn)
            return
        }
        phase = .thinking
        turnTask?.cancel()
        turnTask = Task { [weak self] in
            guard let self else { return }
            do {
                var image: Data?
                if Persona.asksToSee(text) {
                    guard self.glasses.isRegistered else {
                        self.say("I can't see anything yet. Connect your glasses in settings first.", thenListen: false)
                        return
                    }
                    self.replyText = "Looking…"
                    image = await self.glasses.takePhoto()
                    guard !Task.isCancelled else { return }
                    if image == nil {
                        self.say("I couldn't get a picture from your glasses. Please try again.", thenListen: false)
                        return
                    }
                }
                self.speaker.begin()
                let reply = try await self.chatgpt.reply(to: text, image: image) { [weak self] partial in
                    guard let self, self.phase == .thinking || self.phase == .speaking else { return }
                    self.replyText = partial
                    self.phase = .speaking
                    self.speaker.feed(partial, final: false)
                }
                guard !Task.isCancelled, self.phase == .thinking || self.phase == .speaking else { return }
                self.replyText = reply
                self.lastReply = reply
                self.phase = .speaking
                self.listenAfterSpeaking = true
                self.speaker.feed(reply, final: true)
            } catch {
                guard !Task.isCancelled else { return }
                self.showError(error)
            }
        }
    }

    private func handleMemory(_ command: MemoryCommand) {
        let reply: String
        switch command {
        case .save(let fact) where fact.isEmpty:
            reply = lastReply.isEmpty ? "What should I remember? Say \"remember that\", then the thing to keep." : memory.add(lastReply)
        case .save(let fact):
            reply = memory.add(fact)
        case .forgetLast:
            reply = memory.forgetLast()
        case .list:
            reply = memory.spokenSummary()
        }
        say(reply, thenListen: true)
    }

    /// Speak a short reply with the ChatGPT voice.
    private func say(_ text: String, thenListen: Bool) {
        replyText = text
        phase = .speaking
        listenAfterSpeaking = thenListen
        speaker.say(text)
    }

    private func speakerFinished() {
        guard phase == .speaking || phase == .thinking else { return }
        if listenAfterSpeaking && speechAuthorized {
            // A few seconds for a follow-up, no "Hey Jarvis" needed.
            phase = .listening
            userText = ""
            wake.startCapturing()
        } else {
            listenAfterSpeaking = true
            backToReady()
        }
    }

    private func interrupt() {
        turnTask?.cancel()
        turnTask = nil
        phase = .ready          // first, so the speaker's "finished" doesn't start a follow-up
        speaker.stop()
        backToReady()
    }

    // MARK: - Gemini Live

    private func startLive(firstText: String?) {
        guard settings.hasGeminiKey else {
            showError(GeminiError.noKey)
            return
        }
        wake.stop()
        phase = .live
        liveSpeaking = false
        endWhenQuiet = false
        if let firstText { userText = firstText }
        replyText = ""
        touchLive()

        let key = settings.geminiKey
        let voice = settings.geminiVoice
        turnTask?.cancel()
        turnTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.gemini.connect(apiKey: key, voice: voice)
                guard self.phase == .live else {
                    self.gemini.disconnect()
                    return
                }
                self.audio.setVoiceProcessing(true)
                self.gemini.setMicMuted(false)
                self.gemini.setMicStreaming(true)
                if let firstText {
                    if Persona.asksToSee(firstText) { await self.startSeeing() }
                    if Self.isGoodbye(firstText) { self.endWhenQuiet = true }
                    self.gemini.sendText(firstText)
                } else {
                    self.cue()
                }
                self.watchLive()
            } catch GeminiError.cancelled {
                // The conversation was ended while connecting: nothing to say.
            } catch {
                guard self.phase == .live else { return }
                self.phase = .ready
                self.cleanUpLive()
                // Gemini isn't working: answer with ChatGPT instead, if it's signed in.
                if self.chatgpt.isSignedIn {
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.errorText = "\(reason) Using ChatGPT instead."
                    if let firstText {
                        self.answerWithChatGPT(firstText)
                    } else if self.speechAuthorized {
                        self.phase = .listening
                        self.cue()
                        self.wake.startCapturing()
                    }
                    return
                }
                self.showError(error)
            }
        }
    }

    func endLive() {
        guard phase == .live else { return }
        phase = .ready          // first, so callbacks below don't re-enter
        cleanUpLive()
        backToReady()
    }

    private func cleanUpLive() {
        liveWatch?.cancel()
        liveWatch = nil
        turnTask?.cancel()
        turnTask = nil
        gemini.setMicStreaming(false)
        gemini.disconnect()
        audio.stopPlayback()
        stopSeeing()
        audio.setVoiceProcessing(false)
        liveSpeaking = false
        liveTurnDone = true
        endWhenQuiet = false
    }

    private func liveEnded(_ reason: String?) {
        guard phase == .live else { return }
        phase = .ready
        cleanUpLive()
        if let reason { errorText = reason }
        backToReady()
    }

    private func liveUserText(_ text: String, isFinal: Bool) {
        guard phase == .live else { return }
        userText = text
        touchLive()
        guard isFinal else { return }
        if !seeing && Persona.asksToSee(text) {
            Task { await self.startSeeing() }
        }
        if Self.isGoodbye(text) { endWhenQuiet = true }
    }

    private func liveReplyStarted() {
        guard phase == .live else { return }
        liveTurnDone = false
        liveSpeaking = true
        replyText = ""
        touchLive()
        // On the glasses there's no echo cancellation: don't let Jarvis hear itself.
        if audio.onGlasses { gemini.setMicMuted(true) }
    }

    private func liveTurnComplete() {
        guard phase == .live else { return }
        liveTurnDone = true
        touchLive()
        if !replyText.isEmpty { lastReply = replyText }
        if !audio.isPlaying { liveReplyFinished() }
    }

    private func playbackFinished() {
        // Audio can run dry between network chunks: only the end of the whole turn counts.
        guard phase == .live, liveTurnDone else { return }
        liveReplyFinished()
    }

    private func liveReplyFinished() {
        liveSpeaking = false
        gemini.setMicMuted(false)
        touchLive()
        if endWhenQuiet { endLive() }
    }

    private func touchLive() {
        lastLiveActivity = Date()
    }

    /// Close the conversation after a quiet spell.
    private func watchLive() {
        liveWatch?.cancel()
        liveWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.phase == .live else { return }
                if self.audio.isPlaying { self.touchLive() }
                if Date().timeIntervalSince(self.lastLiveActivity) > 25 {
                    self.endLive()
                    return
                }
            }
        }
    }

    private static func isGoodbye(_ text: String) -> Bool {
        let lower = text.lowercased()
        return Persona.goodbyes.contains { lower.contains($0) }
    }

    // MARK: - Glasses camera (Gemini)

    /// Start the glasses camera and show Gemini the first frame straight away, so a question like
    /// "what am I looking at?" is answered from a real view.
    private func startSeeing() async {
        guard glasses.isRegistered, !seeing else { return }
        if !glasses.isStreaming { await glasses.startStreaming() }
        seeing = glasses.isStreaming
        guard seeing else { return }
        let deadline = Date().addingTimeInterval(3)
        while glasses.lastFrame == nil && Date() < deadline && phase == .live {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if let frame = glasses.lastFrame, let jpeg = frame.jpegData(compressionQuality: 0.5) {
            lastFrameForwarded = Date()
            gemini.sendImage(jpeg)
        }
    }

    private func stopSeeing() {
        guard seeing else { return }
        seeing = false
        Task { await self.glasses.stopStreaming() }
    }

    private func forwardFrame(_ image: UIImage) {
        guard seeing, phase == .live, Date().timeIntervalSince(lastFrameForwarded) >= 1 else { return }
        lastFrameForwarded = Date()
        guard let jpeg = image.jpegData(compressionQuality: 0.5) else { return }
        gemini.sendImage(jpeg)
    }

    // MARK: - Errors and cues

    private func showError(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        errorText = message
        if phase == .live { phase = .ready }
        say(Self.spoken(error), thenListen: false)
    }

    private static func spoken(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost:
                return "I can't reach the internet right now."
            case .timedOut:
                return "That took too long. Please try again."
            default:
                break
            }
        }
        if let gemini = error as? GeminiError {
            switch gemini {
            case .noKey: return "Add your free Gemini key in settings first."
            case .badKey: return "Your Gemini key didn't work. Please check it in settings."
            case .quota: return "Gemini's free limit is used up for now. Try again later, or switch to ChatGPT in settings."
            default: return "I couldn't reach Gemini. Please check your internet connection."
            }
        }
        if let chat = error as? ChatGPTError {
            switch chat {
            case .notSignedIn: return "Sign in to ChatGPT in settings first."
            default: return "ChatGPT didn't answer. ChatGPT sign-in needs a Plus or Pro plan."
            }
        }
        return "Sorry, something went wrong. Please try again."
    }

    /// A short soft tone through the current speaker (glasses or phone): "I'm listening".
    private func cue() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let rate = 24000.0
        let count = Int(rate * 0.12)
        var samples = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / rate
            let envelope = sin(Double.pi * Double(i) / Double(count))
            samples[i] = Float(0.18 * envelope * sin(2 * Double.pi * 880 * t))
        }
        audio.play(samples: samples)
    }
}
