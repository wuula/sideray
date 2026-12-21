import Foundation
import Synchronization

/// Task-local tag so HTTPStreaming knows which role triggered an LLM call without changing provider types.
enum UsageContext {
    @TaskLocal static var kind: UsageTracker.Kind = .other
    /// Fallback input token estimate used when a stream is cancelled early (e.g. Watcher early-exit)
    /// before the provider emits its trailing SSE usage chunk.
    @TaskLocal static var estimatedInputTokens: Int = 0
    /// Shared across hedged racers so one logical LLM call is only counted once in `calls`/`watcherCalls`,
    /// while still recording tokens from any racer that actually received HTTP 200.
    @TaskLocal static var callCounted: Locked<Bool>? = nil
}

/// Lightweight local daily call & token counter (`~/.sideray/usage.json`).
/// Feeds the Settings usage summary and the proactive daily budget circuit breaker.
final class UsageTracker: Sendable {
    enum Kind: String, Sendable { case watcher, chat, other }

    struct DayUsage: Codable, Equatable, Sendable {
        var calls = 0
        var watcherCalls = 0
        var chatCalls = 0
        var inputTokens = 0
        var outputTokens = 0
        var cacheReadTokens = 0
        var reasoningTokens = 0

        var totalTokens: Int { inputTokens + outputTokens }
    }

    static let shared = UsageTracker(url: Paths.home.appendingPathComponent("usage.json"))
    static let retainDays = 14

    private struct State: Sendable {
        var days: [String: DayUsage] = [:]
        var loaded = false
        var dirty = false
    }

    private let url: URL?
    private let state = Mutex<State>(State())
    private let saveQueue = DispatchQueue(label: "sideray.usage", qos: .utility)

    init(url: URL?) {
        self.url = url
    }

    func record(kind: Kind, usage: LLMUsage, countCall: Bool = true, now: Date = Date()) {
        if Metrics.disabled && url == Self.shared.url { return }
        let day = DailyGoal.dayKey(now)
        let shouldPersist: Bool = state.withLock { s in
            loadIfNeeded(&s)
            var d = s.days[day] ?? DayUsage()
            if countCall {
                d.calls += 1
                switch kind {
                case .watcher: d.watcherCalls += 1
                case .chat: d.chatCalls += 1
                case .other: break
                }
            }
            d.inputTokens += max(0, usage.inputTokens)
            d.outputTokens += max(0, usage.outputTokens)
            d.cacheReadTokens += max(0, usage.cacheReadTokens)
            if let r = usage.reasoningTokens, r > 0 { d.reasoningTokens += r }
            s.days[day] = d
            pruneOld(&s.days, now: now)
            s.dirty = true
            return url != nil
        }
        if shouldPersist { schedulePersist() }
    }

    func today(now: Date = Date()) -> DayUsage {
        let day = DailyGoal.dayKey(now)
        return state.withLock { s in
            loadIfNeeded(&s)
            return s.days[day] ?? DayUsage()
        }
    }

    func last7Days(now: Date = Date()) -> DayUsage {
        let keys = Set((0..<7).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: now).map { DailyGoal.dayKey($0) } })
        return state.withLock { s in
            loadIfNeeded(&s)
            var sum = DayUsage()
            for (k, v) in s.days where keys.contains(k) {
                sum.calls += v.calls
                sum.watcherCalls += v.watcherCalls
                sum.chatCalls += v.chatCalls
                sum.inputTokens += v.inputTokens
                sum.outputTokens += v.outputTokens
                sum.cacheReadTokens += v.cacheReadTokens
                sum.reasoningTokens += v.reasoningTokens
            }
            return sum
        }
    }

    func resetToday(now: Date = Date()) {
        let day = DailyGoal.dayKey(now)
        let shouldPersist: Bool = state.withLock { s in
            loadIfNeeded(&s)
            s.days[day] = nil
            s.dirty = true
            return url != nil
        }
        if shouldPersist { schedulePersist() }
    }

    /// Proactive budget circuit breaker: returns a human-readable reason when today's cap is reached, else nil.
    /// Zero or negative limits disable that cap.
    func budgetBlock(maxDailyCalls: Int, maxDailyTokens: Int, now: Date = Date()) -> String? {
        let d = today(now: now)
        if maxDailyCalls > 0 && d.watcherCalls >= maxDailyCalls {
            return L10n.s("已达今日主动调用上限（\(d.watcherCalls)/\(maxDailyCalls)）",
                          "daily proactive call limit (\(d.watcherCalls)/\(maxDailyCalls))")
        }
        if maxDailyTokens > 0 && d.totalTokens >= maxDailyTokens {
            return L10n.s("已达今日 token 上限（\(Self.formatTokens(d.totalTokens))/\(Self.formatTokens(maxDailyTokens))）",
                          "daily token limit (\(Self.formatTokens(d.totalTokens))/\(Self.formatTokens(maxDailyTokens)))")
        }
        return nil
    }

    static func formatTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }

    // MARK: Persistence

    private func loadIfNeeded(_ s: inout State) {
        guard !s.loaded else { return }
        s.loaded = true
        guard let url, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: DayUsage].self, from: data) else { return }
        s.days = decoded
    }

    private func pruneOld(_ days: inout [String: DayUsage], now: Date) {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -Self.retainDays, to: now) else { return }
        let cutoffKey = DailyGoal.dayKey(cutoff)
        days = days.filter { $0.key >= cutoffKey }
    }

    private func schedulePersist() {
        guard let url else { return }
        // Read the latest state on the serial saveQueue so concurrent records can never overwrite newer data.
        saveQueue.async { [self] in
            let snapshot: [String: DayUsage]? = state.withLock { s in
                guard s.dirty else { return nil }
                s.dirty = false
                return s.days
            }
            guard let snapshot else { return }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? enc.encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
