// Jarvis - JarvisMemory.swift
// Long-term memory: "Jarvis, remember that my car is on level 3" saves a fact, and every AI
// backend then sees it in its system prompt, so "Jarvis, where did I park?" works days later.
//
// Facts are stored in AppSettings.memories (the existing Settings → Memories screen), so they can
// be viewed, edited and deleted there. Voice-saved facts are keyed by the time they were saved
// ("2026-12-18 23:45"), which keeps them in date order and tells the model when it was told.
//
// Two ways in, so it works with every backend:
// 1. `parse` — a deterministic voice command, handled before the AI sees the command. Works even
//    with small on-device models that can't call tools.
// 2. `MemoryTool` — a function-calling tool for natural phrasings ("keep in mind that…") on
//    ChatGPT sign-in / OpenAI / Grok and Gemini Live, where the audio goes straight to the model.

import Foundation

enum JarvisMemory {

    /// A memory voice command.
    enum Command: Equatable {
        /// Save this fact. Empty = "remember this" with nothing after it: save the last answer.
        case save(String)
        /// "Forget that": delete the most recently saved fact.
        case forgetLast
        /// "What do you remember?": read back the most recent facts.
        case list
    }

    // MARK: - Parsing

    /// Lead-ins that mean "save what follows". Longest first: the first match wins.
    private static let savePrefixes = [
        "please remember that ", "can you remember that ", "could you remember that ",
        "please remember this ", "please remember ", "can you remember ", "could you remember ",
        "remember that ", "remember this ", "remember ",
        "don't forget that ", "dont forget that ", "do not forget that ",
        "don't forget ", "dont forget ", "do not forget ",
        "keep in mind that ", "keep in mind ",
        "save to memory that ", "save to memory ", "save this to memory ", "save this in memory ",
        "add to memory ", "add to your memory ", "memorize that ", "memorise that ",
        "memorize ", "memorise ",
    ]

    /// "Remember this" with nothing else: save the last thing Jarvis said.
    private static let bareTargets: Set<String> = [
        "", "this", "that", "it", "this one", "that one", "this for me", "that for me",
        "save this to memory", "save this in memory", "save that to memory", "memorize this",
        "memorise this", "memorize that", "memorise that",
    ]

    /// After "remember", these start a QUESTION or a reminder, not a fact to save:
    /// "remember what I told you about…", "remember to buy milk" (that's a reminder).
    private static let notAFactStarts = [
        "what ", "when ", "where ", "who ", "how ", "why ", "which ", "if ", "whether ",
        "to ", "me ", "my face", "this person", "that person", "this face",
    ]

    private static let forgetLastPhrases: Set<String> = [
        "forget that", "forget it", "forget this", "forget the last thing",
        "forget the last thing i said", "forget what i just said", "forget the last memory",
        "delete that memory", "delete the last memory", "remove that memory",
        "remove the last memory", "never mind forget that", "scratch that forget it",
    ]

    private static let listPhrases: Set<String> = [
        "what do you remember", "what do you remember about me", "what have you remembered",
        "what have you remembered about me", "list my memories", "what are my memories",
        "read my memories", "what's in your memory", "what is in your memory",
        "what did i ask you to remember", "what did i tell you to remember",
    ]

    /// Returns the memory command in `command` (the wake word already stripped), or nil when it
    /// isn't one. Face commands ("remember this person as Sara") are left alone for face
    /// recognition.
    static func parse(_ command: String) -> Command? {
        let lower = normalize(command)
        guard !lower.isEmpty else { return nil }

        if lower.contains("person") || lower.contains("face")
            || lower.hasPrefix("remember this is ") || lower.hasPrefix("remember him")
            || lower.hasPrefix("remember her ") || lower.hasPrefix("remember them") {
            return nil
        }

        if forgetLastPhrases.contains(lower) { return .forgetLast }
        if listPhrases.contains(lower) { return .list }

        for prefix in savePrefixes {
            // Match "remember" alone too (prefix minus its trailing space).
            let bare = String(prefix.dropLast())
            if lower == bare { return .save("") }
            guard lower.hasPrefix(prefix) else { continue }
            let rest = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if bareTargets.contains(rest) { return .save("") }
            if notAFactStarts.contains(where: { rest.hasPrefix($0) }) { return nil }
            // Keep the user's original capitalisation for the saved text.
            let original = originalTail(of: command, droppingWords: prefix.split(separator: " ").count)
            return .save(original.isEmpty ? rest : original)
        }
        return nil
    }

