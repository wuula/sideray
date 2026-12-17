import Foundation

/// Claude Messages API over raw HTTP + SSE (there is no official Swift SDK).
struct AnthropicProvider: LLMProvider {
    let name: String
    let baseURL: String
    let apiKey: String
    let headers: [String: String]

    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        guard let url = HTTPStreaming.endpoint(baseURL, "v1/messages") else {
            return AsyncThrowingStream { $0.finish(throwing: LLMError.stream("bad baseURL \(baseURL)")) }
        }
        var h = headers
        h["x-api-key"] = apiKey
        h["anthropic-version"] = Self.apiVersion
        if Self.supportsServerFallback(request.model) { h["anthropic-beta"] = Self.fallbackBeta }
        do {
            let body = try JSON.data(request.merged(into: Self.body(request)))
            return HTTPStreaming.run(HTTPStreaming.jsonRequest(url: url, headers: h, body: body),
                                     decoder: AnthropicDecoder(), label: name)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    /// Server-side refusal fallback (`fallbacks: "default"`) exists on these; Haiku 5.5 has none.
    static func supportsServerFallback(_ model: String) -> Bool {
        ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"].contains(model)
    }

    static func body(_ r: LLMRequest) -> [String: Any] {
        var b: [String: Any] = [
            "model": r.model,
            "max_tokens": r.maxTokens,
            "stream": true,
            "messages": r.messages.map(wire),
        ]
        // Stable system prompt is the cache prefix (tools render before it, so they're covered too).
        // No `thinking` param: on current models thinking is adaptive by default; depth via effort.
        // No temperature/top_p: rejected on API version 2026-10-21.
        if !r.system.isEmpty {
            b["system"] = [["type": "text", "text": r.system, "cache_control": ["type": "ephemeral"]]]
        }
        var outputConfig: [String: Any] = [:]
        if let effort = r.effort { outputConfig["effort"] = effort }
        if let schema = r.jsonSchema.flatMap(JSON.object) {
            outputConfig["format"] = ["type": "json_schema", "schema": schema]
        }
        if !outputConfig.isEmpty { b["output_config"] = outputConfig }
        if !r.tools.isEmpty {
            b["tools"] = r.tools.map { t in
                ["name": t.name, "description": t.description,
                 "input_schema": JSON.object(t.schemaJSON) ?? ["type": "object"],
                 "eager_input_streaming": true] as [String: Any]
            }
        }
        if supportsServerFallback(r.model) { b["fallbacks"] = "default" }
        return b
    }

    static func wire(_ m: LLMMessage) -> [String: Any] {
        let blocks: [[String: Any]] = m.content.compactMap { c -> [String: Any]? in
            switch c {
            case .opaque(let provider, let json):
                return provider == "anthropic" ? JSON.dict(json) : nil
            case .text(let t):
                return ["type": "text", "text": t]
            case .image(let data, let mt):
                return ["type": "image",
                        "source": ["type": "base64", "media_type": mt, "data": data.base64EncodedString()]]
            case .toolUse(let id, let name, let input):
                return ["type": "tool_use", "id": id, "name": name, "input": JSON.object(input) ?? [:]]
            case .toolResult(let id, let content, let isError):
                return ["type": "tool_result", "tool_use_id": id, "content": content, "is_error": isError]
            }
        }
        return ["role": m.role.rawValue, "content": blocks]
    }
}

struct AnthropicDecoder: StreamDecoder, Sendable {
    private struct Block: Sendable {
        var type: String; var id = ""; var name = ""; var json = ""
        var thinking = ""; var signature = ""; var data = ""
    }
    private var blocks: [Int: Block] = [:]
    private var usage = LLMUsage()
    private var stopReason: String?
    private var done = false

    mutating func consume(event: String?, data: String) throws -> [LLMEvent] {
        guard let obj = JSON.dict(data), let type = obj["type"] as? String else { return [] }
        switch type {
        case "message_start":
            if let u = (obj["message"] as? [String: Any])?["usage"] as? [String: Any] { readUsage(u) }
        case "content_block_start":
            let idx = obj["index"] as? Int ?? 0
            let cb = obj["content_block"] as? [String: Any] ?? [:]
            blocks[idx] = Block(type: cb["type"] as? String ?? "", id: cb["id"] as? String ?? "",
                                name: cb["name"] as? String ?? "", data: cb["data"] as? String ?? "")
        case "content_block_delta":
            let idx = obj["index"] as? Int ?? 0
            let d = obj["delta"] as? [String: Any] ?? [:]
            switch d["type"] as? String {
            case "text_delta":
                if let t = d["text"] as? String, !t.isEmpty { return [.textDelta(t)] }
            case "thinking_delta":
                let t = d["thinking"] as? String ?? ""
                blocks[idx]?.thinking += t
                if !t.isEmpty { return [.reasoningDelta(t)] }
            case "signature_delta":
                blocks[idx]?.signature += d["signature"] as? String ?? ""
            case "input_json_delta":
                blocks[idx]?.json += d["partial_json"] as? String ?? ""
            default: break
            }
        case "content_block_stop":
            let idx = obj["index"] as? Int ?? 0
            guard let b = blocks[idx] else { return [] }
            switch b.type {
            case "tool_use":
                return [.toolCall(id: b.id, name: b.name, inputJSON: b.json.isEmpty ? "{}" : b.json)]
            case "thinking":
                let obj: [String: Any] = ["type": "thinking", "thinking": b.thinking, "signature": b.signature]
                if let d = try? JSON.data(obj) { return [.opaqueBlock(provider: "anthropic", json: String(decoding: d, as: UTF8.self))] }
            case "redacted_thinking":
                let obj: [String: Any] = ["type": "redacted_thinking", "data": b.data]
                if let d = try? JSON.data(obj) { return [.opaqueBlock(provider: "anthropic", json: String(decoding: d, as: UTF8.self))] }
            default: break
            }
        case "message_delta":
            if let d = obj["delta"] as? [String: Any], let s = d["stop_reason"] as? String { stopReason = s }
            if let u = obj["usage"] as? [String: Any] { readUsage(u) }
        case "message_stop":
            return finish()
        case "error":
            let e = obj["error"] as? [String: Any]
            throw LLMError.stream("\(e?["type"] ?? "error"): \(e?["message"] ?? data)")
        default: break // ping, etc.
        }
        return []
    }

    mutating func finish() -> [LLMEvent] {
        guard !done else { return [] }
        done = true
        return [.done(usage: usage, stopReason: stopReason)]
    }

    private mutating func readUsage(_ u: [String: Any]) {
        if let v = u["input_tokens"] as? Int { usage.inputTokens = v }
        if let v = u["output_tokens"] as? Int { usage.outputTokens = v }
        if let v = u["cache_read_input_tokens"] as? Int { usage.cacheReadTokens = v }
        if let v = u["cache_creation_input_tokens"] as? Int { usage.cacheWriteTokens = v }
    }
}
