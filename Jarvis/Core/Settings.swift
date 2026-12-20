// Jarvis - Settings.swift
// Everything the user can change, saved on the phone. Secrets (the Gemini key) live in the
// Keychain; the rest in UserDefaults.

import Combine
import Foundation
import Security

/// Which AI answers.
enum BrainKind: String, CaseIterable, Identifiable {
    case gemini
    case chatgpt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemini: return "Gemini Live"
        case .chatgpt: return "ChatGPT"
        }
    }

    var detail: String {
        switch self {
        case .gemini: return "Most natural voice and fastest replies. You can interrupt it. Uses a free Google AI Studio key."
        case .chatgpt: return "Answers from your ChatGPT Plus or Pro plan, spoken by the voice you pick below."
        }
    }
}

/// How ChatGPT's answers are spoken (Gemini always speaks with its own voice).
enum ReplyVoiceKind: String, CaseIterable, Identifiable {
    case natural
    case apple

    var id: String { rawValue }

    var title: String {
        switch self {
        case .natural: return "Natural (on-device)"
        case .apple: return "Apple voice"
        }
    }
}

/// One natural voice the user can pick.
struct VoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
}

@MainActor
final class JarvisSettings: ObservableObject {
    static let shared = JarvisSettings()

    /// Gemini Live voices (Google's HD voices).
    static let geminiVoices = ["Charon", "Orus", "Puck", "Fenrir", "Kore", "Aoede", "Leda", "Zephyr"]

    /// Natural on-device voices (Kokoro). b = British, a = American; m = male, f = female.
    static let naturalVoices: [VoiceOption] = [
        VoiceOption(id: "bm_george", name: "George (British)"),
        VoiceOption(id: "bm_lewis", name: "Lewis (British)"),
        VoiceOption(id: "am_michael", name: "Michael (American)"),
        VoiceOption(id: "am_adam", name: "Adam (American)"),
        VoiceOption(id: "bf_emma", name: "Emma (British)"),
        VoiceOption(id: "af_heart", name: "Heart (American)"),
        VoiceOption(id: "af_bella", name: "Bella (American)"),
    ]

    @Published var brain: BrainKind { didSet { defaults.set(brain.rawValue, forKey: Keys.brain) } }
    @Published var geminiVoice: String { didSet { defaults.set(geminiVoice, forKey: Keys.geminiVoice) } }
    @Published var replyVoice: ReplyVoiceKind { didSet { defaults.set(replyVoice.rawValue, forKey: Keys.replyVoice) } }
    @Published var naturalVoice: String { didSet { defaults.set(naturalVoice, forKey: Keys.naturalVoice) } }
    @Published var wakeWordEnabled: Bool { didSet { defaults.set(wakeWordEnabled, forKey: Keys.wakeWord) } }
    @Published var chatGPTModel: String { didSet { defaults.set(chatGPTModel, forKey: Keys.chatGPTModel) } }
    /// The Gemini Live model found to work, when Google retires the default one. Empty = default.
    @Published var geminiModel: String { didSet { defaults.set(geminiModel, forKey: Keys.geminiModel) } }
    @Published var hasOnboarded: Bool { didSet { defaults.set(hasOnboarded, forKey: Keys.onboarded) } }
    @Published var geminiKey: String { didSet { Keychain.set(geminiKey, account: Keys.geminiKey) } }

    var hasGeminiKey: Bool { !geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let brain = "jarvis.brain"
        static let geminiVoice = "jarvis.geminiVoice"
        static let replyVoice = "jarvis.replyVoice"
        static let naturalVoice = "jarvis.naturalVoice"
        static let wakeWord = "jarvis.wakeWord"
        static let chatGPTModel = "jarvis.chatGPTModel"
        static let geminiModel = "jarvis.geminiModel"
        static let onboarded = "jarvis.onboarded"
        static let geminiKey = "geminiKey"
    }

    private init() {
        let d = UserDefaults.standard
        brain = BrainKind(rawValue: d.string(forKey: Keys.brain) ?? "") ?? .gemini
        geminiVoice = d.string(forKey: Keys.geminiVoice) ?? "Charon"
        replyVoice = ReplyVoiceKind(rawValue: d.string(forKey: Keys.replyVoice) ?? "") ?? .natural
        naturalVoice = d.string(forKey: Keys.naturalVoice) ?? "bm_george"
        wakeWordEnabled = d.object(forKey: Keys.wakeWord) as? Bool ?? true
        chatGPTModel = d.string(forKey: Keys.chatGPTModel) ?? ""
        geminiModel = d.string(forKey: Keys.geminiModel) ?? ""
        hasOnboarded = d.bool(forKey: Keys.onboarded)
        geminiKey = Keychain.get(account: Keys.geminiKey) ?? ""
    }
}

// MARK: - Keychain

/// Minimal generic-password Keychain storage for this app's own secrets.
enum Keychain {
    private static var service: String { (Bundle.main.bundleIdentifier ?? "jarvis") + ".secrets" }

    static func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
