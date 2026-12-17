import Foundation

// Provider-neutral request/response types. Each adapter maps these to its wire format.

enum LLMRole: String, Sendable { case user, assistant }

enum LLMContent: Sendable, Equatable {
    case text(String)
    case image(Data, mediaType: String)               // already-compressed JPEG/PNG bytes
    case toolUse(id: String, name: String, inputJSON: String)
    case toolResult(id: String, content: String, isError: Bool)
    /// Provider-specific block echoed back verbatim (Claude thinking / redacted_thinking with signature).
    case opaque(provider: String, json: String)
}

struct LLMMessage: Sendable, Equatable {
    var role: LLMRole
    var content: [LLMContent]

    static func user(_ text: String) -> LLMMessage { .init(role: .user, content: [.text(text)]) }
    static func assistant(_ text: String) -> LLMMessage { .init(role: .assistant, content: [.text(text)]) }
}

struct ToolSpec: Sendable, Equatable {
    var name: String
    var description: String
    /// JSON Schema object, serialized.
    var schemaJSON: String
}

struct LLMRequest: Sendable {
    var model: String
    /// Stable, cacheable instructions (persona, user profile). Volatile context goes in the last user message.
    var system: String
    var messages: [LLMMessage]
    var tools: [ToolSpec] = []
    var maxTokens: Int = 4096
    /// "low" | "medium" | "high" | … — mapped per provider (Anthropic output_config.effort, OpenAI reasoning.effort).
    var effort: String?
    /// Structured output: JSON Schema the reply must satisfy (when the provider supports it).
    var jsonSchema: String?
    /// Extra top-level body fields (serialized JSON object) from the role config; merged last.
    var extraBodyJSON: String? = nil
}

extension LLMRequest {
    /// Merge `extraBodyJSON` into a provider body (extra fields win).
    func merged(into body: [String: Any]) -> [String: Any] {
        guard let extra = extraBodyJSON.flatMap(JSON.dict) else { return body }
        return body.merging(extra) { _, new in new }
    }
}

struct LLMUsage: Sendable, Equatable {
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    var cacheWriteTokens = 0
    /// Thinking tokens, when the endpoint reports them (nil = not reported). Used to check thinking is really off.
    var reasoningTokens: Int? = nil
}

enum LLMEvent: Sendable, Equatable {
    case textDelta(String)
    /// Model "thinking" text (DeepSeek reasoning_content, Claude thinking summaries…). Not shown/spoken by default.
    case reasoningDelta(String)
    case toolCall(id: String, name: String, inputJSON: String)
    /// A complete provider-specific block that must be sent back unchanged in the next turn.
    case opaqueBlock(provider: String, json: String)
    case done(usage: LLMUsage, stopReason: String?)
}

enum LLMError: Error, CustomStringConvertible {
    case noAPIKey(provider: String)
    case unknownProvider(String)
    case http(status: Int, body: String)
    case stream(String)

    var description: String {
        switch self {
        case .noAPIKey(let p): L10n.s("没有为 \(p) 设置 API Key（设置 → 模型）", "No API key set for \(p) (Settings → Models)")
        case .unknownProvider(let p): L10n.s("config 里找不到 provider “\(p)”", "Provider \"\(p)\" not found in config")
        case .http(let s, let b): "HTTP \(s): \(b.prefix(300))"
        case .stream(let m): L10n.s("流式响应错误：\(m)", "Stream error: \(m)")
        }
    }
}

protocol LLMProvider: Sendable {
    var name: String { get }
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error>
}

/// Wire-format decoder: consumes SSE events, emits neutral events. Pure → unit-testable with fixtures.
protocol StreamDecoder {
    mutating func consume(event: String?, data: String) throws -> [LLMEvent]
    /// Called when the byte stream ends (some APIs never send an explicit terminator).
    mutating func finish() -> [LLMEvent]
}

enum JSON {
    static func data(_ obj: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func object(_ s: String) -> Any? {
        guard let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    static func dict(_ s: String) -> [String: Any]? { object(s) as? [String: Any] }
}
