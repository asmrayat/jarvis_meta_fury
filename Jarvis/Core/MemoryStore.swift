// Jarvis - MemoryStore.swift
// Long-term memory: "Jarvis, remember that my car is on level 3" saves a fact, and every AI
// conversation gets the saved facts in its instructions, so "where did I park?" works days later.
// Facts are stored as JSON on the phone and can be edited in Settings → Memory.

import Combine
import Foundation

struct MemoryItem: Codable, Identifiable, Equatable {
    let id: UUID
    var text: String
    let date: Date
}

@MainActor
final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()

    @Published private(set) var items: [MemoryItem] = []

    private let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("jarvis-memories.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([MemoryItem].self, from: data) {
            items = saved
        }
    }

    // MARK: - Changes (each returns what Jarvis should say)

    @discardableResult
    func add(_ fact: String) -> String {
        let text = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "What should I remember?" }
        if items.contains(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) {
            return "I already remember that."
        }
        items.append(MemoryItem(id: UUID(), text: text, date: Date()))
        save()
        return "Got it, I'll remember that."
    }

    func update(_ item: MemoryItem, text: String) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        items[index].text = clean
        save()
    }

    func delete(_ item: MemoryItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func forgetLast() -> String {
        guard let last = items.last else { return "There's nothing I've been asked to remember yet." }
        items.removeLast()
        save()
        return "Done, I've forgotten that \(last.text)."
    }

    func forget(matching query: String) -> String {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return "Which memory should I forget?" }
        let before = items.count
        items.removeAll { $0.text.lowercased().contains(needle) }
        let removed = before - items.count
        guard removed > 0 else { return "I don't have a memory about \(query)." }
        save()
        return removed == 1 ? "Forgotten." : "Forgotten \(removed) memories."
    }

    func spokenSummary(limit: Int = 5) -> String {
        guard !items.isEmpty else {
            return "Nothing yet. Say \"remember that\" and then the thing you want me to keep."
        }
        let latest = items.suffix(limit).map(\.text).joined(separator: ". ")
        return items.count == 1 ? "I remember one thing: \(latest)." : "I remember \(items.count) things. The latest: \(latest)."
    }

    // MARK: - For the AI

    /// The block added to the AI's instructions. Empty when nothing is saved.
    func promptSection(limit: Int = 60) -> String {
        guard !items.isEmpty else { return "" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let lines = items.suffix(limit).map { "- (\(formatter.string(from: $0.date))) \($0.text)" }
        return "\n\nYour long-term memory: facts the user asked you to remember, with when they told you. Use them whenever they're relevant (for example \"where did I park?\"). Never invent memories that aren't listed:\n" + lines.joined(separator: "\n")
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Voice commands

/// "remember that…", "remember this", "forget that", "what do you remember".
enum MemoryCommand: Equatable {
    /// Save this fact. Empty means "remember this" on its own: save Jarvis's last answer.
    case save(String)
    case forgetLast
    case list

    /// Longest first: the first match wins.
    private static let savePrefixes = [
        "please remember that ", "can you remember that ", "could you remember that ",
        "please remember this ", "please remember ", "can you remember ", "could you remember ",
        "remember that ", "remember this ", "remember ",
        "don't forget that ", "dont forget that ", "do not forget that ",
        "don't forget ", "dont forget ", "do not forget ",
        "keep in mind that ", "keep in mind ",
        "save to memory that ", "save to memory ", "save this to memory ", "add to memory ",
        "memorize that ", "memorise that ", "memorize ", "memorise ",
    ]

    private static let bareTargets: Set<String> = [
        "", "this", "that", "it", "this one", "that one", "this for me", "that for me",
        "save this to memory", "memorize this", "memorise this",
    ]

    /// After "remember", these start a question or a reminder, not a fact.
    private static let notAFactStarts = [
        "what ", "when ", "where ", "who ", "how ", "why ", "which ", "if ", "whether ", "to ", "me ",
    ]

    private static let forgetPhrases: Set<String> = [
        "forget that", "forget it", "forget this", "forget the last thing", "forget what i just said",
        "forget the last memory", "delete that memory", "delete the last memory", "remove that memory",
    ]

    private static let listPhrases: Set<String> = [
        "what do you remember", "what do you remember about me", "what have you remembered",
        "list my memories", "what are my memories", "read my memories", "what's in your memory",
        "what is in your memory", "what did i ask you to remember",
    ]

    static func parse(_ command: String) -> MemoryCommand? {
        let lower = normalize(command)
        guard !lower.isEmpty else { return nil }
        if forgetPhrases.contains(lower) { return .forgetLast }
        if listPhrases.contains(lower) { return .list }

        for prefix in savePrefixes {
            if lower == String(prefix.dropLast()) { return .save("") }
            guard lower.hasPrefix(prefix) else { continue }
            let rest = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if bareTargets.contains(rest) { return .save("") }
            if notAFactStarts.contains(where: { rest.hasPrefix($0) }) { return nil }
            let original = originalTail(of: command, droppingWords: prefix.split(separator: " ").count)
            return .save(original.isEmpty ? rest : original)
        }
        return nil
    }

    private static func normalize(_ text: String) -> String {
        var s = text.lowercased().replacingOccurrences(of: "’", with: "'")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        s = s.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: ":", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        let leads = ["jarvis ", "hey ", "ok ", "okay "]
        while let lead = leads.first(where: { s.hasPrefix($0) }) {
            s = String(s.dropFirst(lead.count))
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// The original-case text after the first `count` words.
    private static func originalTail(of text: String, droppingWords count: Int) -> String {
        var words = text.split(separator: " ").map(String.init)
        while let first = words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters),
              ["jarvis", "hey", "ok", "okay"].contains(first) {
            words.removeFirst()
        }
        guard words.count > count else { return "" }
        return words.dropFirst(count).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}
