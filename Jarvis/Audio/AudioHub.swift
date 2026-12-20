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
//
// Self-healing: iOS stops an audio engine whenever the audio hardware changes (the glasses'
// Bluetooth mic switching on, a call, Siri, another app). The engine is rebuilt when that
// happens, and a watchdog rebuilds it if microphone audio ever stops arriving, so Jarvis never
// goes deaf until the app is restarted.

import Accelerate
import AVFoundation
import Combine
import Foundation

@MainActor
final class AudioHub: ObservableObject {
    static let shared = AudioHub()

    @Published private(set) var isRunning = false
    /// The microphone is the glasses (a Bluetooth headset), not the phone.
    @Published private(set) var onGlasses = false
    /// Jarvis's own audio is playing.
    @Published private(set) var isPlaying = false
    /// The microphone in use, e.g. "iPhone Microphone" or the glasses' name.
    @Published private(set) var inputName = ""
    /// Why the microphone isn't working, if it isn't.
    @Published private(set) var problem: String?

    /// Live microphone loudness for the screen.
    let meter = MicMeter()

    /// Mono 24 kHz float: Gemini's output rate and Kokoro's.
    let playbackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!

    private var playbackFinishedHandlers: [String: () -> Void] = [:]
    private var restartHandlers: [String: () -> Void] = [:]

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let fanout = MicFanout()
    private var voiceProcessing = false
    /// Someone wants the microphone on (set by `start`, cleared by `stop`).
    private var wantsRunning = false
    private var pendingBuffers = 0
    private var playbackEpoch = 0
    private var observers: [NSObjectProtocol] = []
    private var builtInputUID: String?
    private var rebuildTask: Task<Void, Never>?
    private var recentRebuilds: [Date] = []
    private var ticker: Timer?
    private var tickCount = 0
    private var interruptedSince: Date?
    /// The glasses' mic connected but sent only silence: use the iPhone's mic until the glasses
    /// reconnect.
    private var avoidGlassesMic = false
    private static let glassesSilentNotice = "No sound came from the glasses' microphone, so Jarvis is using the iPhone's microphone. Reconnect the glasses to try them again."

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            Task { @MainActor in
                guard let self else { return }
                if type == .began {
                    self.interruptedSince = Date()
                    self.isRunning = false
                } else {
                    self.interruptedSince = nil
                    self.requestRebuild("interruption ended")
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor in self?.routeChanged(reason) }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            let changed = note.object.map { ObjectIdentifier($0 as AnyObject) }
            Task { @MainActor in
                guard let self, let changed, changed == ObjectIdentifier(self.engine) else { return }
                self.requestRebuild("audio hardware changed")
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.requestRebuild("audio services reset") }
        })
    }

    // MARK: - Handlers

    func onPlaybackFinished(_ id: String, _ handler: @escaping () -> Void) {
        playbackFinishedHandlers[id] = handler
    }

    /// Called after the engine was rebuilt (the microphone format may have changed).
    func onRestart(_ id: String, _ handler: @escaping () -> Void) {
        restartHandlers[id] = handler
    }

    private func notifyPlaybackFinished() {
        for handler in playbackFinishedHandlers.values { handler() }
    }

    // MARK: - Start / stop

    /// Start the microphone (and the player). Safe to call again. If it fails, it keeps retrying
    /// by itself, and `problem` says why.
    func start() throws {
        let restarting = wantsRunning
        wantsRunning = true
        startTicker()
        if isRunning && engine.isRunning { return }
        rebuildTask?.cancel()
        rebuildTask = nil
        do {
            try buildEverything()
        } catch {
            problem = Self.describe(error)
            throw error
        }
        // Listeners must start fresh on a rebuilt engine (its format may differ).
        if restarting { for handler in restartHandlers.values { handler() } }
    }

    func stop() {
        wantsRunning = false
        rebuildTask?.cancel()
        rebuildTask = nil
        ticker?.invalidate()
        ticker = nil
        stopPlayback()
        teardownEngine()
    }

    /// Echo cancellation on or off (rebuilds the engine). Ignored on the glasses.
    func setVoiceProcessing(_ on: Bool) {
        let wanted = on && !onGlasses
        guard wanted != voiceProcessing else { return }
        voiceProcessing = wanted
        guard wantsRunning else { return }
        rebuildTask?.cancel()
        rebuildTask = nil
        rebuild(reason: wanted ? "echo cancellation on" : "echo cancellation off")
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
        if engine.isRunning { player.stop() }
        if isPlaying {
            isPlaying = false
            notifyPlaybackFinished()
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        if !engine.isRunning {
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

    private func buildEverything() throws {
        teardownEngine()
        try configureSession()
        try buildAndStartEngine()
        problem = avoidGlassesMic ? Self.glassesSilentNotice : nil
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // .mixWithOthers keeps the glasses mic alive while their camera streams over Bluetooth.
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.mixWithOthers, .allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        // The glasses' Bluetooth mic only appears once the session is active.
        let inputs = session.availableInputs ?? []
        if !avoidGlassesMic, let glasses = inputs.first(where: { $0.portType == .bluetoothHFP }) {
            try? session.setPreferredInput(glasses)
            onGlasses = true
        } else {
            // The iPhone's own microphone (iOS might otherwise pick the Bluetooth one by itself).
            try? session.setPreferredInput(inputs.first(where: { $0.portType == .builtInMic }))
            onGlasses = false
        }
        if onGlasses && voiceProcessing { voiceProcessing = false }
    }

    private func buildAndStartEngine() throws {
        let input = engine.inputNode
        if voiceProcessing {
            do {
                try input.setVoiceProcessingEnabled(true)
                // Don't turn other audio (music) right down while we listen.
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                print("[AudioHub] Echo cancellation unavailable: \(error)")
                voiceProcessing = false
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioHubError.microphoneUnavailable
        }
        input.removeTap(onBus: 0)
        fanout.resetClock()
        let fanout = self.fanout
        // nil format = the microphone's own format, so a route change can't make it mismatch.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            fanout.deliver(buffer)
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        engine.prepare()
        try engine.start()
        isRunning = true

        let route = AVAudioSession.sharedInstance().currentRoute
        builtInputUID = route.inputs.first?.uid
        inputName = route.inputs.first?.portName ?? ""
        if let port = route.inputs.first?.portType { onGlasses = port == .bluetoothHFP }
        print("[AudioHub] Running — mic \(inputName) (\(onGlasses ? "glasses" : "phone")), \(Int(format.sampleRate)) Hz, \(format.channelCount) ch, echo cancellation \(voiceProcessing ? "on" : "off")")
    }

    private func teardownEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        isRunning = false
    }

    /// Tear the engine down and build a fresh one now.
    private func rebuild(reason: String) {
        print("[AudioHub] Restarting: \(reason)")
        stopPlayback()
        do {
            try buildEverything()
        } catch {
            problem = Self.describe(error)
            isRunning = false
            print("[AudioHub] Restart failed: \(error)")
        }
        for handler in restartHandlers.values { handler() }
    }

    /// Rebuild soon (coalesces bursts of notifications; backs off if it keeps happening).
    private func requestRebuild(_ reason: String) {
        guard wantsRunning, rebuildTask == nil else { return }
        let now = Date()
        recentRebuilds = recentRebuilds.filter { now.timeIntervalSince($0) < 20 }
        let delay: Double = recentRebuilds.count >= 5 ? 5 : 0.4
        rebuildTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.rebuildTask = nil
            guard self.wantsRunning else { return }
            self.recentRebuilds.append(Date())
            self.rebuild(reason: reason)
        }
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
        let current = AVAudioSession.sharedInstance().currentRoute.inputs.first
        if let current {
            inputName = current.portName
            onGlasses = current.portType == .bluetoothHFP
        }
        guard wantsRunning else { return }
        if reason == .newDeviceAvailable {
            avoidGlassesMic = false
            requestRebuild("audio device connected")
        } else if reason == .oldDeviceUnavailable {
            requestRebuild("audio device disconnected")
        } else if let current, current.uid != builtInputUID {
            // Our own category changes land here too: only rebuild if the microphone really changed.
            requestRebuild("microphone changed to \(current.portName)")
        }
    }

    // MARK: - Meter + watchdog

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let snapshot = fanout.snapshot()
        var level: Float = 0
        if snapshot.age < 0.5 {
            let decibels = 20 * log10(max(snapshot.rms, 0.000_001))
            level = max(0, min(1, (decibels + 55) / 45))
        }
        if abs(level - meter.level) > 0.02 || (level == 0 && meter.level != 0) { meter.level = level }

        tickCount += 1
        guard tickCount % 10 == 0, wantsRunning, rebuildTask == nil else { return }
        // During a phone call or Siri the mic belongs to them; try again after a while anyway,
        // because iOS doesn't always say when an interruption ends.
        if let since = interruptedSince, Date().timeIntervalSince(since) < 8 { return }
        if !engine.isRunning {
            requestRebuild("engine had stopped")
        } else if snapshot.age > 2.5 {
            requestRebuild("no microphone audio for \(Int(snapshot.age)) s")
        } else if onGlasses && snapshot.silence > 15 {
            // A real microphone always picks up some noise; pure digital silence means the
            // Bluetooth mic isn't really sending.
            avoidGlassesMic = true
            requestRebuild("glasses microphone silent for \(Int(snapshot.silence)) s")
        }
    }

    private static func describe(_ error: Error) -> String {
        if let hubError = error as? AudioHubError { return hubError.errorDescription ?? "The microphone isn't working." }
        return "The microphone couldn't start (\((error as NSError).code)). Jarvis keeps trying."
    }
}

