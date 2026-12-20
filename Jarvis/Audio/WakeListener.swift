// Jarvis - WakeListener.swift
// Hears "Hey Jarvis" and then what you ask, using Apple's speech recognition (on the phone when
// it can: fast, private, and no server limits that would make an always-on listener go quiet).
//
// Two modes:
// - waiting:   listening for the wake word only.
// - capturing: listening to a request (after the wake word, after a tap, or for a follow-up).
//              The request ends when you pause, and is handed to `onCommand`.
//
// It never fails silently: if recognition keeps failing it switches from on-phone to online
// recognition, and if that fails too, `problem` says why (shown on the main screen).

import AVFoundation
import Combine
import Foundation
import Speech

@MainActor
final class WakeListener: ObservableObject {
    enum Mode: Equatable { case off, waiting, capturing }

    @Published private(set) var mode: Mode = .off
    /// The request being heard right now (wake word removed).
    @Published private(set) var liveText = ""
    /// While waiting: the last few words heard, so you can see Jarvis is listening.
    @Published private(set) var heard = ""
    /// Why listening isn't working, if it isn't.
    @Published private(set) var problem: String?
    /// "on iPhone" or "online", for the settings screen.
    @Published private(set) var engineName = ""

    /// The wake word was heard.
    var onWake: (() -> Void)?
    /// A finished request.
    var onCommand: ((String) -> Void)?
    /// The capture window ended and nothing was said.
    var onNothingHeard: (() -> Void)?

