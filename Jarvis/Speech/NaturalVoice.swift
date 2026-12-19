// Jarvis - NaturalVoice.swift
// The natural on-device voice: Kokoro-82M running on the iPhone (MLX). Free and offline after a
// one-time download. Audio plays through AudioHub.

import Combine
import Foundation
import MLX
import KokoroSwift

@MainActor
final class NaturalVoice: ObservableObject {
    static let shared = NaturalVoice()

    @Published private(set) var isDownloading = false
    @Published private(set) var downloadProgress: Double = 0
    @Published private(set) var downloadError: String?
    @Published private(set) var isReady = false

    private static let modelFile = "kokoro-v1_0.safetensors"
    private static let baseURL = "https://huggingface.co/prince-canuma/Kokoro-82M/resolve/main"

    private var engine: KokoroTTS?
    private var voices: [String: MLXArray] = [:]

    private var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NaturalVoice", isDirectory: true)
    }
    private var modelURL: URL { folder.appendingPathComponent(Self.modelFile) }
    private func voiceURL(_ name: String) -> URL {
        folder.appendingPathComponent("voices", isDirectory: true).appendingPathComponent("\(name).safetensors")
    }

    private init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        isReady = FileManager.default.fileExists(atPath: modelURL.path)
    }

    // MARK: - Download

    /// Download the voice model (a few hundred MB, once) plus the chosen voice.
    func download(voice: String) async {
        guard !isDownloading else { return }
        isDownloading = true
        downloadError = nil
        downloadProgress = 0
        defer { isDownloading = false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: modelURL.path) {
                try await fetch("\(Self.baseURL)/\(Self.modelFile)", to: modelURL) { [weak self] progress in
                    self?.downloadProgress = progress
                }
            }
            _ = try await loadVoice(voice)
            downloadProgress = 1
            isReady = true
        } catch {
            downloadError = "Download failed: \(error.localizedDescription)"
        }
    }

    func deleteDownload() {
        engine = nil
        voices.removeAll()
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        isReady = false
        downloadProgress = 0
    }

    // MARK: - Synthesis

    /// Turn one sentence into 24 kHz mono samples. Runs the model off the main thread.
    func synthesize(_ text: String, voice: String) async throws -> [Float] {
        let voiceArray = try await loadVoice(voice)
        let tts = try loadEngine()
        let language: Language = voice.hasPrefix("b") ? .enGB : .enUS
        return try await Task.detached(priority: .userInitiated) {
            let (audio, _) = try tts.generateAudio(voice: voiceArray, language: language, text: text, speed: 1.05)
            return audio
        }.value
    }

    private func loadEngine() throws -> KokoroTTS {
        if let engine { return engine }
        guard FileManager.default.fileExists(atPath: modelURL.path) else { throw NaturalVoiceError.notDownloaded }
        let created = KokoroTTS(modelPath: modelURL, g2p: .misaki)
        engine = created
        return created
    }

    private func loadVoice(_ name: String) async throws -> MLXArray {
        if let cached = voices[name] { return cached }
        let url = voiceURL(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await fetch("\(Self.baseURL)/voices/\(name).safetensors", to: url, progress: nil)
        }
        let arrays = try MLX.loadArrays(url: url)
        guard let voice = arrays["voice"] ?? arrays.values.first else { throw NaturalVoiceError.badVoice }
        voices[name] = voice
        return voice
    }

    // MARK: - Downloader with progress

    private func fetch(_ address: String, to destination: URL, progress: ((Double) -> Void)?) async throws {
        guard let url = URL(string: address) else { throw NaturalVoiceError.badVoice }
        let watcher = DownloadWatcher()
        var poll: Task<Void, Never>?
        if let progress {
            poll = Task { @MainActor in
                while !Task.isCancelled {
                    if let fraction = watcher.fraction { progress(fraction) }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            }
        }
        defer { poll?.cancel() }
        let (temporary, response) = try await URLSession.shared.download(from: url, delegate: watcher)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NaturalVoiceError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        progress?(1)
    }
}

/// Keeps hold of the download task so its progress can be read.
private final class DownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var task: URLSessionTask?
    private let lock = NSLock()

    var fraction: Double? {
        lock.lock(); defer { lock.unlock() }
        guard let task, task.countOfBytesExpectedToReceive > 0 else { return nil }
        return Double(task.countOfBytesReceived) / Double(task.countOfBytesExpectedToReceive)
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.lock(); self.task = task; lock.unlock()
    }
}

enum NaturalVoiceError: LocalizedError {
    case notDownloaded, badVoice, http(Int)
    var errorDescription: String? {
        switch self {
        case .notDownloaded: return "The natural voice isn't downloaded yet."
        case .badVoice: return "Couldn't load that voice."
        case .http(let code): return "The server answered \(code)."
        }
    }
}
