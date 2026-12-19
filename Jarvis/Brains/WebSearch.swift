// Jarvis - WebSearch.swift
// Free web search for ChatGPT answers (no key): DuckDuckGo's instant answers, then its result
// snippets. Gemini uses Google Search on its own.

import Foundation

enum WebSearch {
    /// Search findings as text for the AI, or "" if nothing was found.
    static func search(_ query: String) async -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let instant = await instantAnswer(trimmed), !instant.isEmpty { return instant }
        return await resultSnippets(trimmed)
    }

    private static func instantAnswer(_ query: String) async -> String? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.duckduckgo.com/?q=\(encoded)&format=json&no_html=1&skip_disambig=1") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let result = try? await URLSession.shared.data(for: request) else { return nil }
        let (data, response) = result
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let answer = json["Answer"] as? String, !answer.isEmpty { return answer }
        if let abstract = json["AbstractText"] as? String, !abstract.isEmpty {
            let source = json["AbstractSource"] as? String ?? ""
            return source.isEmpty ? abstract : "\(abstract) (via \(source))"
        }
        return nil
    }

    private static func resultSnippets(_ query: String) async -> String {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://html.duckduckgo.com/html/?q=\(encoded)") else { return "" }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        // The endpoint returns nothing without a browser User-Agent.
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: request) else { return "" }
        let (data, response) = result
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return "" }

        let pattern = "class=\"result__snippet\"[^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return "" }
        var snippets: [String] = []
        for match in regex.matches(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)) {
            guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: html) else { continue }
            let clean = stripHTML(String(html[range]))
            if clean.count > 20 { snippets.append(clean) }
            if snippets.count >= 5 { break }
        }
        return snippets.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    private static func stripHTML(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#x27;": "'", "&#39;": "'", "&nbsp;": " "]
        for (entity, value) in entities { out = out.replacingOccurrences(of: entity, with: value) }
        return out.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
