import Foundation
import Synchronization

/// Shared health of provider instances (circuit breaker + menu status).
final class ProviderHealth: Sendable {
    static let shared = ProviderHealth()
    private let state = Mutex<[String: (downUntil: Date, reason: String)]>([:])

    func markDown(_ name: String, for seconds: TimeInterval, reason: String) {
        state.withLock { $0[name] = (Date().addingTimeInterval(seconds), reason) }
    }
    func markUp(_ name: String) { _ = state.withLock { $0.removeValue(forKey: name) } }
    func isDown(_ name: String, now: Date = Date()) -> Bool {
        state.withLock { ($0[name]?.downUntil ?? .distantPast) > now }
    }
    /// name → reason, for providers currently skipped.
    func outages(now: Date = Date()) -> [String: String] {
        state.withLock { $0.filter { $0.value.downUntil > now }.mapValues(\.reason) }
    }
}

/// Shared mutable flag for task-group children. A reference type on purpose: capturing a local
/// (noncopyable) `Mutex` directly in several `addTask` closures trips Swift 6.2's region checker
/// ("passing closure as a 'sending' parameter risks causing data races"), even though it is safe.
final class Locked<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    func withLock<R: Sendable>(_ body: (inout sending Value) throws -> sending R) rethrows -> R {
        try mutex.withLock(body)
    }
}

/// Primary provider with ordered fallbacks. Switches only when an attempt fails *before any output*
/// (connection refused, timeout, 5xx after retry, or no first byte within `firstEventTimeout`);
/// a failing primary is skipped for `cooldown` seconds, then retried.
struct FallbackProvider: LLMProvider {
    struct Candidate: Sendable {
        let provider: any LLMProvider
        let model: String
        let extraBodyJSON: String?
    }

    let candidates: [Candidate]          // [primary, fallback1, …]
    var firstEventTimeout: TimeInterval = 20
    var cooldown: TimeInterval = 120
    /// If set: when the primary has produced nothing after this many seconds, also start the next
    /// candidate and keep whichever answers first (the loser is cancelled). For latency-critical roles.
    var hedgeAfter: TimeInterval? = nil
    var health: ProviderHealth = .shared

    var name: String { candidates.first?.provider.name ?? "fallback" }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                // Healthy candidates first (keeping configured order), then the ones in cooldown as a last resort.
                var ordered = candidates.filter { !health.isDown($0.provider.name) } + candidates.filter { health.isDown($0.provider.name) }
                var lastError: Error = LLMError.stream(L10n.s("没有可用的模型服务", "No model providers available"))
                // Hedge: race the first two candidates (the second starts only if the first is slow).
                if let hedgeAfter, ordered.count >= 2 {
                    switch await hedged(request, ordered[0], ordered[1], after: hedgeAfter, continuation) {
                    case .finished:
                        continuation.finish(); return
                    case .failedAfterOutput(let e):
                        continuation.finish(throwing: e); return
                    case .failedBeforeOutput(let e):
                        if Task.isCancelled { continuation.finish(throwing: CancellationError()); return }
                        lastError = e
                        ordered.removeFirst(2)
                    }
                }
                for (i, c) in ordered.enumerated() {
                    var req = request
                    req.model = c.model
                    req.extraBodyJSON = c.extraBodyJSON
                    let outcome = await attempt(c, req, continuation)
                    switch outcome {
                    case .finished:
                        health.markUp(c.provider.name)
                        continuation.finish()
                        return
                    case .failedAfterOutput(let e):
                        continuation.finish(throwing: e)       // can't splice two answers together
                        return
                    case .failedBeforeOutput(let e):
                        if Task.isCancelled { continuation.finish(throwing: CancellationError()); return }
                        lastError = e
                        health.markDown(c.provider.name, for: cooldown, reason: Self.short(e))
                        let next = i + 1 < ordered.count ? ordered[i + 1].provider.name : "-"
                        Metrics.log("llm_fallback", ["from": c.provider.name, "to": next, "error": Self.short(e)])
                    }
                }
                continuation.finish(throwing: lastError)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum Outcome { case finished, failedBeforeOutput(Error), failedAfterOutput(Error) }

