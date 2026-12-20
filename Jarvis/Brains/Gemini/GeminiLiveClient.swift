// Jarvis - GeminiLiveClient.swift
// Gemini Live: Gemini hears the microphone directly and answers with its own natural voice,
// streaming both ways over one WebSocket. Fastest and most natural option; you can talk over it.
// Uses Google Search by itself, and Jarvis's memory through a tool.

import Combine
import AVFoundation
import Foundation

@MainActor
final class GeminiLiveClient: ObservableObject {
    static let shared = GeminiLiveClient()

    enum State: Equatable {
        case idle
        case connecting
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    /// What the user is saying (so far), and whether that's the finished sentence.
    var onUserText: ((String, Bool) -> Void)?
    /// Jarvis's reply so far, this turn.
    var onReplyText: ((String) -> Void)?
    /// Jarvis started producing audio for a turn.
    var onReplyStarted: (() -> Void)?
    /// Jarvis finished its turn.
    var onTurnComplete: (() -> Void)?
    /// The user talked over Jarvis.
    var onInterrupted: (() -> Void)?
    /// The session closed by itself (reason for the user, if any).
    var onEnded: ((String?) -> Void)?

    /// Google's current Live model (free tier). If Google retires it, connect() finds the newest
    /// live model on the account by itself and remembers it.
    static let defaultModel = "gemini-3.8-live"
    private static let endpoint = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    private var socket: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var receiveTask: Task<Void, Never>?
    private var setupDone = false
    private let uplink = GeminiUplink()
    private var userText = ""
    private var replyText = ""
    private var replyStartedThisTurn = false
    private var skipRestOfTurn = false
    private var lastImageSent = Date.distantPast
    /// Bumped by disconnect(), so a connect still in progress gives up.
    private var sessionEpoch = 0

    private init() {}

    var isReady: Bool { state == .ready }

    // MARK: - Connect

