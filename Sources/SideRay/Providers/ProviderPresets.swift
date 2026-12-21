import Foundation

/// Built-in provider presets so users don't have to guess Base URLs, API formats, or model IDs.
struct ProviderPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let type: ProviderType
    let baseURL: String
    let defaultModel: String
    let needsKey: Bool
    let supportsVision: Bool
    let keyPlaceholder: String

    static let all: [ProviderPreset] = [
        ProviderPreset(id: "openai", name: "OpenAI", type: .openaiResponses,
                       baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini",
                       needsKey: true, supportsVision: true, keyPlaceholder: "sk-..."),
        ProviderPreset(id: "anthropic", name: "Anthropic (Claude)", type: .anthropic,
                       baseURL: "https://api.anthropic.com", defaultModel: "claude-sonnet-4-5",
                       needsKey: true, supportsVision: true, keyPlaceholder: "sk-ant-..."),
        ProviderPreset(id: "gemini", name: "Google Gemini", type: .gemini,
                       baseURL: "https://generativelanguage.googleapis.com", defaultModel: "gemini-2.5-flash",
                       needsKey: true, supportsVision: true, keyPlaceholder: "AIza..."),
        ProviderPreset(id: "deepseek", name: "DeepSeek", type: .openaiChat,
                       baseURL: "https://api.deepseek.com/v1", defaultModel: "deepseek-chat",
                       needsKey: true, supportsVision: false, keyPlaceholder: "sk-..."),
        ProviderPreset(id: "openrouter", name: "OpenRouter", type: .openaiChat,
                       baseURL: "https://openrouter.ai/api/v1", defaultModel: "google/gemini-2.5-flash",
                       needsKey: true, supportsVision: true, keyPlaceholder: "sk-or-..."),
        ProviderPreset(id: "ollama", name: "Ollama (Local)", type: .openaiChat,
                       baseURL: "http://localhost:11434/v1", defaultModel: "qwen3-vl",
                       needsKey: false, supportsVision: true, keyPlaceholder: ""),
        ProviderPreset(id: "lmstudio", name: "LM Studio / MLX (Local)", type: .openaiChat,
                       baseURL: "http://127.0.0.1:1234/v1", defaultModel: "",
                       needsKey: false, supportsVision: true, keyPlaceholder: ""),
    ]

    static func matching(baseURL: String?, type: ProviderType) -> ProviderPreset? {
        let u = (baseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if u.isEmpty {
            return all.first { $0.type == type }
        }
        return all.first { p in
            guard let ph = URL(string: p.baseURL)?.host?.lowercased(),
                  let uh = URL(string: u)?.host?.lowercased() else { return false }
            return ph == uh && (URL(string: p.baseURL)?.port == URL(string: u)?.port)
        }
    }
}

/// Fetches available model IDs from OpenAI-compatible, Anthropic, or Gemini endpoints.
enum ModelCatalog {
    static func fetch(type: ProviderType, baseURL: String, apiKey: String?, headers: [String: String] = [:]) async throws -> [String] {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase: String
        if base.isEmpty {
            switch type {
            case .anthropic: effectiveBase = "https://api.anthropic.com"
            case .openaiResponses: effectiveBase = "https://api.openai.com/v1"
            case .gemini: effectiveBase = "https://generativelanguage.googleapis.com"
            case .openaiChat: throw LLMError.stream(L10n.s("请先填写 Base URL", "Enter a Base URL first"))
            }
        } else {
            effectiveBase = base
        }

        let path: String
        let trimmedBase = effectiveBase.hasSuffix("/") ? String(effectiveBase.dropLast()) : effectiveBase
        switch type {
        case .anthropic: path = trimmedBase.hasSuffix("/v1") ? "models" : "v1/models"
        case .gemini: path = trimmedBase.hasSuffix("/v1beta") ? "models" : "v1beta/models"
        case .openaiResponses, .openaiChat: path = "models"
        }
        guard let url = HTTPStreaming.endpoint(effectiveBase, path) else {
            throw LLMError.stream(L10n.s("无效的 Base URL：\(effectiveBase)", "Invalid Base URL: \(effectiveBase)"))
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let key = apiKey, !key.isEmpty {
            switch type {
            case .anthropic:
                req.setValue(key, forHTTPHeaderField: "x-api-key")
                req.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")
            case .gemini:
                req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            case .openaiResponses, .openaiChat:
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        } else if type == .anthropic {
            req.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")
        }

        let (data, resp) = try await HTTPStreaming.session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw LLMError.stream(L10n.s("没有收到 HTTP 响应", "No HTTP response"))
        }
        guard http.statusCode == 200 else {
            let body = String(decoding: data.prefix(240), as: UTF8.self)
            throw LLMError.http(status: http.statusCode, body: body)
        }
        return parseModels(data: data, type: type)
    }

    static func parseModels(data: Data, type: ProviderType) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        switch type {
        case .gemini:
            let models = obj["models"] as? [[String: Any]] ?? []
            let ids = models.compactMap { m -> String? in
                guard let name = m["name"] as? String else { return nil }
                if let methods = m["supportedGenerationMethods"] as? [String],
                   !methods.contains("generateContent") { return nil }
                return name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
            }
            return Array(Set(ids)).sorted()
        case .anthropic, .openaiResponses, .openaiChat:
            let items = obj["data"] as? [[String: Any]] ?? obj["models"] as? [[String: Any]] ?? []
            let ids = items.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
            return Array(Set(ids)).sorted()
        }
    }
}
