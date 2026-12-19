// Jarvis - ChatGPTClient.swift
// ChatGPT with your Plus/Pro sign-in (no API key). Signs in like the Codex CLI and talks to the
// backend it uses. This isn't an official API, so OpenAI can change it at any time.
//
// Replies STREAM: `onPartial` gets the text so far, so Jarvis can start speaking the first
// sentence while the rest is still being written.

import Combine
import Foundation

@MainActor
final class ChatGPTClient: ObservableObject {
    static let shared = ChatGPTClient()

    @Published private(set) var isSignedIn = false

    nonisolated static let provider = OAuthProvider(
        id: "chatgpt",
        displayName: "ChatGPT",
        authorizeURL: URL(string: "https://auth.openai.com/oauth/authorize")!,
        tokenURL: URL(string: "https://auth.openai.com/oauth/token")!,
        clientId: "app_EMoamEEZ73f0CkXaXp7hrann",
        scope: "openid profile email offline_access",
        redirectHost: "localhost",
        redirectPort: 1455,
        redirectPath: "/auth/callback",
        extraAuthParams: [
            "originator": "codex_cli_rs",
            "codex_cli_simplified_flow": "true",
            "id_token_add_organizations": "true",
        ],
        refreshSkew: 60
    )

    nonisolated static let baseURL = "https://chatgpt.com/backend-api/wham"
    nonisolated static let modelsClientVersion = "0.160.0"
    /// Fast model for voice; if the account doesn't have it, another is picked automatically.
    nonisolated static let defaultModel = "gpt-6-luna"
    /// Longest reply spoken aloud (the backend ignores token caps).
    nonisolated static let maxReplyCharacters = 1200

    /// Recent turns, so follow-ups work ("and in Paris?"). Cleared after a few quiet minutes.
    private var history: [(role: String, text: String)] = []
    private var lastTurn = Date.distantPast

    private init() {
        isSignedIn = OAuthTokenStore.shared.isSignedIn(Self.provider)
    }

    // MARK: - Sign-in

    func signIn() async throws {
        _ = try await OAuthSignIn.signIn(Self.provider)
        isSignedIn = true
    }

    func signOut() {
        OAuthTokenStore.shared.signOut(Self.provider)
        isSignedIn = false
    }

    func refreshSignInState() {
        isSignedIn = OAuthTokenStore.shared.isSignedIn(Self.provider)
    }

    // MARK: - Ask

    /// One question → the full reply. `onPartial` receives the reply so far while it streams.
    func reply(to text: String, image: Data?, onPartial: @escaping (String) -> Void) async throws -> String {
        guard isSignedIn else { throw ChatGPTError.notSignedIn }
        if Date().timeIntervalSince(lastTurn) > 300 { history.removeAll() }

        let tools: String = "Tools: call web_search for anything current (news, weather, prices, scores, opening times) or anything you're unsure of, then answer from its results. Call memory with action save when the user asks you to remember or not forget something, and with action forget when they ask you to forget it."
        let instructions = Persona.instructions(camera: image != nil, tools: tools)

        var input: [[String: Any]] = history.map { turn in
            let type = turn.role == "assistant" ? "output_text" : "input_text"
            return ["role": turn.role, "content": [["type": type, "text": turn.text]]]
        }
        var userContent: [[String: Any]] = [["type": "input_text", "text": text.isEmpty ? "What do you see?" : text]]
        if let image {
            userContent.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(image.base64EncodedString())"])
        }
        input.append(["role": "user", "content": userContent])

        var model = JarvisSettings.shared.chatGPTModel.isEmpty ? Self.defaultModel : JarvisSettings.shared.chatGPTModel
        var triedAnotherModel = false
        var earlierText = ""   // text from earlier rounds (e.g. before a web search)

        for _ in 0..<5 {
            let prefix = earlierText
            let items: [[String: Any]]
            do {
                items = try await Self.respondStreaming(model: model, instructions: instructions, input: input, tools: Self.toolSpecs) { partial in
                    let cumulative = prefix.isEmpty ? partial : prefix + " " + partial
                    if cumulative.count <= Self.maxReplyCharacters { onPartial(cumulative) }
                }
            } catch ChatGPTError.server(let detail) where !triedAnotherModel && detail.lowercased().contains("model") {
                // The chosen model isn't on this plan: pick one the account has and remember it.
                triedAnotherModel = true
                guard let replacement = try? await Self.fetchModelSlugs().first(where: { $0 != model }) else {
                    throw ChatGPTError.server(detail)
                }
                model = replacement
                JarvisSettings.shared.chatGPTModel = replacement
                continue
            }
            input.append(contentsOf: items)

            let roundText = items
                .filter { $0["type"] as? String == "message" }
                .flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
                .compactMap { $0["type"] as? String == "output_text" ? $0["text"] as? String : nil }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let calls = items.filter { $0["type"] as? String == "function_call" }
            if !calls.isEmpty {
                if !roundText.isEmpty { earlierText = prefix.isEmpty ? roundText : prefix + " " + roundText }
                for call in calls {
                    let result = await runTool(call["name"] as? String ?? "", arguments: call["arguments"] as? String)
                    input.append(["type": "function_call_output", "call_id": call["call_id"] as? String ?? "", "output": result])
                }
                continue
            }

            guard !roundText.isEmpty else { throw ChatGPTError.emptyReply }
            let full = prefix.isEmpty ? roundText : prefix + " " + roundText
            let reply = Self.capped(full)
            history.append((role: "user", text: text))
            history.append((role: "assistant", text: reply))
            if history.count > 16 { history.removeFirst(history.count - 16) }
            lastTurn = Date()
            return reply
        }
        throw ChatGPTError.server("the answer took too many steps")
    }