    func connect(apiKey: String, voice: String) async throws {
        if state == .ready { return }
        if state == .connecting {
            // Already connecting (e.g. started when the wake word was heard): wait for it.
            for _ in 0..<200 where state == .connecting {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if state == .ready { return }
            if case .failed(let message) = state { throw GeminiError.setupFailed(message) }
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiError.noKey }
        state = .connecting
        sessionEpoch += 1
        let epoch = sessionEpoch

        let settings = JarvisSettings.shared
        var model = settings.geminiModel.isEmpty ? Self.defaultModel : settings.geminiModel
        var basicSetup = false
        var searchedModels = false
        var lastReason: String?

        for _ in 0..<3 {
            guard epoch == sessionEpoch else { throw GeminiError.cancelled }
            do {
                try await openSession(key: key, model: model, voice: voice, basic: basicSetup)
                guard epoch == sessionEpoch else {
                    close()
                    throw GeminiError.cancelled
                }
                state = .ready
                print("[Gemini] Connected to \(model)\(basicSetup ? " (basic setup)" : "")")
                return
            } catch GeminiError.cancelled {
                throw GeminiError.cancelled
            } catch {
                // Disconnected while connecting: stop quietly.
                guard epoch == sessionEpoch else { throw GeminiError.cancelled }
                let reason: String?
                if let geminiError = error as? GeminiError, case .setupFailed(let text) = geminiError {
                    reason = text
                } else {
                    reason = error.localizedDescription
                }
                lastReason = reason
                print("[Gemini] Setup failed with \(model): \(reason ?? "no reason given")")
                let lower = (reason ?? "").lowercased()
                if Self.isKeyProblem(lower) {
                    state = .failed(GeminiError.badKey.errorDescription ?? "")
                    throw GeminiError.badKey
                }
                if Self.isQuotaProblem(lower) {
                    state = .failed(GeminiError.quota.errorDescription ?? "")
                    throw GeminiError.quota
                }
                if Self.isOffline(lower) { break }
                // The model may have been retired: ask Google which live models this key can use.
                if !searchedModels && (reason == nil || Self.isModelProblem(lower)) {
                    searchedModels = true
                    if let found = await Self.findLiveModel(key: key), found != model {
                        print("[Gemini] Switching to \(found)")
                        model = found
                        settings.geminiModel = found
                        continue
                    }
                }
                // Something in the setup may not be accepted any more: retry with the basics only.
                if !basicSetup && (reason == nil || Self.isSetupProblem(lower)) {
                    basicSetup = true
                    continue
                }
                break
            }
        }
        guard epoch == sessionEpoch else { throw GeminiError.cancelled }
        let error = GeminiError.setupFailed(lastReason)
        state = .failed(error.errorDescription ?? "Couldn't start Gemini.")
        throw error
    }

    /// Open the socket and send the setup; returns once Gemini confirms it.
    private func openSession(key: String, model: String, voice: String, basic: Bool) async throws {
        close()
        var components = URLComponents(string: Self.endpoint)!
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration)
        let task = session.webSocketTask(with: components.url!)
        urlSession = session
        socket = task
        setupDone = false
        task.resume()
        startReceiving(task)

        do {
            try await send(setupMessage(model: model, voice: voice, basic: basic))
        } catch {
            let reason = closeReason(task) ?? error.localizedDescription
            close()
            throw GeminiError.setupFailed(reason)
        }
        for _ in 0..<80 where !setupDone {
            if socket !== task { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard setupDone, socket === task else {
            let reason = closeReason(task)
            if socket === task { close() }
            throw GeminiError.setupFailed(reason ?? (setupDone ? nil : "Gemini didn't answer in time."))
        }
        uplink.attach(task)
    }

    func disconnect() {
        guard socket != nil || state != .idle else { return }
        sessionEpoch += 1
        setMicStreaming(false)
        close()
        state = .idle
    }

    private func close() {
        uplink.attach(nil)
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        setupDone = false
        userText = ""
        replyText = ""
        replyStartedThisTurn = false
        skipRestOfTurn = false
    }

    // MARK: - Input

    /// Stream the microphone to Gemini.
    func setMicStreaming(_ on: Bool) {
        if on {
            let uplink = self.uplink
            AudioHub.shared.addMicHandler("gemini") { buffer in
                uplink.push(buffer)
            }
        } else {
            AudioHub.shared.removeMicHandler("gemini")
        }
    }

    /// Stop sending the mic while Jarvis talks (used on the glasses, where there's no echo
    /// cancellation and Jarvis would otherwise hear itself).
    func setMicMuted(_ muted: Bool) {
        uplink.setMuted(muted)
    }

    /// Stop Jarvis's current answer: drop the rest of this turn's audio (Gemini keeps sending it).
    func skipCurrentReply() {
        skipRestOfTurn = true
        AudioHub.shared.stopPlayback()
    }

    /// Ask something by text (e.g. what was said with the wake word).
    func sendText(_ text: String) {
        let message: [String: Any] = [
            "clientContent": [
                "turns": [["role": "user", "parts": [["text": text]]]],
                "turnComplete": true,
            ],
        ]
        Task { try? await send(message) }
    }

    /// Show Gemini a camera frame (at most one per second).
    func sendImage(_ jpeg: Data) {
        guard state == .ready, Date().timeIntervalSince(lastImageSent) >= 1 else { return }
        lastImageSent = Date()
        let message: [String: Any] = [
            "realtimeInput": ["video": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]],
        ]
        Task { try? await send(message) }
    }

    // MARK: - Setup

    /// The session setup. `basic` leaves out everything optional, in case Google stops accepting
    /// part of it.
    private func setupMessage(model: String, voice: String, basic: Bool) -> [String: Any] {
        let tools = "You can search the web with Google for anything current. Call the memory tool with action save when the user asks you to remember or not forget something, and with action forget when they ask you to forget it. If the user asks you to look at something, describe the latest camera image you received; if you have none, say you can't see anything yet."
        let memoryTool: [String: Any] = [
            "name": "memory",
            "description": "The user's long-term memory. action=save to remember a fact (content = the fact), action=forget to delete (query = a keyword), action=list to read them.",
            "parameters": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "description": "save, forget or list"],
                    "content": ["type": "string", "description": "The fact to remember"],
                    "query": ["type": "string", "description": "Keyword of the memory to forget"],
                ],
                "required": ["action"],
            ],
            // Answer only after the tool has run (newer models default to not waiting).
            "behavior": "BLOCKING",
        ]
        var generation: [String: Any] = ["responseModalities": ["AUDIO"]]
        if !basic {
            let speech: [String: Any] = ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]
            generation["speechConfig"] = speech
        }
        var setup: [String: Any] = [
            "model": "models/\(model)",
            "generationConfig": generation,
            "systemInstruction": ["parts": [["text": Persona.instructions(camera: true, tools: basic ? "" : tools)]]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
        ]
        if !basic {
            let detection: [String: Any] = [
                "disabled": false,
                "startOfSpeechSensitivity": "START_SENSITIVITY_HIGH",
                "endOfSpeechSensitivity": "END_SENSITIVITY_LOW",
                "prefixPaddingMs": 40,
                "silenceDurationMs": 500,
            ]
            let realtime: [String: Any] = [
                "automaticActivityDetection": detection,
                "activityHandling": "START_OF_ACTIVITY_INTERRUPTS",
            ]
            let search: [String: Any] = ["googleSearch": [String: Any]()]
            let functions: [String: Any] = ["functionDeclarations": [memoryTool]]
            let toolList: [[String: Any]] = [search, functions]
            setup["realtimeInputConfig"] = realtime
            setup["tools"] = toolList
        }
        return ["setup": setup]
    }

    // MARK: - Sending / receiving

    private func send(_ object: [String: Any]) async throws {
        guard let socket else { throw GeminiError.notConnected }
        let data = try JSONSerialization.data(withJSONObject: object)
        // Text frames, as Google's own SDKs send.
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func startReceiving(_ task: URLSessionWebSocketTask) {
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    let data: Data?
                    switch message {
                    case .data(let d): data = d
                    case .string(let s): data = Data(s.utf8)
                    @unknown default: data = nil
                    }
                    guard let data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    await self?.handle(json)
                } catch {
                    if !Task.isCancelled {
                        self?.handleClosed(task)
                    }
                    return
                }
            }
        }
    }

    private func handle(_ json: [String: Any]) async {
        if json["setupComplete"] != nil {
            setupDone = true
            return
        }
        if let content = json["serverContent"] as? [String: Any] {
            handleContent(content)
        }
        if let input = json["inputTranscription"] as? [String: Any] {
            handleContent(["inputTranscription": input])
        }
        if let toolCall = json["toolCall"] as? [String: Any] {
            await handleToolCall(toolCall)
        }
        if json["goAway"] != nil {
            print("[Gemini] Server is closing the session")
        }
    }

    private func handleContent(_ content: [String: Any]) {
        if let input = content["inputTranscription"] as? [String: Any], let fragment = input["text"] as? String, !fragment.isEmpty {
            userText = Self.merge(userText, fragment)
            onUserText?(userText.trimmingCharacters(in: .whitespacesAndNewlines), false)
        }

        if let output = content["outputTranscription"] as? [String: Any], let fragment = output["text"] as? String, !fragment.isEmpty {
            finishUserText()
            replyText += fragment
            onReplyText?(replyText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if let turn = content["modelTurn"] as? [String: Any], let parts = turn["parts"] as? [[String: Any]] {
            for part in parts {
                if let inline = part["inlineData"] as? [String: Any],
                   let base64 = inline["data"] as? String,
                   let audio = Data(base64Encoded: base64) {
                    if skipRestOfTurn { continue }
                    if !replyStartedThisTurn {
                        replyStartedThisTurn = true
                        finishUserText()
                        onReplyStarted?()
                    }
                    AudioHub.shared.play(pcm16: audio)
                }
            }
        }

        if content["interrupted"] as? Bool == true {
            AudioHub.shared.stopPlayback()
            skipRestOfTurn = false
            replyStartedThisTurn = false
            replyText = ""
            onInterrupted?()
        }

        if content["turnComplete"] as? Bool == true {
            finishUserText()
            skipRestOfTurn = false
            replyStartedThisTurn = false
            replyText = ""
            onTurnComplete?()
        }
    }

    private func finishUserText() {
        let finished = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        userText = ""
        if !finished.isEmpty { onUserText?(finished, true) }
    }

    private func handleToolCall(_ toolCall: [String: Any]) async {
        guard let calls = toolCall["functionCalls"] as? [[String: Any]] else { return }
        var responses: [[String: Any]] = []
        for call in calls {
            guard let name = call["name"] as? String else { continue }
            let args = call["args"] as? [String: Any] ?? [:]
            let result = name == "memory" ? MemoryTool.run(args) : "Unknown tool \(name)."
            var response: [String: Any] = ["name": name, "response": ["result": result]]
            if let id = call["id"] as? String { response["id"] = id }
            responses.append(response)
        }
        guard !responses.isEmpty else { return }
        try? await send(["toolResponse": ["functionResponses": responses]])
    }

    private func handleClosed(_ task: URLSessionWebSocketTask) {
        guard task === socket else { return }
        let reason = closeReason(task)
        let wasReady = state == .ready
        setMicStreaming(false)
        close()
        // While connecting, connect() reports the failure itself.
        if wasReady {
            state = .idle
            onEnded?(Self.friendly(reason))
        }
    }

    /// The server's reason for closing, if it gave one.
    private func closeReason(_ task: URLSessionWebSocketTask) -> String? {
        if let data = task.closeReason, let text = String(data: data, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        if task.closeCode != .invalid { return "Connection closed (code \(task.closeCode.rawValue))." }
        return nil
    }

    /// A short reason for the user.
    private static func friendly(_ reason: String?) -> String? {
        guard let reason else { return nil }
        let lower = reason.lowercased()
        if isKeyProblem(lower) { return GeminiError.badKey.errorDescription }
        if isQuotaProblem(lower) { return GeminiError.quota.errorDescription }
        return "Gemini ended the conversation: \(String(reason.prefix(140)))"
    }

    // MARK: - Reading Google's errors

    private static func isKeyProblem(_ lower: String) -> Bool {
        ["api key", "api_key", "permission denied", "permission_denied", "unauthenticated", "invalid key"].contains { lower.contains($0) }
    }

    private static func isQuotaProblem(_ lower: String) -> Bool {
        ["quota", "resource_exhausted", "resource exhausted", "rate limit", "too many requests"].contains { lower.contains($0) }
    }

    private static func isOffline(_ lower: String) -> Bool {
        ["offline", "not connected to the internet", "network connection was lost", "could not be found", "timed out"].contains { lower.contains($0) }
    }

    private static func isModelProblem(_ lower: String) -> Bool {
        ["not found", "listmodels", "bidigeneratecontent", "is not supported", "unknown model", "deprecated",
         "no longer available", "shut down", "retired", "model"].contains { lower.contains($0) }
    }

    private static func isSetupProblem(_ lower: String) -> Bool {
        ["invalid", "unknown name", "cannot find field", "not supported", "unsupported", "bad request",
         "code 1007", "code 1008"].contains { lower.contains($0) }
    }

    /// The best Live model this key can use: the newest "live" model, skipping translation,
    /// transcription and slower "extended thinking" ones.
    nonisolated static func findLiveModel(key: String) async -> String? {
        guard var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models") else { return nil }
        components.queryItems = [URLQueryItem(name: "key", value: key), URLQueryItem(name: "pageSize", value: "1000")]
        guard let url = components.url,
              let result = try? await URLSession.shared.data(from: url) else { return nil }
        let (data, response) = result
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return nil }
        var bestName: String?
        var bestScore = -Double.infinity
        for model in models {
            guard let fullName = model["name"] as? String,
                  let methods = model["supportedGenerationMethods"] as? [String],
                  methods.contains("bidiGenerateContent") else { continue }
            let name = fullName.hasPrefix("models/") ? String(fullName.dropFirst("models/".count)) : fullName
            guard let score = liveModelScore(name), score > bestScore else { continue }
            bestScore = score
            bestName = name
        }
        return bestName
    }

    nonisolated static func liveModelScore(_ name: String) -> Double? {
        let lower = name.lowercased()
        guard lower.contains("live") || lower.contains("native-audio") else { return nil }
        for unwanted in ["translate", "transcribe", "extended", "thinking", "tts", "image", "embedding"] where lower.contains(unwanted) {
            return nil
        }
        var score = 0.0
        if let range = lower.range(of: #"\d+(\.\d+)?"#, options: .regularExpression), let version = Double(lower[range]) {
            score = version * 10
        }
        if lower.contains("preview") || lower.contains("exp") { score -= 1 }
        if lower.contains("lite") { score -= 2 }
        return score
    }

    /// Joins transcription fragments that may overlap.
    nonisolated static func merge(_ current: String, _ fragment: String) -> String {
        guard !current.isEmpty else { return fragment }
        if fragment.hasPrefix(current) { return fragment }
        if current.hasSuffix(fragment) { return current }
        let maxOverlap = min(current.count, fragment.count)
        for overlap in stride(from: maxOverlap, through: 1, by: -1) where current.suffix(overlap) == fragment.prefix(overlap) {
            return current + String(fragment.dropFirst(overlap))
        }
        return current + fragment
    }
}

enum GeminiError: LocalizedError {
    case noKey
    case notConnected
    case badKey
    case quota
    case cancelled
    case setupFailed(String?)

    var errorDescription: String? {
        switch self {
        case .noKey:
            return "Add your free Gemini key in Settings."
        case .notConnected:
            return "Gemini isn't connected."
        case .badKey:
            return "Your Gemini key was rejected. Check it in Settings, or make a new one at aistudio.google.com."
        case .quota:
            return "Gemini's free limit is used up for now. Try again in a while, or switch to ChatGPT in Settings."
        case .cancelled:
            return "Cancelled."
        case .setupFailed(let reason):
            guard let reason else { return "Couldn't reach Gemini. Check your internet connection." }
            return "Couldn't start Gemini: \(String(reason.prefix(160)))"
        }
    }
}

/// Sends microphone audio to Gemini in ~100 ms chunks. Called from the audio thread.
final class GeminiUplink: @unchecked Sendable {
    private let converter = PCM16Converter()
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var pending = Data()
    private var muted = false

    func attach(_ task: URLSessionWebSocketTask?) {
        lock.lock(); socket = task; pending.removeAll(); lock.unlock()
    }

    func setMuted(_ value: Bool) {
        lock.lock(); muted = value; pending.removeAll(); lock.unlock()
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        guard let pcm = converter.convert(buffer) else { return }
        lock.lock()
        guard let socket, !muted else {
            pending.removeAll()
            lock.unlock()
            return
        }
        pending.append(pcm)
        guard pending.count >= 3200 else {   // 100 ms of 16 kHz 16-bit mono
            lock.unlock()
            return
        }
        let chunk = pending
        pending.removeAll(keepingCapacity: true)
        lock.unlock()

        let message: [String: Any] = [
            "realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": chunk.base64EncodedString()]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }
}
