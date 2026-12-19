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

    /// Free-tier native-audio Live model.
    static let model = "models/gemini-2.5-flash-native-audio-preview-12-2025"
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

    private init() {}

    var isReady: Bool { state == .ready }

    // MARK: - Connect

    func connect(apiKey: String, voice: String) async throws {
        if state == .ready { return }
        if state == .connecting {
            // Already connecting (e.g. started when the wake word was heard): wait for it.
            for _ in 0..<100 where state == .connecting {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if state == .ready { return }
            if case .failed(let message) = state { throw GeminiError.setupFailed(message) }
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiError.noKey }
        state = .connecting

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
            try await send(setupMessage(voice: voice))
            for _ in 0..<60 where !setupDone {
                if socket == nil { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard setupDone, socket != nil else { throw GeminiError.setupFailed(closeReason(task)) }
            uplink.attach(task)
            state = .ready
            print("[Gemini] Connected")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            close()
            state = .failed(message)
            throw error
        }
    }

    func disconnect() {
        guard socket != nil || state != .idle else { return }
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

    private func setupMessage(voice: String) -> [String: Any] {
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
        ]
        return [
            "setup": [
                "model": Self.model,
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]],
                    "thinkingConfig": ["thinkingBudget": 0],
                ],
                "systemInstruction": ["parts": [["text": Persona.instructions(camera: true, tools: tools)]]],
                "realtimeInputConfig": [
                    "automaticActivityDetection": [
                        "disabled": false,
                        "startOfSpeechSensitivity": "START_SENSITIVITY_HIGH",
                        "endOfSpeechSensitivity": "END_SENSITIVITY_LOW",
                        "prefixPaddingMs": 40,
                        "silenceDurationMs": 500,
                    ],
                    "activityHandling": "START_OF_ACTIVITY_INTERRUPTS",
                    "turnCoverage": "TURN_INCLUDES_ALL_INPUT",
                ],
                "inputAudioTranscription": [String: Any](),
                "outputAudioTranscription": [String: Any](),
                "tools": [
                    ["googleSearch": [String: Any]()],
                    ["functionDeclarations": [memoryTool]],
                ],
            ],
        ]
    }

    // MARK: - Sending / receiving

    private func send(_ object: [String: Any]) async throws {
        guard let socket else { throw GeminiError.notConnected }
        let data = try JSONSerialization.data(withJSONObject: object)
        try await socket.send(.data(data))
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
        guard task === socket || !setupDone else { return }
        let reason = closeReason(task)
        let wasReady = state == .ready
        setMicStreaming(false)
        close()
        state = wasReady ? .idle : .failed(reason ?? "Couldn't connect to Gemini.")
        if wasReady { onEnded?(reason) }
    }

    /// A readable reason from the server's close frame (e.g. a rejected API key).
    private func closeReason(_ task: URLSessionWebSocketTask) -> String? {
        guard let data = task.closeReason, let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        if text.lowercased().contains("api key") { return "Your Gemini key was rejected. Check it in Settings." }
        return text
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
    case setupFailed(String?)

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your free Gemini key in Settings."
        case .notConnected: return "Gemini isn't connected."
        case .setupFailed(let reason): return reason ?? "Couldn't start Gemini. Check your key and internet connection."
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
        socket.send(.data(data)) { _ in }
    }
}