    /// Forwards events; reports whether anything was produced before a failure.
    private func attempt(_ c: Candidate, _ req: LLMRequest,
                         _ out: AsyncThrowingStream<LLMEvent, Error>.Continuation) async -> Outcome {
        let produced = Locked(false)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for try await ev in c.provider.stream(req) {
                        produced.withLock { $0 = true }
                        out.yield(ev)
                    }
                }
                group.addTask { [firstEventTimeout] in
                    try await Task.sleep(for: .seconds(firstEventTimeout))
                    if !produced.withLock({ $0 }) {
                        throw LLMError.stream(L10n.s("\(c.provider.name) \(Int(firstEventTimeout))s 内无响应",
                                                     "\(c.provider.name) timed out after \(Int(firstEventTimeout))s"))
                    }
                    try await Task.sleep(for: .seconds(100_000))     // output started: watchdog idles
                }
                try await group.next()                                // first to finish (stream) or throw
                group.cancelAll()
            }
            return .finished
        } catch {
            return produced.withLock { $0 } ? .failedAfterOutput(error) : .failedBeforeOutput(error)
        }
    }

    /// Race `a` against `b` (started after `delay`, or at once if `a` fails first). The first one to emit
    /// an event wins and is the only one forwarded; the other is cancelled.
    private func hedged(_ request: LLMRequest, _ a: Candidate, _ b: Candidate, after delay: TimeInterval,
                        _ out: AsyncThrowingStream<LLMEvent, Error>.Continuation) async -> Outcome {
        enum RacerResult: Sendable { case finished, failed(Error), lost, skipped }
        let winner = Locked<Int?>(nil)
        let aFailed = Locked(false)
        let racers = [a, b]
        let callCounted = UsageContext.callCounted ?? Locked(false)
        return await UsageContext.$callCounted.withValue(callCounted) {
            await withTaskGroup(of: (Int, RacerResult).self) { group in
            for (idx, c) in racers.enumerated() {
                group.addTask { [firstEventTimeout] in
                    if idx == 1 {
                        // Wait for the hedge delay, but start right away if the primary already failed.
                        let deadline = ContinuousClock.now + .seconds(delay)
                        while ContinuousClock.now < deadline, !aFailed.withLock({ $0 }),
                              !Task.isCancelled, winner.withLock({ $0 == nil }) {
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        if Task.isCancelled || winner.withLock({ $0 != nil }) { return (idx, .skipped) }
                        Metrics.log("llm_hedge", ["primary": a.provider.name, "backup": c.provider.name])
                    }
                    var r = request
                    r.model = c.model
                    r.extraBodyJSON = c.extraBodyJSON
                    let req = r
                    do {
                        try await withThrowingTaskGroup(of: Void.self) { inner in
                            inner.addTask {
                                for try await ev in c.provider.stream(req) {
                                    let mine = winner.withLock { w -> Bool in
                                        if w == nil { w = idx }
                                        return w == idx
                                    }
                                    guard mine else { throw CancellationError() }
                                    out.yield(ev)
                                }
                            }
                            inner.addTask {
                                try await Task.sleep(for: .seconds(firstEventTimeout))
                                if winner.withLock({ $0 }) != idx {
                                    throw LLMError.stream(L10n.s("\(c.provider.name) \(Int(firstEventTimeout))s 内无响应",
                                                                 "\(c.provider.name) timed out after \(Int(firstEventTimeout))s"))
                                }
                                try await Task.sleep(for: .seconds(100_000))
                            }
                            try await inner.next()
                            inner.cancelAll()
                        }
                        return (idx, .finished)
                    } catch {
                        if winner.withLock({ $0 != nil && $0 != idx }) { return (idx, .lost) }
                        if idx == 0 { aFailed.withLock { $0 = true } }
                        return (idx, .failed(error))
                    }
                }
            }
            var lastError: Error = LLMError.stream(L10n.s("没有可用的模型服务", "No model providers available"))
            for await (idx, result) in group {
                let name = racers[idx].provider.name
                let won = winner.withLock { $0 } == idx
                switch result {
                case .finished where won:
                    health.markUp(name)
                    group.cancelAll()
                    return .finished
                case .failed(let e) where won:
                    group.cancelAll()
                    return .failedAfterOutput(e)
                case .failed(let e):
                    if Task.isCancelled { group.cancelAll(); return .failedBeforeOutput(CancellationError()) }
                    lastError = e
                    health.markDown(name, for: cooldown, reason: Self.short(e))
                    Metrics.log("llm_fallback", ["from": name, "to": idx == 0 ? racers[1].provider.name : "-",
                                                 "error": Self.short(e)])
                case .finished, .lost, .skipped:
                    break
                }
            }
            return .failedBeforeOutput(lastError)
        }
        }
    }

    static func short(_ e: Error) -> String {
        if let u = e as? URLError {
            switch u.code {
            case .cannotConnectToHost: return L10n.s("连不上（服务没开？）", "Cannot connect (service down?)")
            case .timedOut: return L10n.s("超时", "Timed out")
            case .notConnectedToInternet: return L10n.s("没有网络", "No internet connection")
            default: return L10n.s("网络错误 \(u.code.rawValue)", "Network error \(u.code.rawValue)")
            }
        }
        return String(String(describing: e).prefix(80))
    }
}
