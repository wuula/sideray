import Foundation

/// Finds out, once per watcher model, which request field really turns its thinking off — OpenAI-compatible nodes
/// disagree (some take `thinking: {"type": "disabled"}`, some only `reasoning_effort: "none"`, some reject either) —
/// by asking a one-word question with each and checking whether reasoning came back (reasoning text, or
/// `reasoning_tokens` in usage). Replaces the old "disable thinking for the watcher" switch: proactive checks must
/// be fast, and the user shouldn't need to know what thinking is.
enum ThinkingProbe {
    enum Outcome: Equatable, Sendable {
        /// The model doesn't think by default: no extra field needed.
        case notThinking
        /// These fields turn it off.
        case off([String: JSONValue])
        /// It thinks, and none of the known fields stops it.
        case cannotTurnOff
        /// Couldn't tell (request failed, or the node reports nothing either way): leave the config alone.
        case unknown(String)
    }

    static let disabled: [String: JSONValue] = ["thinking": .object(["type": .string("disabled")])]
    static let effortNone: [String: JSONValue] = ["reasoning_effort": .string("none")]
    /// Tried in this order; the first that works wins (so only what the node needs is sent).
    static let variants: [[String: JSONValue]] = [disabled, effortNone, disabled.merging(effortNone) { a, _ in a }]
    static let knownKeys: Set<String> = ["thinking", "reasoning_effort"]

    /// What identifies "the same watcher model" — re-probe when it changes. nil = nothing to probe (Anthropic and
    /// Gemini take thinking settings through `effort`, not pass-through fields).
    static func signature(_ cfg: SideRayConfig) -> String? {
        let role = cfg.roles.watcher
        guard let p = cfg.providers[role.provider], p.type == .openaiChat || p.type == .openaiResponses,
              !role.model.isEmpty else { return nil }
        return [p.type.rawValue, p.baseURL ?? "", role.model].joined(separator: "|")
    }

    struct Observation: Equatable, Sendable {
        var ok: Bool
        var sawReasoning = false
        var reasoningTokens: Int?
        var error = ""

        var thinks: Bool { sawReasoning || (reasoningTokens ?? 0) > 0 }
        /// The answer says something either way (reasoning seen, or a token count reported).
        var known: Bool { sawReasoning || reasoningTokens != nil }
    }

    /// Pure decision from the baseline (no field) and each variant's observation (same order as `variants`).
    static func decide(baseline: Observation, variants vs: [Observation]) -> Outcome {
        guard baseline.ok else { return .unknown(baseline.error) }
        if !baseline.thinks { return baseline.known ? .notThinking : .unknown("no reasoning info") }
        for (i, v) in vs.enumerated() where v.ok && !v.thinks && i < variants.count { return .off(variants[i]) }
        return .cannotTurnOff
    }

    /// The watcher's extra fields with the probe's result applied (other fields kept). nil = leave as is.
    static func applied(_ outcome: Outcome, to extra: [String: JSONValue]?) -> [String: JSONValue]?? {
        let base = (extra ?? [:]).filter { !knownKeys.contains($0.key) }
        switch outcome {
        case .notThinking: return .some(base.isEmpty ? nil : base)
        case .off(let fields): return .some(base.merging(fields) { _, new in new })
        case .cannotTurnOff, .unknown: return .none
        }
    }

    static func run(_ cfg: SideRayConfig) async -> Outcome {
        let baseline = await observe(cfg, fields: [:])
        guard baseline.ok, baseline.thinks else { return decide(baseline: baseline, variants: []) }
        var seen: [Observation] = []
        for v in variants {
            let o = await observe(cfg, fields: v)
            seen.append(o)
            if o.ok && !o.thinks { break }
        }
        return decide(baseline: baseline, variants: seen)
    }