enum AudioHubError: LocalizedError {
    case microphoneUnavailable
    var errorDescription: String? {
        "The microphone isn't available right now (a call or another app may be using it). Jarvis keeps trying."
    }
}

/// Microphone loudness for the screen, 0…1.
@MainActor
final class MicMeter: ObservableObject {
    @Published fileprivate(set) var level: Float = 0
}

/// Thread-safe list of microphone consumers (called from the audio thread). Also remembers when
/// audio last arrived and how loud it was, for the watchdog and the meter.
final class MicFanout: @unchecked Sendable {
    private var handlers: [String: @Sendable (AVAudioPCMBuffer) -> Void] = [:]
    private var lastDelivery: UInt64 = DispatchTime.now().uptimeNanoseconds
    private var lastSound: UInt64 = DispatchTime.now().uptimeNanoseconds
    private var lastRMS: Float = 0
    private let lock = NSLock()

    func set(_ id: String, _ handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        lock.lock(); handlers[id] = handler; lock.unlock()
    }

    func remove(_ id: String) {
        lock.lock(); handlers[id] = nil; lock.unlock()
    }

    /// Treat "now" as the last delivery (a fresh engine gets a moment to start).
    func resetClock() {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock(); lastDelivery = now; lastSound = now; lastRMS = 0; lock.unlock()
    }