    /// Lowercased, wake word gone, outer punctuation trimmed, apostrophes straightened.
    private static func normalize(_ text: String) -> String {
        var s = text.lowercased().replacingOccurrences(of: "’", with: "'")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        // Inner commas/colons: "remember, my code is 1234" / "remember this: …"
        s = s.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: ":", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        // Drop any wake words the recognizer left at the front ("hey jarvis remember …"). Must
        // match the words `originalTail` drops, so the two stay in step.
        let leads = ["jarvis ", "hey ", "ok ", "okay "]
        while let lead = leads.first(where: { s.hasPrefix($0) }) {
            s = String(s.dropFirst(lead.count))
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// The original-case text after the first `count` words (punctuation-tolerant).
    private static func originalTail(of text: String, droppingWords count: Int) -> String {
        // Split on spaces only, so commas INSIDE the fact survive ("level 3, bay 42"); a comma
        // stuck to a lead-in word ("Remember, my…") goes with that word.
        var words = text.split(separator: " ").map(String.init)
        // Drop a leading wake word the recognizer left in ("Jarvis remember …").
        while let first = words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters),
              ["jarvis", "hey", "ok", "okay"].contains(first) {
            words.removeFirst()
        }
        guard words.count > count else { return "" }
        return words.dropFirst(count).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    // MARK: - Storage

    /// Voice-saved facts are keyed "yyyy-MM-dd HH:mm" (sorts by date).
    private static let keyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static func isDateKey(_ key: String) -> Bool {
        key.count >= 16 && keyFormatter.date(from: String(key.prefix(16))) != nil
    }

    /// Save a fact. Returns what Jarvis should say.
    @MainActor
    @discardableResult
    static func save(_ fact: String) -> String {
        let text = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "What should I remember?" }
        let manager = SettingsManager.shared
        // Same fact already saved? Don't duplicate it.
        if manager.settings.memories.values.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
            return "I already remember that."
        }
        let base = keyFormatter.string(from: Date())
        var key = base
        var n = 2
        while manager.settings.memories[key] != nil {
            key = "\(base) #\(n)"
            n += 1
        }
        manager.setMemory(key: key, value: text)
        MetricsCollector.shared.count("memory_saved")
        return "Got it, I'll remember that."
    }

    /// Delete the most recently voice-saved fact.
    @MainActor
    static func forgetLast() -> String {
        let manager = SettingsManager.shared
        guard let key = manager.settings.memories.keys.filter(isDateKey).max() else {
            return "There's nothing I've been asked to remember yet."
        }
        let value = manager.settings.memories[key] ?? ""
        manager.deleteMemory(key: key)
        return value.isEmpty ? "Done, I've forgotten it." : "Done, I've forgotten that \(value)."
    }

    /// Delete every fact containing `match` (case-insensitive). Used by the AI tool.
    @MainActor
    static func forget(matching match: String) -> String {
        let needle = match.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return "Which memory should I forget?" }
        let manager = SettingsManager.shared
        let keys = manager.settings.memories.filter {
            $0.value.lowercased().contains(needle) || $0.key.lowercased().contains(needle)
        }.map { $0.key }
        guard !keys.isEmpty else { return "I don't have a memory about \(match)." }
        for key in keys { manager.deleteMemory(key: key) }
        return keys.count == 1 ? "Forgotten." : "Forgotten \(keys.count) memories."
    }

    /// Spoken summary of the most recent facts.
    @MainActor
    static func spokenList(limit: Int = 5) -> String {
        let facts = recentFacts(SettingsManager.shared.settings.memories, limit: limit)
        guard !facts.isEmpty else {
            return "Nothing yet. Say \"remember that\" and then the thing you want me to keep."
        }
        let total = SettingsManager.shared.settings.memories.count
        let intro = total == 1 ? "I remember one thing: " : "I remember \(total) things. The latest: "
        return intro + facts.map { $0.value }.joined(separator: ". ") + "."
    }

    /// Most recent facts first-by-date (date-keyed ones newest last), capped at `limit`.
    static func recentFacts(_ memories: [String: String], limit: Int) -> [(key: String, value: String)] {
        let sorted = memories.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
        return Array(sorted.suffix(limit))
    }

    // MARK: - Prompt

    /// The block every backend appends to its system prompt. Empty when there's nothing saved.
    static func promptSection(_ memories: [String: String], limit: Int = 60) -> String {
        let facts = recentFacts(memories, limit: limit)
        guard !facts.isEmpty else { return "" }
        var s = "\n\nYour long-term memory — facts the user asked you to remember (a date means when they told you). Use them whenever they're relevant, e.g. \"where did I park?\". Never invent memories that aren't listed here:"
        for fact in facts { s += "\n- \(fact.key): \(fact.value)" }
        return s
    }
}

// MARK: - AI tool

/// Lets ChatGPT / OpenAI / Grok and Gemini Live save and forget facts from natural speech
/// ("keep in mind that my sister's name is Priya").
struct MemoryTool: NativeTool {
    let name = "memory"
    let description = "The user's long-term memory about themselves and their life. Use action 'save' whenever the user asks you to remember, keep in mind or not forget a fact (content = the fact, written in the third person or as the user said it, e.g. 'My car is parked on level 3, bay 42'). Use 'forget' when they ask you to forget something (query = a keyword from that memory). Use 'list' to read all memories. Saved memories appear in your instructions in every future conversation. For to-dos with a time, use create_reminder instead; for place-tagged notes use note."
    let parametersSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "action": ["type": "string", "description": "save, forget, or list"],
            "content": ["type": "string", "description": "The fact to remember (for save)"],
            "query": ["type": "string", "description": "Keyword of the memory to forget (for forget)"],
        ],
        "required": ["action"],
    ]

    func execute(args: [String: Any]) async throws -> String {
        let action = (args["action"] as? String ?? "list").lowercased()
        let content = args["content"] as? String ?? ""
        let query = args["query"] as? String ?? content
        return await MainActor.run { () -> String in
            switch action {
            case "save", "remember", "add":
                return JarvisMemory.save(content)
            case "forget", "delete", "remove":
                return JarvisMemory.forget(matching: query)
            default:
                let all = JarvisMemory.recentFacts(SettingsManager.shared.settings.memories, limit: 60)
                guard !all.isEmpty else { return "No memories saved yet." }
                return all.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            }
        }
    }
}
