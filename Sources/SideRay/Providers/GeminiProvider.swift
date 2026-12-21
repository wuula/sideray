import Foundation

/// Google Gemini API (`POST {base}/v1beta/models/{model}:streamGenerateContent?alt=sse`).
struct GeminiProvider: LLMProvider {
    let name: String
    let baseURL: String
    let apiKey: String
    let headers: [String: String]

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        let model = request.model.hasPrefix("models/") ? String(request.model.dropFirst(7)) : request.model
        guard let url = HTTPStreaming.endpoint(baseURL, "v1beta/models/\(model):streamGenerateContent?alt=sse") else {
            return AsyncThrowingStream { $0.finish(throwing: LLMError.stream("bad baseURL \(baseURL)")) }
        }
        var h = headers
        h["x-goog-api-key"] = apiKey
        do {
            let body = try JSON.data(request.merged(into: Self.body(request)))
            return HTTPStreaming.run(HTTPStreaming.jsonRequest(url: url, headers: h, body: body),
                                     decoder: GeminiDecoder(), label: name)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    static func body(_ r: LLMRequest) -> [String: Any] {
        // functionResponse needs the function *name*; our tool results carry only the call id.
        var nameByID: [String: String] = [:]
        for m in r.messages { for c in m.content { if case .toolUse(let id, let n, _) = c { nameByID[id] = n } } }

        var contents: [[String: Any]] = []
        for m in r.messages {
            var parts: [[String: Any]] = []
            // Gemini returns function calls with a thoughtSignature that must be echoed back verbatim;
            // those arrive as opaque "gemini" parts and replace our reconstructed functionCall parts.
            let opaqueParts = m.content.compactMap { c -> [String: Any]? in
                if case .opaque("gemini", let json) = c { return JSON.dict(json) } else { return nil }
            }
            var echoedCounts: [String: Int] = [:]
            for op in opaqueParts {
                if let name = (op["functionCall"] as? [String: Any])?["name"] as? String {
                    echoedCounts[name, default: 0] += 1
                }
            }
            for c in m.content {
                switch c {
                case .text(let t):
                    parts.append(["text": t])
                case .image(let data, let mt):
                    parts.append(["inlineData": ["mimeType": mt, "data": data.base64EncodedString()]])
                case .toolUse(_, let n, let input):
                    if let remaining = echoedCounts[n], remaining > 0 {
                        echoedCounts[n] = remaining - 1
                    } else {
                        parts.append(["functionCall": ["name": n, "args": JSON.object(input) ?? [:]]])
                    }
                case .toolResult(let id, let content, let isError):
                    parts.append(["functionResponse": ["name": nameByID[id] ?? id,
                                                       "response": isError ? ["error": content] : ["result": content]]])
                case .opaque:
                    break   // gemini parts already collected above; other providers' blocks are dropped
                }
            }
            parts = opaqueParts + parts
            if parts.isEmpty { continue }
            contents.append(["role": m.role == .user ? "user" : "model", "parts": parts])
        }

        var b: [String: Any] = ["contents": contents]
        if !r.system.isEmpty { b["systemInstruction"] = ["parts": [["text": r.system]]] }
        var gen: [String: Any] = ["maxOutputTokens": r.maxTokens]
        if r.jsonSchema != nil { gen["responseMimeType"] = "application/json" }
        if let effort = r.effort {
            // Gemini 3: thinkingLevel low/high. (Older 2.5 models ignore or reject it; leave effort unset for those.)
            gen["thinkingConfig"] = ["thinkingLevel": effort == "low" || effort == "medium" ? "low" : "high"]
        }
        b["generationConfig"] = gen
        if !r.tools.isEmpty {
            b["tools"] = [["functionDeclarations": r.tools.map { t in
                ["name": t.name, "description": t.description, "parameters": JSON.object(t.schemaJSON) ?? ["type": "object"]]
            }]]
        }
        return b
    }
}

struct GeminiDecoder: StreamDecoder, Sendable {
    private var usage = LLMUsage()
    private var stopReason: String?
    private var done = false
    private var callCount = 0

    mutating func consume(event: String?, data: String) throws -> [LLMEvent] {
        guard let obj = JSON.dict(data) else { return [] }
        if let err = obj["error"] as? [String: Any] {
            throw LLMError.stream((err["message"] as? String) ?? "\(err)")
        }
        if let u = obj["usageMetadata"] as? [String: Any] {
            usage.inputTokens = u["promptTokenCount"] as? Int ?? usage.inputTokens
            let thoughts = u["thoughtsTokenCount"] as? Int
            usage.outputTokens = (u["candidatesTokenCount"] as? Int ?? 0) + (thoughts ?? 0)
            usage.cacheReadTokens = u["cachedContentTokenCount"] as? Int ?? usage.cacheReadTokens
            if let thoughts { usage.reasoningTokens = thoughts }
        }
        var out: [LLMEvent] = []
        for cand in obj["candidates"] as? [[String: Any]] ?? [] {
            for part in (cand["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? [] {
                if let fc = part["functionCall"] as? [String: Any], let name = fc["name"] as? String {
                    callCount += 1
                    let args = (try? JSON.data(fc["args"] ?? [String: Any]())).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                    let id = (fc["id"] as? String) ?? "gemini_call_\(callCount)"
                    if part["thoughtSignature"] != nil, let raw = try? JSON.data(part) {
                        out.append(.opaqueBlock(provider: "gemini", json: String(decoding: raw, as: UTF8.self)))
                    }
                    out.append(.toolCall(id: id, name: name, inputJSON: args))
                } else if let t = part["text"] as? String, !t.isEmpty {
                    out.append(part["thought"] as? Bool == true ? .reasoningDelta(t) : .textDelta(t))
                }
            }
            if let fr = cand["finishReason"] as? String { stopReason = fr.lowercased() }
        }
        if (obj["promptFeedback"] as? [String: Any])?["blockReason"] != nil { stopReason = "refusal" }
        return out
    }

    mutating func finish() -> [LLMEvent] {
        guard !done else { return [] }
        done = true
        return [.done(usage: usage, stopReason: stopReason)]
    }
}