    func deliver(_ buffer: AVAudioPCMBuffer) {
        let rms = Self.rms(of: buffer)
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        lastDelivery = now
        if rms > 0 { lastSound = now }
        lastRMS = rms
        let current = Array(handlers.values)
        lock.unlock()
        for handler in current { handler(buffer) }
    }

    /// Seconds since audio last arrived, its loudness, and seconds of pure digital silence.
    func snapshot() -> (age: Double, rms: Float, silence: Double) {
        lock.lock()
        let last = lastDelivery
        let sound = lastSound
        let rms = lastRMS
        lock.unlock()
        let now = DispatchTime.now().uptimeNanoseconds
        let age = now > last ? Double(now - last) / 1_000_000_000 : 0
        let silence = now > sound ? Double(now - sound) / 1_000_000_000 : 0
        return (age, rms, silence)
    }

    private static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        guard buffer.frameLength > 0, let data = buffer.floatChannelData else { return 0 }
        let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
        var value: Float = 0
        vDSP_rmsqv(data[0], vDSP_Stride(stride), &value, vDSP_Length(buffer.frameLength))
        return value.isFinite ? value : 0
    }
}

/// Converts microphone buffers to 16 kHz mono 16-bit PCM (what Gemini Live expects). Takes the
/// first channel itself, so it works whatever the microphone delivers (echo cancellation can
/// report several channels).
final class PCM16Converter: @unchecked Sendable {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var sourceRate: Double = 0
    private let lock = NSLock()

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        let frames = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        guard frames > 0, rate > 0,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
              let out = mono.floatChannelData?[0] else { return nil }
        mono.frameLength = AVAudioFrameCount(frames)

        let channels = max(1, Int(buffer.format.channelCount))
        if let floats = buffer.floatChannelData {
            if buffer.format.isInterleaved && channels > 1 {
                let source = floats[0]
                for i in 0..<frames { out[i] = source[i * channels] }
            } else {
                out.update(from: floats[0], count: frames)
            }
        } else if let ints = buffer.int16ChannelData {
            let source = ints[0]
            let step = buffer.format.isInterleaved ? channels : 1
            for i in 0..<frames { out[i] = Float(source[i * step]) / 32768.0 }
        } else {
            return nil
        }

        lock.lock()
        defer { lock.unlock() }
        if converter == nil || sourceRate != rate {
            converter = AVAudioConverter(from: monoFormat, to: target)
            sourceRate = rate
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(frames) * target.sampleRate / rate) + 64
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
            return mono
        }
        guard status != .error, output.frameLength > 0, let channel = output.int16ChannelData else { return nil }
        return Data(bytes: channel[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }
}
