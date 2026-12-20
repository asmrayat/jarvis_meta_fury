// Jarvis - Persona.swift
// Who Jarvis is, and the instructions every AI gets.

import Foundation

enum Persona {
    static let name = "Jarvis"

    /// Everything we treat as the wake word, lowercased. Longer phrases first, so "hey jarvis, …"
    /// strips the whole "hey jarvis". Includes common mishearings over a Bluetooth mic.
    static let wakeVariants: [String] = [
        "hey jarvis", "hi jarvis", "hello jarvis", "ok jarvis", "okay jarvis", "hey, jarvis",
        "hay jarvis", "hey jervis", "hey javis", "hey jarvas", "hey jarvus", "hey jarvie",
        "hey travis", "hey davis", "a jarvis",
        "jarvis", "jervis", "jarvas", "jarvus",
    ]

    /// Phrases that bias speech recognition toward hearing the wake word.
    static let wakeHints = ["Hey Jarvis", "Jarvis", "Okay Jarvis"]

    /// Words that end a live Gemini conversation.
    static let goodbyes = ["goodbye", "good bye", "bye jarvis", "bye bye", "that's all", "that is all",
                           "stop listening", "go to sleep", "thanks jarvis that's all", "we're done"]

    /// Asking Jarvis to look through the glasses.
    static let visionPhrases = ["take a photo", "take a picture", "take photo", "take picture",
                                "what do you see", "what am i looking at", "what are you looking at",
                                "look at this", "what's in front of me", "what is in front of me",
                                "what is this", "what's this", "can you see", "see what i see",
                                "what you are seeing", "what you're seeing", "describe what you see",
                                "read this", "what does this say"]

    static func asksToSee(_ text: String) -> Bool {
        let lower = text.lowercased()
        return visionPhrases.contains { lower.contains($0) }
    }

    /// Instructions shared by both AIs.
    @MainActor
    static func instructions(camera: Bool, tools: String) -> String {
        let now = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        var text = """
        You are Jarvis, the user's personal AI assistant. You talk to them through their smart glasses or phone. You are calm, capable, warm and a little witty, like a trusted butler who is also brilliant.

        Keep replies short and natural for speaking aloud: usually one to three sentences, no lists, no markdown, no emoji. Give the answer first. Never say your own name in a reply.

        The current date and time is \(now) in the user's time zone.
        """
        if camera {
            text += "\n\nIf the user sends a photo or you can see their camera, describe only what is clearly visible and say so if you're unsure."
        }
        if !tools.isEmpty {
            text += "\n\n" + tools
        }
        text += MemoryStore.shared.promptSection()
        return text
    }
}

// MARK: - Sentence helpers

enum TextChunks {
    /// Index just past the last sentence end (. ! ? followed by a space or the end, or a newline).
    static func lastSentenceBoundary(in s: String) -> String.Index? {
        let terminators: Set<Character> = [".", "!", "?"]
        var boundary: String.Index?
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            let next = s.index(after: i)
            if c == "\n" {
                boundary = next
            } else if terminators.contains(c) && (next == s.endIndex || s[next] == " " || s[next] == "\n") {
                boundary = next
            }
            i = next
        }
        return boundary
    }

    /// Split text into trimmed sentences (the tail after the last terminator is the last one).
    static func sentences(_ s: String) -> [String] {
        let terminators: Set<Character> = [".", "!", "?"]
        var result: [String] = []
        var current = ""
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            current.append(c)
            let next = s.index(after: i)
            if c == "\n" || (terminators.contains(c) && (next == s.endIndex || s[next] == " " || s[next] == "\n")) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
            i = next
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { result.append(tail) }
        return result
    }
}
