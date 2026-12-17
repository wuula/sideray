import Foundation

/// Standard OpenAI Chat Completions (`POST {base}/chat/completions`). Covers DeepSeek, OpenRouter,
/// Ollama, MLX servers, most relays.
struct OpenAICompatibleProvider: LLMProvider {
    let name: String
    let baseURL: String
    let apiKey: String?
    let headers: [String: String]
    let supportsVision: Bool
    let supportsTools: Bool
    let supportsJSONSchema: Bool

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        guard let url = HTTPStreaming.endpoint(baseURL, "chat/completions") else {
            return AsyncThrowingStream { $0.finish(throwing: LLMError.stream("bad baseURL \(baseURL)")) }
        }
        do {
            var h = headers
            if let apiKey, !apiKey.isEmpty { h["Authorization"] = "Bearer \(apiKey)" }
            let body = try JSON.data(request.merged(into: Self.body(request, vision: supportsVision, tools: supportsTools,
                                                                    jsonSchema: supportsJSONSchema)))
            return HTTPStreaming.run(HTTPStreaming.jsonRequest(url: url, headers: h, body: body),
                                     decoder: ChatCompletionsDecoder(), label: name)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    static func body(_ r: LLMRequest, vision: Bool, tools: Bool, jsonSchema: Bool) -> [String: Any] {
        var messages: [[String: Any]] = []
        if !r.system.isEmpty { messages.append(["role": "system", "content": r.system]) }
        for m in r.messages { messages.append(contentsOf: wire(m, vision: vision)) }

        var b: [String: Any] = [
            "model": r.model,
            "stream": true,
            "stream_options": ["include_usage": true],
            "max_tokens": r.maxTokens,
            "messages": messages,
        ]
        if let effort = r.effort { b["reasoning_effort"] = effort }
        if tools, !r.tools.isEmpty {
            b["tools"] = r.tools.map { t in
                ["type": "function",
                 "function": ["name": t.name, "description": t.description,
                              "parameters": JSON.object(t.schemaJSON) ?? [:]]]
            }
        }
        if jsonSchema, let schema = r.jsonSchema.flatMap(JSON.object) {
            b["response_format"] = ["type": "json_schema",
                                    "json_schema": ["name": "reply", "schema": schema, "strict": true]]
        }
        return b
    }

    /// One neutral message can become several wire messages (tool results are separate "tool" messages).
    static func wire(_ m: LLMMessage, vision: Bool) -> [[String: Any]] {
        switch m.role {
        case .user:
            var parts: [[String: Any]] = []
            var toolMsgs: [[String: Any]] = []
            for c in m.content {
                switch c {
                case .text(let t): parts.append(["type": "text", "text": t])
                case .image(let data, let mt):
                    if vision {
                        parts.append(["type": "image_url",
                                      "image_url": ["url": "data:\(mt);base64,\(data.base64EncodedString())"]])
                    } else {
                        parts.append(["type": "text", "text": L10n.s("[截图已省略：当前模型不支持图片]", "[Screenshot omitted: model does not support images]")])
                    }
                case .toolResult(let id, let content, let isError):
                    toolMsgs.append(["role": "tool", "tool_call_id": id, "content": isError ? "ERROR: \(content)" : content])
                case .toolUse, .opaque: break
                }
            }
            var out = toolMsgs
            if !parts.isEmpty {
                // Plain text-only messages as a string: maximally compatible with picky servers.
                if parts.count == 1, parts[0]["type"] as? String == "text" {
                    out.append(["role": "user", "content": parts[0]["text"] as! String])
                } else {
                    out.append(["role": "user", "content": parts])
                }
            }
            return out
        case .assistant:
            var text = ""
            var calls: [[String: Any]] = []
            for c in m.content {
                switch c {
                case .text(let t): text += t
                case .toolUse(let id, let name, let input):
                    calls.append(["id": id, "type": "function", "function": ["name": name, "arguments": input]])
                default: break
                }
            }
            var msg: [String: Any] = ["role": "assistant", "content": text.isEmpty && !calls.isEmpty ? NSNull() : text]
            if !calls.isEmpty { msg["tool_calls"] = calls }
            return [msg]
        }
    }
}

struct ChatCompletionsDecoder: StreamDecoder, Sendable {
    private struct PendingCall: Sendable { var id = ""; var name = ""; var args = "" }
    private var calls: [Int: PendingCall] = [:]
    private var usage = LLMUsage()
    private var stopReason: String?
    private var done = false

    mutating func consume(event: String?, data: String) throws -> [LLMEvent] {
        if data == "[DONE]" { return finish() }
        guard let obj = JSON.dict(data) else { return [] }
        if let err = obj["error"] as? [String: Any] {
            throw LLMError.stream((err["message"] as? String) ?? "\(err)")
        }
        if let u = obj["usage"] as? [String: Any] {
            usage.inputTokens = u["prompt_tokens"] as? Int ?? usage.inputTokens
            usage.outputTokens = u["completion_tokens"] as? Int ?? usage.outputTokens
            let cached = (u["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
            usage.cacheReadTokens = cached ?? u["prompt_cache_hit_tokens"] as? Int ?? u["cache_read_input_tokens"] as? Int ?? usage.cacheReadTokens
            if let r = (u["completion_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int { usage.reasoningTokens = r }
        }
        var out: [LLMEvent] = []
        for choice in obj["choices"] as? [[String: Any]] ?? [] {
            if let delta = choice["delta"] as? [String: Any] {
                // DeepSeek/most relays: reasoning_content; OpenRouter: reasoning.
                if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                    out.append(.reasoningDelta(r))
                }
                if let t = delta["content"] as? String, !t.isEmpty { out.append(.textDelta(t)) }
                for tc in delta["tool_calls"] as? [[String: Any]] ?? [] {
                    let idx = tc["index"] as? Int ?? 0
                    var p = calls[idx] ?? PendingCall()
                    if let id = tc["id"] as? String, !id.isEmpty { p.id = id }
                    if let f = tc["function"] as? [String: Any] {
                        if let n = f["name"] as? String, !n.isEmpty { p.name = n }
                        if let a = f["arguments"] as? String { p.args += a }
                    }
                    calls[idx] = p
                }
            }
            if let fr = choice["finish_reason"] as? String { stopReason = fr }
        }
        return out
    }

    mutating func finish() -> [LLMEvent] {
        guard !done else { return [] }
        done = true
        var out: [LLMEvent] = calls.keys.sorted().compactMap { k in
            let c = calls[k]!
            return c.name.isEmpty ? nil : .toolCall(id: c.id.isEmpty ? "call_\(k)" : c.id, name: c.name,
                                                    inputJSON: c.args.isEmpty ? "{}" : c.args)
        }
        out.append(.done(usage: usage, stopReason: stopReason))
        return out
    }
}
