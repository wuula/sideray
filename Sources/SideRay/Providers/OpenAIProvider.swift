import Foundation

/// OpenAI Responses API (`POST {base}/responses`).
struct OpenAIProvider: LLMProvider {
    let name: String
    let baseURL: String
    let apiKey: String
    let headers: [String: String]

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        guard let url = HTTPStreaming.endpoint(baseURL, "responses") else {
            return AsyncThrowingStream { $0.finish(throwing: LLMError.stream("bad baseURL \(baseURL)")) }
        }
        var h = headers
        h["Authorization"] = "Bearer \(apiKey)"
        do {
            let body = try JSON.data(request.merged(into: Self.body(request)))
            return HTTPStreaming.run(HTTPStreaming.jsonRequest(url: url, headers: h, body: body),
                                     decoder: ResponsesDecoder(), label: name)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    static func body(_ r: LLMRequest) -> [String: Any] {
        var input: [[String: Any]] = []
        for m in r.messages {
            var parts: [[String: Any]] = []
            for c in m.content {
                switch c {
                case .text(let t):
                    parts.append(["type": m.role == .user ? "input_text" : "output_text", "text": t])
                case .image(let data, let mt):
                    parts.append(["type": "input_image", "image_url": "data:\(mt);base64,\(data.base64EncodedString())"])
                case .toolUse(let id, let name, let args):
                    input.append(["type": "function_call", "call_id": id, "name": name, "arguments": args])
                case .toolResult(let id, let content, let isError):
                    input.append(["type": "function_call_output", "call_id": id,
                                  "output": isError ? "ERROR: \(content)" : content])
                case .opaque:
                    break
                }
            }
            if !parts.isEmpty { input.append(["role": m.role.rawValue, "content": parts]) }
        }
        var b: [String: Any] = [
            "model": r.model,
            "stream": true,
            "store": false,
            "max_output_tokens": r.maxTokens,
            "input": input,
        ]
        if !r.system.isEmpty { b["instructions"] = r.system }
        if let effort = r.effort { b["reasoning"] = ["effort": effort] }
        if !r.tools.isEmpty {
            b["tools"] = r.tools.map { t in
                ["type": "function", "name": t.name, "description": t.description,
                 "parameters": JSON.object(t.schemaJSON) ?? [:]] as [String: Any]
            }
        }
        if let schema = r.jsonSchema.flatMap(JSON.object) {
            b["text"] = ["format": ["type": "json_schema", "name": "reply", "schema": schema, "strict": true]]
        }
        return b
    }
}

struct ResponsesDecoder: StreamDecoder, Sendable {
    private var usage = LLMUsage()
    private var stopReason: String?
    private var done = false

    mutating func consume(event: String?, data: String) throws -> [LLMEvent] {
        guard let obj = JSON.dict(data) else { return [] }
        let type = obj["type"] as? String ?? event ?? ""
        switch type {
        case "response.output_text.delta":
            if let d = obj["delta"] as? String, !d.isEmpty { return [.textDelta(d)] }
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            if let d = obj["delta"] as? String, !d.isEmpty { return [.reasoningDelta(d)] }
        case "response.output_item.done":
            if let item = obj["item"] as? [String: Any], item["type"] as? String == "function_call" {
                return [.toolCall(id: item["call_id"] as? String ?? "", name: item["name"] as? String ?? "",
                                  inputJSON: item["arguments"] as? String ?? "{}")]
            }
        case "response.completed", "response.incomplete":
            if let resp = obj["response"] as? [String: Any] {
                if let u = resp["usage"] as? [String: Any] {
                    usage.inputTokens = u["input_tokens"] as? Int ?? 0
                    usage.outputTokens = u["output_tokens"] as? Int ?? 0
                    usage.cacheReadTokens = (u["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
                    usage.reasoningTokens = (u["output_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int
                }
                stopReason = type == "response.incomplete"
                    ? ((resp["incomplete_details"] as? [String: Any])?["reason"] as? String ?? "incomplete")
                    : "completed"
            }
            return finish()
        case "response.failed", "error":
            let e = (obj["response"] as? [String: Any])?["error"] as? [String: Any] ?? obj["error"] as? [String: Any] ?? obj
            throw LLMError.stream((e["message"] as? String) ?? "\(e)")
        default: break
        }
        return []
    }

    mutating func finish() -> [LLMEvent] {
        guard !done else { return [] }
        done = true
        return [.done(usage: usage, stopReason: stopReason)]
    }
}
