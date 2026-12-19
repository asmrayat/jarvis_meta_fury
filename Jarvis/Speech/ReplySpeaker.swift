// Jarvis - ReplySpeaker.swift
// Speaks ChatGPT's replies sentence by sentence AS THEY ARRIVE, so Jarvis starts talking after the
// first sentence instead of waiting for the whole answer.
//
// Uses the natural on-device voice when it's chosen and downloaded, otherwise the best Apple voice
// installed on the phone (Premium or Enhanced voices sound much better than the default ones).

import Combine
import AVFoundation
import Foundation

@MainActor
final class ReplySpeaker: NSObject, ObservableObject {
    static let shared = ReplySpeaker()

    @Published private(set) var isSpeaking = false

    /// Called once everything queued has been spoken (or speech was stopped).
    var onFinished: (() -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var appleQueue = 0
    private var spokenCount = 0
    private var replyOpen = false

    // Natural voice: one sentence synthesising at a time, in order.
    private var naturalQueue: [String] = []
    private var naturalWorker: Task<Void, Never>?
    private var epoch = 0

    private override init() {
        super.init()
        synthesizer.delegate = self
        AudioHub.shared.onPlaybackFinished("speaker") { [weak self] in
            self?.checkFinished()
        }
    }

    private var useNatural: Bool {
        JarvisSettings.shared.replyVoice == .natural && NaturalVoice.shared.isReady
    }

    // MARK: - Streaming a reply

    /// A new reply is about to stream in.
    func begin() {
        stop(notify: false)
        replyOpen = true
        spokenCount = 0
        isSpeaking = true
    }

    /// Hand over the reply so far (all of it, growing). Complete sentences are spoken now; with
    /// `final` the rest is spoken too and the reply is closed.
    func feed(_ cumulative: String, final isFinal: Bool) {
        if !replyOpen { begin() }
        let start = cumulative.index(cumulative.startIndex, offsetBy: min(spokenCount, cumulative.count))
        let pending = String(cumulative[start...])

        if isFinal {
            let tail = pending.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { enqueue(tail) }
            spokenCount = cumulative.count
            replyOpen = false
            checkFinished()
            return
        }

        guard let boundary = TextChunks.lastSentenceBoundary(in: pending) else { return }
        let ready = String(pending[..<boundary]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready.count >= 2 else { return }
        enqueue(ready)
        spokenCount += pending.distance(from: pending.startIndex, to: boundary)
    }

    /// Say one short thing (confirmations, errors).
    func say(_ text: String) {
        begin()
        feed(text, final: true)
    }

    /// Stop talking now.
    func stop() {
        stop(notify: true)
    }

    private func stop(notify: Bool) {
        epoch += 1
        replyOpen = false
        naturalQueue.removeAll()
        naturalWorker?.cancel()
        naturalWorker = nil
        let wasSpeaking = isSpeaking
        // Mark silent BEFORE stopping playback: stopping fires the playback-finished callback,
        // which must not report this as a finished reply.
        isSpeaking = false
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        appleQueue = 0
        if AudioHub.shared.isPlaying { AudioHub.shared.stopPlayback() }
        if notify && wasSpeaking { onFinished?() }
    }

    // MARK: - Queue

    private func enqueue(_ text: String) {
        isSpeaking = true
        if useNatural {
            for sentence in TextChunks.sentences(text) { naturalQueue.append(sentence) }
            runNaturalWorker()
        } else {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = Self.bestAppleVoice
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
            utterance.pitchMultiplier = 0.95
            appleQueue += 1
            synthesizer.speak(utterance)
        }
    }

    private func runNaturalWorker() {
        guard naturalWorker == nil else { return }
        let myEpoch = epoch
        let voice = JarvisSettings.shared.naturalVoice
        naturalWorker = Task { @MainActor [weak self] in
            while let self, self.epoch == myEpoch, !self.naturalQueue.isEmpty {
                let sentence = self.naturalQueue.removeFirst()
                do {
                    let samples = try await NaturalVoice.shared.synthesize(sentence, voice: voice)
                    guard self.epoch == myEpoch else { return }
                    AudioHub.shared.play(samples: samples)
                } catch {
                    print("[Speaker] Natural voice failed, using Apple voice: \(error)")
                    guard self.epoch == myEpoch else { return }
                    let utterance = AVSpeechUtterance(string: sentence)
                    utterance.voice = Self.bestAppleVoice
                    self.appleQueue += 1
                    self.synthesizer.speak(utterance)
                }
            }
            guard let self, self.epoch == myEpoch else { return }
            self.naturalWorker = nil
            self.checkFinished()
        }
    }

    private func checkFinished() {
        guard isSpeaking, !replyOpen, naturalQueue.isEmpty, naturalWorker == nil,
              appleQueue <= 0, !AudioHub.shared.isPlaying else { return }
        isSpeaking = false
        onFinished?()
    }

    // MARK: - Apple voice

    /// The best English voice on this phone: Premium, then Enhanced, preferring the phone's own
    /// English (e.g. British) and a male voice for Jarvis.
    static let bestAppleVoice: AVSpeechSynthesisVoice? = {
        let preferredLanguage: String = {
            let region = Locale.current.region?.identifier ?? "US"
            return "en-\(region)"
        }()
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        func score(_ voice: AVSpeechSynthesisVoice) -> Int {
            var points = 0
            switch voice.quality {
            case .premium: points += 100
            case .enhanced: points += 50
            default: break
            }
            if voice.language == preferredLanguage { points += 20 }
            if voice.gender == .male { points += 10 }
            if voice.language == "en-GB" { points += 5 }
            return points
        }
        return english.max(by: { score($0) < score($1) }) ?? AVSpeechSynthesisVoice(language: "en-US")
    }()
}

extension ReplySpeaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.appleQueue -= 1
            self.checkFinished()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.appleQueue = max(0, self.appleQueue - 1)
        }
    }
}
