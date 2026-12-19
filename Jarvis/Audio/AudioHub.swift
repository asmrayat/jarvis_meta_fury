// Jarvis - AudioHub.swift
// One audio engine for the whole app.
//
// - The microphone (phone or glasses) is tapped ONCE and handed to whoever is listening: the
//   wake-word recognizer, or the Gemini Live uplink.
// - Jarvis's voice (Gemini's audio, or the natural on-device voice) plays through the same
//   engine. On the phone's own mic and speaker, Apple's voice processing (echo cancellation) is
//   switched on during Gemini conversations, so you can interrupt Jarvis by talking.
// - On the glasses (Bluetooth), voice processing stays off: it stopped the glasses mic when the
//   camera was streaming. There, Jarvis mutes its mic while it talks instead.

import Combine
import AVFoundation
import Foundation

@MainActor
final class AudioHub: ObservableObject {
    static let shared = AudioHub()

    @Published private(set) var isRunning = false
    /// The microphone is the glasses (a Bluetooth headset), not the phone.
    @Published private(set) var onGlasses = false
    /// Jarvis's own audio is playing.
    @Published private(set) var isPlaying = false

    /// Called once all queued playback has finished (or was stopped). Keyed so several parts of
    /// the app can listen.
    private var playbackFinishedHandlers: [String: () -> Void] = [:]

    func onPlaybackFinished(_ id: String, _ handler: @escaping () -> Void) {
        playbackFinishedHandlers[id] = handler
    }

    private func notifyPlaybackFinished() {
        for handler in playbackFinishedHandlers.values { handler() }
    }

    /// Mono 24 kHz float: Gemini's output rate and Kokoro's.
    let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let fanout = MicFanout()
    private var voiceProcessing = false
    private var pendingBuffers = 0
    private var playbackEpoch = 0
    private var observers: [NSObjectProtocol] = []
    private var restartScheduled = false

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            Task { @MainActor in
                guard let self else { return }
                if type == .began {
                    self.isRunning = false
                } else {
                    self.scheduleRestart()
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor in
                // Glasses connected or disconnected: rebuild so the right mic is used.
                guard let self, reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
                self.scheduleRestart()
            }
        })
    }

    // MARK: - Start / stop

    /// Start the microphone (and the player). Safe to call again.
    func start() throws {
        guard !isRunning else { return }
        try configureSession()
        try buildAndStartEngine()
    }

    func stop() {
        stopPlayback()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }

    /// Echo cancellation on or off (restarts the engine). Ignored on the glasses.
    func setVoiceProcessing(_ on: Bool) {
        let wanted = on && !onGlasses
        guard wanted != voiceProcessing else { return }
        voiceProcessing = wanted
        rebuild()
    }

    // MARK: - Microphone

    /// Receive every microphone buffer. The handler runs on the audio thread: keep it quick and
    /// don't touch main-actor state from it.
    func addMicHandler(_ id: String, _ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        fanout.set(id, handler)
    }

    func removeMicHandler(_ id: String) {
        fanout.remove(id)
    }

    // MARK: - Playback

    /// Queue mono 24 kHz float samples.
    func play(samples: [Float]) {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: samples.count) }
        }
        schedule(buffer)
    }

    /// Queue 16-bit little-endian mono PCM at 24 kHz (what Gemini Live sends).
    func play(pcm16 data: Data) {
        let count = data.count / 2
        guard count > 0 else { return }
        var samples = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let ints = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                samples[i] = Float(Int16(littleEndian: ints[i])) / 32768.0
            }
        }
        play(samples: samples)
    }

    /// Stop talking now and drop anything queued.
    func stopPlayback() {
        playbackEpoch += 1
        pendingBuffers = 0
        if isRunning { player.stop() }
        if isPlaying {
            isPlaying = false
            notifyPlaybackFinished()
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        if !isRunning {
            do { try start() } catch {
                print("[AudioHub] Can't start for playback: \(error)")
                return
            }
        }
        pendingBuffers += 1
        isPlaying = true
        let epoch = playbackEpoch
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playbackEpoch == epoch else { return }
                self.pendingBuffers -= 1
                if self.pendingBuffers <= 0 {
                    self.pendingBuffers = 0
                    self.isPlaying = false
                    self.notifyPlaybackFinished()
                }
            }
        }
        if !player.isPlaying { player.play() }
    }

    // MARK: - Engine

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // .mixWithOthers keeps the glasses mic alive while their camera streams over Bluetooth.
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.mixWithOthers, .allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        // The glasses' Bluetooth mic only appears once the session is active.
        if let glasses = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) {
            try? session.setPreferredInput(glasses)
            onGlasses = true
        } else {
            onGlasses = false
        }
        if onGlasses && voiceProcessing { voiceProcessing = false }
    }

    private func buildAndStartEngine() throws {
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Don't turn other audio (music) right down while we listen.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioHubError.microphoneUnavailable
        }
        input.removeTap(onBus: 0)
        let fanout = self.fanout
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            fanout.deliver(buffer)
        }
        if player.engine == nil { engine.attach(player) }
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        engine.prepare()
        try engine.start()
        isRunning = true
        print("[AudioHub] Running — mic \(onGlasses ? "glasses" : "phone"), \(Int(format.sampleRate)) Hz, echo cancellation \(voiceProcessing ? "on" : "off")")
    }

    /// Tear the engine down and build a fresh one (voice processing can only change on a new engine).
    private func rebuild() {
        stopPlayback()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        isRunning = false
        do {
            try configureSession()
            try buildAndStartEngine()
        } catch {
            print("[AudioHub] Restart failed: \(error)")
        }
    }

    private func scheduleRestart() {
        guard !restartScheduled else { return }
        restartScheduled = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.restartScheduled = false
            self.rebuild()
        }
    }
}

enum AudioHubError: LocalizedError {
    case microphoneUnavailable
    var errorDescription: String? {
        "The microphone isn't available. If you're on a call, try again after it ends."
    }
}

/// Thread-safe list of microphone consumers (called from the audio thread).
final class MicFanout: @unchecked Sendable {
    private var handlers: [String: @Sendable (AVAudioPCMBuffer) -> Void] = [:]
    private let lock = NSLock()

    func set(_ id: String, _ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        lock.lock(); handlers[id] = handler; lock.unlock()
    }

    func remove(_ id: String) {
        lock.lock(); handlers[id] = nil; lock.unlock()
    }

    func deliver(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = Array(handlers.values)
        lock.unlock()
        for handler in current { handler(buffer) }
    }
}

/// Converts microphone buffers to 16 kHz mono 16-bit PCM (what Gemini Live expects).
final class PCM16Converter: @unchecked Sendable {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private let lock = NSLock()

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if sourceFormat == nil || sourceFormat! != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            sourceFormat = buffer.format
        }
        guard let converter else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0, let channel = output.int16ChannelData else { return nil }
        return Data(bytes: channel[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }
}
