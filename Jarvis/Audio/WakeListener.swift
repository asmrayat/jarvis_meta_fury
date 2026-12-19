// Jarvis - WakeListener.swift
// Hears "Hey Jarvis" and then what you ask, using Apple's speech recognition ON the phone
// (fast, private, and no server limits that would make an always-on listener go quiet).
//
// Two modes:
// - waiting:   listening for the wake word only.
// - capturing: listening to a request (after the wake word, after a tap, or for a follow-up).
//              The request ends when you pause, and is handed to `onCommand`.

import Combine
import AVFoundation
import Foundation
import Speech

@MainActor
final class WakeListener: ObservableObject {
    enum Mode: Equatable { case off, waiting, capturing }

    @Published private(set) var mode: Mode = .off
    /// The request being heard right now (wake word removed).
    @Published private(set) var liveText = ""

    /// The wake word was heard.
    var onWake: (() -> Void)?
    /// A finished request.
    var onCommand: ((String) -> Void)?
    /// The capture window ended and nothing was said.
    var onNothingHeard: (() -> Void)?

    /// Pause that ends a request. On-device recognition updates often, so this can be short.
    private static let endOfSpeechPause: TimeInterval = 1.1
    /// How long to wait for the first words after the wake word / a tap / a reply.
    private static let captureWindow: TimeInterval = 7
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

    private var commandStartOffset = 0
    private var command = ""
    private var lastChange = Date()
    private var captureStarted = Date()
    private var recognitionStarted = Date()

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
        command = ""
        begin(hint: .search)
    }

    /// Listen to a request straight away (no wake word needed).
    func startCapturing() {
        mode = .capturing
        liveText = ""
        command = ""
        commandStartOffset = 0
        captureStarted = Date()
        lastChange = Date()
        begin(hint: .dictation)
    }

    func stop() {
        mode = .off
        endRecognition()
    }

    // MARK: - Recognition

    private func begin(hint: SFSpeechRecognitionTaskHint) {
        endRecognition()
        guard let recognizer, recognizer.isAvailable else {
            print("[Wake] Speech recognition unavailable — retrying shortly")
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
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        requestBox.set(request)
        let box = requestBox
        AudioHub.shared.addMicHandler("wake") { buffer in
            box.append(buffer)
        }

        recognitionStarted = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                self?.handle(text: text, isFinal: isFinal, failed: failed, generation: current)
            }
        }

        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
    }

    private func endRecognition() {
        generation += 1
        tick?.invalidate()
        tick = nil
        requestBox.endAudio()
        requestBox.set(nil)
        task?.cancel()
        task = nil
    }

    private func retryLater() {
        let wanted = mode
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard self.mode == wanted, self.task == nil else { return }
            if wanted == .waiting {
                self.startWaiting()
            } else if wanted == .capturing {
                self.commandStartOffset = 0
                self.begin(hint: .dictation)
            }
        }
    }

    private func handle(text: String?, isFinal: Bool, failed: Bool, generation current: Int) {
        guard current == generation, mode != .off else { return }

        if let text, !text.isEmpty {
            switch mode {
            case .waiting:
                if let offset = Self.wakeOffset(in: text) {
                    mode = .capturing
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

        guard isFinal || failed else { return }
        if mode == .capturing && !command.isEmpty {
            commit()
            return
        }
        // A recognizer that fails instantly (busy, offline model loading) shouldn't be
        // restarted in a tight loop.
        if Date().timeIntervalSince(recognitionStarted) < 0.5 {
            endRecognition()
            retryLater()
            return
        }
        if mode == .capturing {
            // The recognizer stopped before any words: keep the same capture window going.
            commandStartOffset = 0
            begin(hint: .dictation)
        } else if mode == .waiting {
            begin(hint: .search)
        }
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