    /// One tiny request to the watcher's primary provider (no fallbacks), with `fields` instead of the probe keys.
    static func observe(_ cfg: SideRayConfig, fields: [String: JSONValue]) async -> Observation {
        var c = cfg
        let base = (c.roles.watcher.extraBody ?? [:]).filter { !knownKeys.contains($0.key) }
        let merged = base.merging(fields) { _, new in new }
        c.roles.watcher.extraBody = merged.isEmpty ? nil : merged
        c.roles.watcher.fallbacks = nil
        do {
            let r = try ProviderFactory.resolve(.watcher, config: c)
            // Use a tiny reasoning-inducing JSON prompt (not "Say ok.") so adaptive-thinking models
            // (e.g. auto-deepseek-*-flash) actually think on baseline when thinking isn't disabled.
            let req = LLMRequest(
                model: r.model,
                system: "Output a single JSON object only: {\"n\": <int>}",
                messages: [.user("How many times does the letter 'r' appear in 'strawberry'? Output JSON only.")],
                maxTokens: 256, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
            let provider = r.provider
            let result: Observation? = await withTaskGroup(of: Observation?.self) { group in
                group.addTask {
                    var o = Observation(ok: true)
                    do {
                        for try await ev in provider.stream(req) {
                            switch ev {
                            case .reasoningDelta(let t) where !t.isEmpty: o.sawReasoning = true
                            case .done(let usage, _): o.reasoningTokens = usage.reasoningTokens
                            default: break
                            }
                        }
                    } catch {
                        return Observation(ok: false, error: String(describing: error).prefix(160).description)
                    }
                    return o
                }
                group.addTask { try? await Task.sleep(for: .seconds(30)); return nil }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            return result ?? Observation(ok: false, error: "timeout")
        } catch {
            return Observation(ok: false, error: String(describing: error).prefix(160).description)
        }
    }

    static func describe(_ outcome: Outcome) -> String {
        switch outcome {
        case .notThinking: L10n.s("这个模型默认不思考，主动判断已经够快", "This model doesn't think by default — proactive checks are fast")
        case .off(let f):
            L10n.s("已自动关闭思考（\(f.keys.sorted().joined(separator: " + "))），主动判断更快",
                   "Thinking turned off automatically (\(f.keys.sorted().joined(separator: " + "))) for faster proactive checks")
        case .cannotTurnOff: L10n.s("这个节点关不掉思考，主动判断会慢一些", "This endpoint won't turn thinking off — proactive checks will be slower")
        case .unknown(let why): L10n.s("没能确认思考有没有关（\(why)）", "Couldn't tell whether thinking is off (\(why))")
        }
    }
}

/// Runs the probe automatically whenever the watcher model changes (and on demand from Settings), then writes the
/// result into config.json. One run per model; the outcome text is kept for the settings page.
@MainActor
final class ThinkingAutoTuner {
    private let store: ConfigStore
    private var running = false
    private static let sigKey = "thinkingProbeSignature"
    private static let statusKey = "thinkingProbeStatus"
    var onStatus: ((String) -> Void)?

    init(store: ConfigStore) { self.store = store }

    static var lastStatus: String? { UserDefaults.standard.string(forKey: statusKey) }

    func check(force: Bool = false) {
        let cfg = store.config
        guard !running, let sig = ThinkingProbe.signature(cfg), KeyStore.hasKey(for: cfg.roles.watcher.provider) || force,
              force || UserDefaults.standard.string(forKey: Self.sigKey) != sig else { return }
        running = true
        onStatus?(L10n.s("正在检测思考能不能关…", "Checking whether thinking can be turned off…"))
        Task {
            defer { running = false }
            let outcome = await ThinkingProbe.run(cfg)
            let text = ThinkingProbe.describe(outcome)
            Metrics.log("thinking_probe", ["sig": sig, "outcome": text])
            UserDefaults.standard.set(text, forKey: Self.statusKey)
            if case .unknown = outcome {} else { UserDefaults.standard.set(sig, forKey: Self.sigKey) }
            var now = store.config
            if ThinkingProbe.signature(now) == sig, case .some(let extra) = ThinkingProbe.applied(outcome, to: now.roles.watcher.extraBody),
               extra != now.roles.watcher.extraBody {
                now.roles.watcher.extraBody = extra
                try? store.save(now)
            }
            onStatus?(text)
        }
    }
}
