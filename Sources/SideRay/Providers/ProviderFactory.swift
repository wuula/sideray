import Foundation

enum ModelRole: String, Sendable { case watcher, chat, realtime, verifier }

/// Resolves a role (watcher/chat) to a concrete provider instance + model from config and the KeyStore.
enum ProviderFactory {
    struct Resolved: Sendable {
        let provider: any LLMProvider
        let model: String
        let effort: String?
        let config: ProviderConfig
        let extraBodyJSON: String?
    }

    static func resolve(_ role: ModelRole, config: SideRayConfig) throws -> Resolved {
        let rc: RoleConfig
        switch role {
        case .watcher: rc = config.roles.watcher
        case .chat: rc = config.roles.chat
        case .realtime:
            guard let r = config.roles.realtime else { throw LLMError.unknownProvider("roles.realtime") }
            rc = r
        case .verifier:
            guard let r = config.roles.verifier else { throw LLMError.unknownProvider("roles.verifier") }
            rc = r
        }
        guard let pc = config.providers[rc.provider] else { throw LLMError.unknownProvider(rc.provider) }
        let model = rc.model.isEmpty ? (pc.model ?? "") : rc.model
        let extra = Self.serialize(rc.extraBody)
        let primary = try make(name: rc.provider, pc)
        // Fallbacks: skip ones that can't be built (unknown provider / missing key) rather than failing the role.
        let backups: [FallbackProvider.Candidate] = (rc.fallbacks ?? []).compactMap { f in
            guard let fpc = config.providers[f.provider], let p = try? make(name: f.provider, fpc) else { return nil }
            return .init(provider: p, model: f.model, extraBodyJSON: serialize(f.extraBody))
        }
        let provider: any LLMProvider
        if backups.isEmpty {
            provider = primary
        } else {
            var fb = FallbackProvider(candidates: [.init(provider: primary, model: model, extraBodyJSON: extra)] + backups)
            fb.firstEventTimeout = rc.firstEventTimeoutSeconds ?? (role == .watcher ? 10 : 20)
            let hedge = rc.hedgeAfterSeconds ?? (role == .watcher ? 3 : 0)
            fb.hedgeAfter = hedge > 0 ? hedge : nil
            provider = fb
        }
        return Resolved(provider: provider, model: model, effort: rc.effort, config: pc, extraBodyJSON: extra)
    }

    static func serialize(_ extra: [String: JSONValue]?) -> String? {
        extra.flatMap { try? JSON.data($0.mapValues(\.any)) }.map { String(decoding: $0, as: UTF8.self) }
    }

    static func make(name: String, _ pc: ProviderConfig) throws -> any LLMProvider {
        let key = KeyStore.apiKey(for: name)
        let headers = pc.headers ?? [:]
        switch pc.type {
        case .anthropic:
            guard let key else { throw LLMError.noAPIKey(provider: name) }
            return AnthropicProvider(name: name, baseURL: pc.baseURL ?? "https://api.anthropic.com", apiKey: key, headers: headers)
        case .openaiResponses:
            guard let key else { throw LLMError.noAPIKey(provider: name) }
            return OpenAIProvider(name: name, baseURL: pc.baseURL ?? "https://api.openai.com/v1", apiKey: key, headers: headers)
        case .openaiChat:
            // Key optional: local servers (Ollama/MLX) usually need none.
            guard let base = pc.baseURL else { throw LLMError.stream(L10n.s("provider \(name) 缺少 baseURL", "Provider \(name) is missing baseURL")) }
            return OpenAICompatibleProvider(name: name, baseURL: base, apiKey: key, headers: headers,
                                            supportsVision: pc.supportsVision ?? false,
                                            supportsTools: pc.supportsTools ?? true,
                                            supportsJSONSchema: pc.supportsJSONSchema ?? false)
        case .gemini:
            guard let key else { throw LLMError.noAPIKey(provider: name) }
            return GeminiProvider(name: name, baseURL: pc.baseURL ?? "https://generativelanguage.googleapis.com",
                                  apiKey: key, headers: headers)
        }
    }
}
