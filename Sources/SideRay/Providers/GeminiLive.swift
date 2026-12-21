import Foundation

// Gemini Live (BidiGenerateContent over WebSocket) as an optional persistent session for the proactive
// watcher. Instead of re-sending system prompt + screenshot with every decision, keyframes are pushed into
// one long-lived session as they happen (event-driven: only when the screen actually changed), and a
// decision is a short text turn against context the model already holds.
//
// Lifecycle: connect lazily on the first frame/decision; the server drops idle clients after 120 s without
// messages (no keep-alive pings on purpose — idle means no cost); the next frame reconnects, resuming the
// previous context with the session-resumption handle. Any failure → the caller falls back to plain HTTP.

/// Pure encoding/decoding of Live messages (unit-tested).
enum LiveCodec {
    static let defaultModel = "gemini-3.1-flash-live-preview"
    static let defaultHost = "https://generativelanguage.googleapis.com"
    static let path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    /// https://host[/…] → wss://host/ws/…BidiGenerateContent?key=…
    static func url(base: String?, key: String) -> URL? {
        var b = (base?.isEmpty == false ? base! : defaultHost)
        while b.hasSuffix("/") { b.removeLast() }
        if let r = b.range(of: "/v1beta") ?? b.range(of: "/v1") { b = String(b[..<r.lowerBound]) }
        if b.hasPrefix("https://") { b = "wss://" + b.dropFirst(8) } else if b.hasPrefix("http://") { b = "ws://" + b.dropFirst(7) }
        var c = URLComponents(string: b + path)
        c?.queryItems = [URLQueryItem(name: "key", value: key)]
        return c?.url
    }

    static func setup(model: String, system: String, resumeHandle: String?) -> String {
        let name = model.hasPrefix("models/") ? model : "models/" + model
        var resumption: [String: Any] = [:]
        if let resumeHandle { resumption["handle"] = resumeHandle }
        return json(["setup": [
            "model": name,
            "generationConfig": ["responseModalities": ["TEXT"], "temperature": 0.2, "maxOutputTokens": 600] as [String: Any],
            "systemInstruction": ["parts": [["text": system]]],
            // We never send audio; decisions are explicit turns, so no voice-activity detection.
            "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]],
            // Long sessions: old frames slide out instead of hitting the context limit.
            "contextWindowCompression": ["slidingWindow": [String: Any]()],
            "sessionResumption": resumption,
        ] as [String: Any]])
    }

    static func frame(_ jpeg: Data) -> String {
        json(["realtimeInput": ["video": ["data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"]]])
    }

    static func turn(_ text: String) -> String {
        json(["clientContent": ["turns": [["role": "user", "parts": [["text": text]]]], "turnComplete": true] as [String: Any]])
    }

    enum Message: Equatable, Sendable {
        case setupComplete
        case text(String)
        case turnComplete
        case goAway
        case resumeHandle(String)
        case usage(prompt: Int, total: Int)
        case error(String)
    }