    /// Pause that ends a request.
    private static let endOfSpeechPause: TimeInterval = 1.1
    /// How long to wait for the first words after the wake word / a tap / a reply.
    private static let captureWindow: TimeInterval = 8
    /// Longest single request.
    private static let maxRequest: TimeInterval = 25
    /// Recognition tasks are recycled before Apple's ~1 minute limit.
    private static let recycleAfter: TimeInterval = 50
    private static let trimSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)

    private let recognizer: SFSpeechRecognizer? = WakeListener.makeRecognizer()
    private let requestBox = RecognitionRequestBox()
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var tick: Timer?
    private var retryTask: Task<Void, Never>?
    /// Use on-phone recognition while it works; switch to online if it keeps failing.
    private var useOnDevice = true
    private var quickFailures = 0

    private var commandStartOffset = 0
    private var command = ""
    private var lastChange = Date()
    private var captureStarted = Date()
    private var recognitionStarted = Date()

    init() {
        // A rebuilt audio engine may deliver a different format: start a fresh request.
        AudioHub.shared.onRestart("wake") { [weak self] in self?.audioRestarted() }
    }

    // MARK: - Permission

    static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    /// The phone's own English (en-GB, en-IN, en-AU…) hears its owner's accent best.
    nonisolated private static func makeRecognizer() -> SFSpeechRecognizer? {
        if let language = Locale.current.language.languageCode?.identifier, language == "en",
           let region = Locale.current.region?.identifier,
           let local = SFSpeechRecognizer(locale: Locale(identifier: "en-\(region)")) {
            return local
        }
        return SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    // MARK: - Control

    /// Listen for "Hey Jarvis".
    func startWaiting() {
        mode = .waiting
        liveText = ""
        heard = ""
        command = ""
        begin(hint: .search)
    }

    /// Listen to a request straight away (no wake word needed).
    func startCapturing() {
        mode = .capturing
        liveText = ""
        heard = ""
        command = ""
        commandStartOffset = 0
        captureStarted = Date()
        lastChange = Date()
        begin(hint: .dictation)
    }

    func stop() {
        mode = .off
        heard = ""
        endRecognition()
    }

    // MARK: - Recognition

    private func begin(hint: SFSpeechRecognitionTaskHint) {
        endRecognition()
        guard let recognizer else {
            problem = "Speech recognition isn't available on this iPhone."
            return
        }
        guard recognizer.isAvailable else {
            quickFailures += 1
            if quickFailures >= 3 {
                problem = "Speech recognition isn't available right now. Check your internet connection, and that Dictation is on (Settings → General → Keyboard → Enable Dictation)."
            }
            retryLater()
            return
        }
        generation += 1
        let current = generation

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = hint
        request.contextualStrings = Persona.wakeHints
        request.addsPunctuation = false
        let onDevice = useOnDevice && recognizer.supportsOnDeviceRecognition
        request.requiresOnDeviceRecognition = onDevice
        engineName = onDevice ? "on iPhone" : "online"
        requestBox.set(request)
        let box = requestBox
        AudioHub.shared.addMicHandler("wake") { buffer in
            box.append(buffer)
        }

        recognitionStarted = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error.map { error -> String in
                let ns = error as NSError
                return "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
            }
            Task { @MainActor in
                self?.handle(text: text, isFinal: isFinal, failure: failure, generation: current)
            }
        }

        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
    }

    private func endRecognition() {
        generation += 1
        retryTask?.cancel()
        retryTask = nil
        tick?.invalidate()
        tick = nil
        requestBox.endAudio()
        requestBox.set(nil)
        task?.cancel()
        task = nil
    }

    private func retryLater() {
        let wanted = mode
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled, self.mode == wanted, self.task == nil else { return }
            self.restartRecognition()
        }
    }

    /// Start a fresh recognition request in the current mode.
    private func restartRecognition() {
        switch mode {
        case .waiting:
            begin(hint: .search)
        case .capturing:
            if command.isEmpty {
                // Keep the same capture window going.
                commandStartOffset = 0
                begin(hint: .dictation)
            } else {
                commit()
            }
        case .off:
            break
        }
    }

    private func audioRestarted() {
        guard mode != .off else { return }
        restartRecognition()
    }

    private func handle(text: String?, isFinal: Bool, failure: String?, generation current: Int) {
        guard current == generation, mode != .off else { return }

        if let text, !text.isEmpty {
            quickFailures = 0
            if problem != nil { problem = nil }
            switch mode {
            case .waiting:
                heard = Self.tail(of: text)
                if let offset = Self.wakeOffset(in: text) {
                    mode = .capturing
                    heard = ""
                    commandStartOffset = offset
                    captureStarted = Date()
                    lastChange = Date()
                    command = Self.commandText(text, from: offset)
                    liveText = command
                    onWake?()
                }
            case .capturing:
                let updated = Self.commandText(text, from: commandStartOffset)
                if updated != command {
                    command = updated
                    liveText = updated
                    lastChange = Date()
                }
            case .off:
                break
            }
        }

        guard isFinal || failure != nil else { return }
        if mode == .capturing && !command.isEmpty {
            commit()
            return
        }
        // A recognizer that fails straight away shouldn't be restarted in a tight loop.
        if failure != nil && Date().timeIntervalSince(recognitionStarted) < 1.0 {
            quickFailures += 1
            print("[Wake] Recognition failed quickly (\(quickFailures)): \(failure ?? "")")
            if quickFailures >= 2 && useOnDevice {
                // On-phone recognition isn't working here (e.g. its language files are missing):
                // use Apple's online recognition instead.
                useOnDevice = false
            }
            if quickFailures >= 4 {
                problem = Self.explain(failure ?? "")
            }
            endRecognition()
            retryLater()
            return
        }
        restartRecognition()
    }

    private func onTick() {
        let now = Date()
        switch mode {
        case .waiting:
            if now.timeIntervalSince(recognitionStarted) > Self.recycleAfter {
                begin(hint: .search)
            }
        case .capturing:
            if !command.isEmpty {
                if now.timeIntervalSince(lastChange) >= Self.endOfSpeechPause
                    || now.timeIntervalSince(captureStarted) >= Self.maxRequest {
                    commit()
                }
            } else if now.timeIntervalSince(captureStarted) >= Self.captureWindow {
                mode = .off
                endRecognition()
                liveText = ""
                onNothingHeard?()
            }
        case .off:
            break
        }
    }

    private func commit() {
        let finished = command.trimmingCharacters(in: Self.trimSet)
        mode = .off
        endRecognition()
        command = ""
        liveText = finished
        if finished.isEmpty {
            onNothingHeard?()
        } else {
            onCommand?(finished)
        }
    }

    // MARK: - Wake word

    /// Character offset just after the wake word in `text`, or nil if it isn't there.
    static func wakeOffset(in text: String) -> Int? {
        let lower = text.lowercased()
        for variant in Persona.wakeVariants {
            if let range = lower.range(of: variant) {
                return lower.distance(from: lower.startIndex, to: range.upperBound)
            }
        }
        return nil
    }

    static func commandText(_ text: String, from offset: Int) -> String {
        guard offset > 0 else { return text.trimmingCharacters(in: trimSet) }
        guard offset < text.count else { return "" }
        return String(text.dropFirst(offset)).trimmingCharacters(in: trimSet)
    }

    /// The last few words of a transcript.
    private static func tail(of text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        return words.suffix(6).joined(separator: " ")
    }

    /// A plain-English reason for a recognition error.
    private static func explain(_ failure: String) -> String {
        let lower = failure.lowercased()
        if lower.contains("siri and dictation are disabled") || lower.contains("dictation") {
            return "Turn on Dictation so Jarvis can hear you: Settings → General → Keyboard → Enable Dictation."
        }
        if lower.contains("not authorized") || lower.contains("denied") {
            return "Allow Speech Recognition for Jarvis: Settings → Jarvis → Speech Recognition."
        }
        return "Jarvis can't understand speech right now: \(failure)"
    }
}

/// The current recognition request, reachable from the audio thread.
final class RecognitionRequestBox: @unchecked Sendable {
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let lock = NSLock()

    func set(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); request = newRequest; lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let current = request; lock.unlock()
        current?.append(buffer)
    }

    func endAudio() {
        lock.lock(); let current = request; lock.unlock()
        current?.endAudio()
    }
}
