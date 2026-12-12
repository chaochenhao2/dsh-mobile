import Foundation

/// Errors raised while talking to a provider.
enum ChaterError: LocalizedError {
    /// The provider's URL could not be turned into a request.
    case badURL(String)
    /// No provider or model has been chosen yet.
    case notConfigured
    /// The provider answered with a non-2xx status.
    case http(status: Int, body: String)
    /// The response body could not be read as provider JSON.
    case malformed(String)
    /// The stream ended without delivering anything.
    case emptyReply

    /// A Chinese explanation for the person.
    var errorDescription: String? {
        switch self {
        case .badURL(let value):
            return "供应商地址无效：\(value)"
        case .notConfigured:
            return "还没有选择供应商或模型，先去配置一个。"
        case .http(let status, let body):
            let trimmed = body.count > 200 ? String(body.prefix(200)) : body
            return "供应商返回 HTTP \(status)：\(trimmed)"
        case .malformed(let detail):
            return "无法解析供应商的返回：\(detail)"
        case .emptyReply:
            return "供应商没有返回任何内容。"
        }
    }
}

/// Talks to one OpenAI-compatible provider from the phone.
///
/// This is deliberately a separate path from the bridge: Chater uses the
/// person's own API key against a provider of their choosing, and the desktop
/// never sees the traffic.
struct ChaterClient {
    /// The provider to call.
    let provider: APIProvider
    /// The model to ask for.
    let model: String

    /// Build a client.
    /// @param provider - the provider to call.
    /// @param model - the model id to request; falls back to the provider's first enabled model.
    init(provider: APIProvider, model: String) {
        self.provider = provider
        self.model = model
    }

    /// Build the chat-completions endpoint from the provider's base URL.
    /// @returns the endpoint, or nil when the URL is unusable.
    var endpointURL: URL? {
        var base = provider.normalizedBaseURL
        if base.hasSuffix("/chat/completions") {
            return URL(string: base)
        }
        return Self.composeURL(base: base, path: "chat/completions")
    }

    /// Stream a reply, handing each text delta to the caller.
    ///
    /// Streaming is used so a slow provider still shows progress, and so the
    /// person can stop a reply mid-sentence. A provider that ignores
    /// `stream: true` and answers with one JSON body is accepted too, because
    /// several compatible endpoints do exactly that.
    /// @param messages - the full conversation to send.
    /// @param onDelta - called with each piece of new text.
    func stream(messages: [ChaterWireMessage], onDelta: @escaping (String) -> Void) async throws {
        guard let url = endpointURL else {
            throw ChaterError.badURL(provider.baseURL)
        }
        if provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ChaterError.notConfigured
        }
        if model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ChaterError.notConfigured
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        // No `tools` field, and that is the whole point: the companion's toolset
        // is empty, so a provider cannot offer it a call and it cannot make one.
        // The transcript it receives still describes every tool call the agent
        // made, which is the difference between knowing what happened and being
        // able to do something about it.
        let payload: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "stream": true,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 400 { break }
            }
            throw ChaterError.http(status: http.statusCode, body: body)
        }

        var delivered = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            // A non-streaming answer arrives as bare JSON instead of `data:`.
            if line.hasPrefix("{") {
                if let text = Self.fullBodyText(line), !text.isEmpty {
                    delivered = true
                    onDelta(text)
                }
                continue
            }
            guard line.hasPrefix("data:") else { continue }
            let body = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if body == "[DONE]" { break }
            if body.isEmpty { continue }
            if let text = Self.deltaText(body), !text.isEmpty {
                delivered = true
                onDelta(text)
            }
        }
        if !delivered { throw ChaterError.emptyReply }
    }

    /// Read one streaming chunk's text.
    /// @param body - the JSON after `data:`.
    /// @returns the delta text, or nil when the chunk carries none.
    static func deltaText(_ body: String) -> String? {
        guard let data = body.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let choices = object["choices"] as? [[String: Any]], let first = choices.first else {
            return nil
        }
        if let delta = first["delta"] as? [String: Any],
           let content = delta["content"] as? String {
            return content
        }
        // Some providers answer non-streamed even when asked to stream.
        if let message = first["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        if let text = first["text"] as? String { return text }
        return nil
    }

    /// Read the text of a whole non-streamed completion body.
    /// @param body - the JSON line.
    /// @returns the text, or nil.
    static func fullBodyText(_ body: String) -> String? {
        guard let data = body.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let choices = object["choices"] as? [[String: Any]], let first = choices.first else {
            return nil
        }
        if let message = first["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        return nil
    }

    /// Normalize a base URL and append a path.
    ///
    /// People paste base URLs in several shapes (`https://x/v1`, `https://x/v1/`,
    /// `https://x`), so the common suffixes are normalized rather than rejected.
    /// @param base - the provider's base URL.
    /// @param path - the path to append, without a leading slash.
    /// @returns the full URL, or nil when unusable.
    static func composeURL(base: String, path: String) -> URL? {
        var root = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while root.hasSuffix("/") { root.removeLast() }
        if root.isEmpty { return nil }
        if !root.hasSuffix("/v1") && !root.contains("/v1/") {
            root += "/v1"
        }
        return URL(string: root + "/" + path)
    }

    /// Ask a provider for its model list.
    ///
    /// Kept here rather than in the store so the URL handling lives in one place;
    /// the configuration screen calls this and saves what comes back.
    /// @param provider - the provider to ask.
    /// @returns the sorted model ids.
    static func fetchModels(provider: APIProvider) async throws -> [String] {
        guard let url = composeURL(base: provider.baseURL, path: "models") else {
            throw ChaterError.badURL(provider.baseURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ChaterError.http(status: http.statusCode, body: body)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ChaterError.malformed("返回不是 JSON 对象")
        }
        // OpenAI uses `data`; a few compatible servers nest the list differently.
        let items: [[String: Any]]
        if let list = object["data"] as? [[String: Any]] {
            items = list
        } else if let list = object["models"] as? [[String: Any]] {
            items = list
        } else {
            throw ChaterError.malformed("缺少 data 字段")
        }
        let ids = items.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
        if ids.isEmpty { throw ChaterError.malformed("模型列表为空") }
        return ids.sorted()
    }
}