    // MARK: - Tools

    static let toolSpecs: [[String: Any]] = [
        [
            "type": "function",
            "name": "web_search",
            "description": "Search the web for current or uncertain information.",
            "parameters": [
                "type": "object",
                "properties": ["query": ["type": "string", "description": "What to search for"]],
                "required": ["query"],
            ],
        ],
        [
            "type": "function",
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
        ],
    ]

    private func runTool(_ name: String, arguments: String?) async -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data((arguments ?? "{}").utf8))) as? [String: Any] ?? [:]
        switch name {
        case "web_search":
            let query = args["query"] as? String ?? ""
            let found = await WebSearch.search(query)
            return found.isEmpty ? "No results found for \"\(query)\"." : found
        case "memory":
            return MemoryTool.run(args)
        default:
            return "Unknown tool \(name)."
        }
    }

    private static func capped(_ reply: String) -> String {
        guard reply.count > maxReplyCharacters else { return reply }
        var kept = ""
        for sentence in TextChunks.sentences(reply) {
            let next = kept.isEmpty ? sentence : kept + " " + sentence
            if next.count > maxReplyCharacters && !kept.isEmpty { break }
            kept = next
        }
        return kept
    }

    // MARK: - Models

    nonisolated static func fetchModelSlugs() async throws -> [String] {
        let url = URL(string: "\(baseURL)/models?client_version=\(modelsClientVersion)")!
        var credentials = try await OAuthTokenStore.shared.freshCredentials(for: provider)
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            authorize(&request, credentials)
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 {
                credentials = try await OAuthTokenStore.shared.freshCredentials(for: provider, force: true)
                continue
            }
            guard (200...299).contains(status),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else {
                throw ChatGPTError.server(errorDetail(data) ?? "HTTP \(status)")
            }
            return models.compactMap { m in
                guard let slug = m["slug"] as? String, (m["visibility"] as? String ?? "list") == "list" else { return nil }
                return slug
            }
        }
        throw ChatGPTError.notSignedIn
    }

    // MARK: - Streaming request

    nonisolated private static func respondStreaming(model: String, instructions: String, input: [[String: Any]],
                                                     tools: [[String: Any]],
                                                     onText: @escaping @MainActor (String) -> Void) async throws -> [[String: Any]] {
        var body: [String: Any] = [
            "model": model,
            "instructions": instructions,
            "input": input,
            "store": false,
            "stream": true,
            "include": ["reasoning.encrypted_content"],
            "reasoning": ["effort": "low"],
        ]
        if !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
        }
        let payload = try JSONSerialization.data(withJSONObject: body)

        var credentials = try await OAuthTokenStore.shared.freshCredentials(for: provider)
        for attempt in 0..<2 {
            var request = URLRequest(url: URL(string: "\(baseURL)/responses")!)
            request.httpMethod = "POST"
            authorize(&request, credentials)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = payload
            request.timeoutInterval = 90

            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 {
                credentials = try await OAuthTokenStore.shared.freshCredentials(for: provider, force: true)
                continue
            }
            guard (200...299).contains(status) else {
                var errorBody = Data()
                for try await byte in bytes { errorBody.append(byte) }
                throw ChatGPTError.server(errorDetail(errorBody) ?? "HTTP \(status)")
            }

            var items: [[String: Any]] = []
            var failure: String?
            var text = ""
            var reported = 0
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let event = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { continue }
                switch event["type"] as? String {
                case "response.output_text.delta":
                    guard let delta = event["delta"] as? String, !delta.isEmpty else { continue }
                    text += delta
                    if delta.contains(where: { ".!?\n".contains($0) }) || text.count - reported >= 24 {
                        reported = text.count
                        let snapshot = String(text.drop(while: { $0.isWhitespace }))
                        if !snapshot.isEmpty { await onText(snapshot) }
                    }
                case "response.output_item.done":
                    if let item = event["item"] as? [String: Any] { items.append(item) }
                case "response.failed", "response.incomplete", "error":
                    let response = event["response"] as? [String: Any]
                    let error = (response?["error"] ?? event["error"]) as? [String: Any]
                    failure = failure ?? (error?["message"] as? String ?? event["message"] as? String ?? "request failed")
                default:
                    continue
                }
            }
            if let failure { throw ChatGPTError.server(failure) }
            return items
        }
        throw ChatGPTError.notSignedIn
    }

    nonisolated private static func authorize(_ request: inout URLRequest, _ credentials: OAuthCredentials) {
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let accountId = credentials.accountId {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
    }

    nonisolated private static func errorDetail(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let detail = json["detail"] as? String { return detail }
        return (json["error"] as? [String: Any])?["message"] as? String
    }
}

enum ChatGPTError: LocalizedError {
    case notSignedIn
    case emptyReply
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "You're not signed in to ChatGPT."
        case .emptyReply: return "ChatGPT sent an empty reply."
        case .server(let detail): return "ChatGPT: \(detail)"
        }
    }
}

// MARK: - Memory tool (shared by both AIs)

@MainActor
enum MemoryTool {
    static func run(_ args: [String: Any]) -> String {
        let action = (args["action"] as? String ?? "list").lowercased()
        let content = args["content"] as? String ?? ""
        let query = args["query"] as? String ?? content
        switch action {
        case "save", "remember", "add":
            return MemoryStore.shared.add(content)
        case "forget", "delete", "remove":
            return MemoryStore.shared.forget(matching: query)
        default:
            let all = MemoryStore.shared.items
            return all.isEmpty ? "No memories saved yet." : all.map(\.text).joined(separator: "\n")
        }
    }
}