    /// One server message can carry several things (text + turnComplete, usage alongside content…).
    static func decode(_ raw: String) -> [Message] {
        guard let o = JSON.dict(raw) else { return [] }
        var out: [Message] = []
        if o["setupComplete"] != nil { out.append(.setupComplete) }
        if let sc = o["serverContent"] as? [String: Any] {
            let parts = ((sc["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            for p in parts where (p["thought"] as? Bool) != true {
                if let t = p["text"] as? String, !t.isEmpty { out.append(.text(t)) }
            }
            if (sc["turnComplete"] as? Bool) == true { out.append(.turnComplete) }
        }
        if o["goAway"] != nil { out.append(.goAway) }
        if let u = o["sessionResumptionUpdate"] as? [String: Any], (u["resumable"] as? Bool) != false,
           let h = u["newHandle"] as? String, !h.isEmpty { out.append(.resumeHandle(h)) }
        if let m = o["usageMetadata"] as? [String: Any] {
            out.append(.usage(prompt: m["promptTokenCount"] as? Int ?? 0, total: m["totalTokenCount"] as? Int ?? 0))
        }
        if let e = o["error"] as? [String: Any] { out.append(.error((e["message"] as? String) ?? raw)) }
        return out
    }

    private static func json(_ o: [String: Any]) -> String { String(decoding: (try? JSON.data(o)) ?? Data(), as: UTF8.self) }
}

/// The WebSocket, abstracted so the session logic can be tested without a server.
protocol LiveTransport: AnyObject, Sendable {
    /// Server messages as text; the stream finishes when the connection closes.
    func open() async throws -> AsyncStream<String>
    func send(_ text: String) async throws
    func close()
    /// Why the connection ended (close code / reason), once the stream has finished.
    var closeInfo: String? { get }
}

final class WebSocketLiveTransport: LiveTransport, @unchecked Sendable {
    private let url: URL
    private let session = URLSession(configuration: .ephemeral)
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var info: String?

    init(url: URL) { self.url = url }

    var closeInfo: String? { lock.withLock { info } }

    func open() async throws -> AsyncStream<String> {
        let t = session.webSocketTask(with: url)
        t.maximumMessageSize = 16 * 1024 * 1024
        lock.withLock { task = t }
        t.resume()
        let (stream, cont) = AsyncStream<String>.makeStream()
        receive(t, cont)
        return stream
    }

    private func receive(_ t: URLSessionWebSocketTask, _ cont: AsyncStream<String>.Continuation) {
        t.receive { [weak self] result in
            switch result {
            case .success(.string(let s)): cont.yield(s); self?.receive(t, cont)
            case .success(.data(let d)): cont.yield(String(decoding: d, as: UTF8.self)); self?.receive(t, cont)   // Live sends JSON as binary frames
            case .success: self?.receive(t, cont)
            case .failure(let e):
                let reason = t.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let code = t.closeCode == .invalid ? "" : "close \(t.closeCode.rawValue) "
                self?.lock.withLock { self?.info = (code + reason).isEmpty ? e.localizedDescription : code + reason }
                cont.finish()
            }
        }
    }

    func send(_ text: String) async throws {
        guard let t = lock.withLock({ task }) else { throw LLMError.stream(L10n.s("Live 连接已关闭", "Live connection closed")) }
        try await t.send(.string(text))
    }

    func close() {
        lock.withLock { task }?.cancel(with: .normalClosure, reason: nil)
        lock.withLock { task = nil }
        session.invalidateAndCancel()
    }
}

/// One persistent Live session for the watcher. All methods are safe to call at any time; failures are
/// reported as `nil` / `lastError` so the caller can fall back to the HTTP path.
actor LiveWatchSession {
    nonisolated let model: String
    private let makeTransport: @Sendable () throws -> LiveTransport
    private let setupTimeout: Double

    private var transport: LiveTransport?
    private var generation = 0               // bumps on every (re)connect; stale receive loops are ignored
    private var ready = false
    private var setupWaiters: [CheckedContinuation<Void, Error>] = []
    private var turn: AsyncStream<String>.Continuation?
    private var resumeHandle: String?
    private var goingAway = false
    private(set) var lastError: String?
    private(set) var framesSent = 0
    /// After a failure, don't hammer the server on every keyframe (bad key, model not found…).
    private var retryAfter: Date = .distantPast
    static let failureBackoff: TimeInterval = 60

    init(model: String, setupTimeout: Double = 6, makeTransport: @escaping @Sendable () throws -> LiveTransport) {
        self.model = model
        self.setupTimeout = setupTimeout
        self.makeTransport = makeTransport
    }

    var isReady: Bool { ready }

    /// Push a keyframe into the session (connecting / resuming if needed). Best-effort.
    func pushFrame(_ jpeg: Data, system: String) async {
        do {
            try await ensureConnected(system: system)
            try await transport?.send(LiveCodec.frame(jpeg))
            framesSent += 1
        } catch {
            fail(error)
        }
    }

    /// Ask for a watcher decision as a text turn. nil = not available right now (busy, failed, timed out).
    func ask(_ text: String, system: String, timeout: Double) async -> WatcherDecision? {
        guard turn == nil else { return nil }                       // previous turn still streaming
        do { try await ensureConnected(system: system) } catch { fail(error); return nil }
        let (chunks, cont) = AsyncStream<String>.makeStream()
        turn = cont
        do { try await transport?.send(LiveCodec.turn(text)) } catch { turn = nil; fail(error); return nil }
        return await withTaskGroup(of: WatcherDecision?.self) { group in
            group.addTask {
                var parser = WatcherStreamParser()
                for await c in chunks {
                    switch parser.feed(c) {
                    case .silent: return .silent(prevHandled: parser.prevHandled, seen: parser.seen)
                    case .remark(let d): return d
                    case .undecided: continue
                    }
                }
                return WatcherDecision.parse(parser.text)
            }
            group.addTask { try? await Task.sleep(for: .seconds(max(1, timeout))); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            if first == nil {
                turn?.finish()
                turn = nil
            }
            return first
        }
        // Early exit with a decision leaves `turn` open until turnComplete so late deltas drain cleanly.
    }

    func close() {
        generation += 1
        transport?.close()
        transport = nil
        ready = false
        turn?.finish(); turn = nil
        resumeHandle = nil
        let waiters = setupWaiters; setupWaiters = []
        waiters.forEach { $0.resume(throwing: LLMError.stream(L10n.s("Live 会话已关闭", "Live session closed"))) }
    }

    // MARK: Connection

    private func ensureConnected(system: String) async throws {
        if transport == nil, Date() < retryAfter {
            throw LLMError.stream(L10n.s("Live 暂停重试：\(lastError ?? "")", "Live retry paused: \(lastError ?? "")"))
        }
        if goingAway { reconnectSoon() }
        if ready, transport != nil { return }
        if transport == nil { try await connect(system: system) }
        try await waitForSetup()
    }

    private func connect(system: String) async throws {
        generation += 1
        let gen = generation
        let t = try makeTransport()
        transport = t
        ready = false
        goingAway = false
        let stream = try await t.open()
        Task { await self.receiveLoop(stream, gen: gen) }
        try await t.send(LiveCodec.setup(model: model, system: system, resumeHandle: resumeHandle))
    }

    private func waitForSetup() async throws {
        if ready { return }
        let gen = generation
        let timeout = setupTimeout
        Task {
            try? await Task.sleep(for: .seconds(timeout))
            self.setupTimedOut(gen: gen)
        }
        try await withCheckedThrowingContinuation { setupWaiters.append($0) }
    }

    private func setupTimedOut(gen: Int) {
        guard gen == generation, !ready, !setupWaiters.isEmpty else { return }
        fail(LLMError.stream(L10n.s("Live 连接超时（\(Int(setupTimeout))s 内没有 setupComplete）",
                                    "Live connection timed out (no setupComplete within \(Int(setupTimeout))s)")))
    }

    /// Server asked us to leave: drop this connection after the current turn; the next call resumes.
    private func reconnectSoon() {
        guard turn == nil else { return }
        generation += 1
        transport?.close()
        transport = nil
        ready = false
        goingAway = false
    }

    private func receiveLoop(_ stream: AsyncStream<String>, gen: Int) async {
        for await raw in stream {
            guard gen == generation else { return }
            for m in LiveCodec.decode(raw) { handle(m) }
        }
        guard gen == generation else { return }
        // Connection ended (idle timeout, error, server limit). Keep the resume handle for next time.
        let why = transport?.closeInfo
        transport?.close()
        transport = nil
        ready = false
        turn?.finish(); turn = nil
        if !setupWaiters.isEmpty {
            let waiters = setupWaiters; setupWaiters = []
            let err = LLMError.stream(L10n.s("Live 连接被关闭：\(why ?? "未知原因")", "Live connection closed: \(why ?? "unknown reason")"))
            lastError = String(describing: err)
            waiters.forEach { $0.resume(throwing: err) }
        }
    }

    private func handle(_ m: LiveCodec.Message) {
        switch m {
        case .setupComplete:
            ready = true
            lastError = nil
            let waiters = setupWaiters; setupWaiters = []
            waiters.forEach { $0.resume() }
        case .text(let t): turn?.yield(t)
        case .turnComplete: turn?.finish(); turn = nil
        case .goAway: goingAway = true
        case .resumeHandle(let h): resumeHandle = h
        case .usage(let p, let total):
            Metrics.log("live_usage", ["prompt": p, "total": total, "model": model])
            UsageTracker.shared.record(kind: .watcher, usage: LLMUsage(inputTokens: p, outputTokens: max(0, total - p)))
        case .error(let e):
            lastError = e
            turn?.finish(); turn = nil
        }
    }

    private func fail(_ error: Error) {
        if case LLMError.stream(let m) = error,
           m.hasPrefix("Live 暂停重试") || m.hasPrefix("Live retry paused") { return }   // already backing off
        lastError = String(describing: error)
        retryAfter = Date().addingTimeInterval(Self.failureBackoff)
        Metrics.log("live_error", ["error": String(lastError!.prefix(200)), "model": model])
        generation += 1
        transport?.close()
        transport = nil
        ready = false
        turn?.finish(); turn = nil
        let waiters = setupWaiters; setupWaiters = []
        waiters.forEach { $0.resume(throwing: error) }
    }
}

enum LiveFactory {
    /// nil when not configured or switched off. Throws when configured but unusable (no key / bad URL).
    static func make(config: SideRayConfig) throws -> LiveWatchSession? {
        guard let role = config.roles.live, role.isOn else { return nil }
        guard let key = KeyStore.apiKey(for: role.provider) else { throw LLMError.noAPIKey(provider: role.provider) }
        let base = config.providers[role.provider]?.baseURL
        guard let url = LiveCodec.url(base: base, key: key) else {
            throw LLMError.stream(L10n.s("Live 地址无效：\(base ?? "")", "Invalid Live URL: \(base ?? "")"))
        }
        let model = role.model.isEmpty ? LiveCodec.defaultModel : role.model
        return LiveWatchSession(model: model) { WebSocketLiveTransport(url: url) }
    }

    /// Settings "测试": connect, push the latest frame (if any), ask for one decision, report timings.
    static func probe(config: SideRayConfig, frame: Data?) async -> String {
        var cfg = config
        cfg.roles.live?.enabled = true
        let session: LiveWatchSession
        do {
            guard let s = try make(config: cfg) else { return L10n.s("✗ 还没有配置", "✗ Not configured yet") }
            session = s
        } catch { return "✗ \(error)" }
        defer { Task { await session.close() } }
        let system = Persona.system() + "\n\n" + Persona.watcherInstructions()
        let t0 = Date()
        if let frame { await session.pushFrame(frame, system: system) }
        let connected = Int(Date().timeIntervalSince(t0) * 1000)
        if let e = await session.lastError { return L10n.s("✗ 连接失败：\(e.prefix(160))", "✗ Connection failed: \(e.prefix(160))") }
        let t1 = Date()
        let d = await session.ask(
            L10n.s("[触发原因] 设置页测试：看一眼当前画面，按要求只输出 JSON。",
                   "[Trigger] Settings test: look at the current screen and output JSON only as instructed."),
            system: system, timeout: 15)
        let asked = Int(Date().timeIntervalSince(t1) * 1000)
        guard let d else {
            let e = await session.lastError
            return L10n.s("✗ 没有拿到判断（\(asked)ms）", "✗ No decision returned (\(asked)ms)")
                + (e.map { L10n.s("：\($0.prefix(160))", ": \($0.prefix(160))") }
                   ?? L10n.s("；这个模型可能不支持文字输出", "; this model may not support text output"))
        }
        let seen = d.seen.isEmpty ? "" : L10n.s("，看到“\(d.seen)”", ", saw \"\(d.seen)\"")
        return L10n.s("✓ 可用：连接 \(connected)ms，判断 \(asked)ms\(seen)", "✓ Ready: connect \(connected)ms, decision \(asked)ms\(seen)")
    }
}
