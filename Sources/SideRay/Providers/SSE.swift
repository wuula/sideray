import Foundation

/// Minimal Server-Sent Events line parser. Emits on every `data:` line (all provider APIs we use
/// put one JSON object per data line), so it doesn't depend on blank-line delimiters surviving.
struct SSEParser {
    private(set) var currentEvent: String?
    private var buffer = ""

    /// Feed one line (without trailing newline). Returns (event, data) when a data line completes.
    mutating func line(_ raw: String) -> (event: String?, data: String)? {
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if line.isEmpty { currentEvent = nil; return nil }
        if line.hasPrefix(":") { return nil }                       // comment / keep-alive
        if line.hasPrefix("event:") {
            currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            return nil
        }
        if line.hasPrefix("data:") {
            var d = line.dropFirst(5)
            if d.first == " " { d = d.dropFirst() }
            return (currentEvent, String(d))
        }
        return nil
    }

    /// Feed an arbitrary chunk (tests). Splits on newlines, keeps a partial trailing line buffered.
    mutating func chunk(_ s: String) -> [(event: String?, data: String)] {
        buffer += s
        var out: [(String?, String)] = []
        // "\r\n" is a single grapheme Character in Swift, so match both forms.
        while let r = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            let l = String(buffer[..<r])
            buffer = String(buffer[buffer.index(after: r)...])
            if let e = line(l) { out.append(e) }
        }
        return out
    }
}

/// Shared HTTP plumbing: one URLSession (connection reuse / HTTP/2), SSE decode, metrics.
enum HTTPStreaming {
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60     // max gap between bytes
        cfg.timeoutIntervalForResource = 600
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    static func run<D: StreamDecoder & Sendable>(
        _ request: URLRequest, decoder: D, label: String
    ) -> AsyncThrowingStream<LLMEvent, Error> {
        let usageKind = UsageContext.kind
        let estInput = UsageContext.estimatedInputTokens
        let callCounted = UsageContext.callCounted
        return AsyncThrowingStream { continuation in
            let task = Task {
                let start = Date()
                var firstToken: Date?
                var decoder = decoder
                var parser = SSEParser()
                var finished = false
                var usageRecorded = false
                var got200 = false
                var emittedChars = 0
                func recordUsage(_ usage: LLMUsage) {
                    let countCall = callCounted?.withLock { counted -> Bool in
                        if counted { return false }
                        counted = true
                        return true
                    } ?? true
                    UsageTracker.shared.record(kind: usageKind, usage: usage, countCall: countCall)
                }
                func fallbackUsage() -> LLMUsage {
                    let inTok = estInput > 0 ? estInput : max(0, (request.httpBody?.count ?? 0) / 4)
                    let outTok = emittedChars > 0 ? max(1, emittedChars / 3) : 0
                    return LLMUsage(inputTokens: inTok, outputTokens: outTok)
                }
                func emit(_ events: [LLMEvent]) {
                    for e in events {
                        switch e {
                        case .textDelta(let s):
                            if firstToken == nil { firstToken = Date() }
                            emittedChars += s.count
                        case .reasoningDelta(let s):
                            emittedChars += s.count
                        case .toolCall(_, _, let args):
                            if firstToken == nil { firstToken = Date() }
                            emittedChars += args.count
                        case .done(let usage, let stop):
                            finished = true
                            usageRecorded = true
                            let effective = (usage.inputTokens == 0 && usage.outputTokens == 0 && (estInput > 0 || emittedChars > 0))
                                ? fallbackUsage() : usage
                            recordUsage(effective)
                            let ttft = firstToken.map { Int($0.timeIntervalSince(start) * 1000) } ?? -1
                            Metrics.log("llm", ["provider": label, "ttft_ms": ttft,
                                                "total_ms": Int(Date().timeIntervalSince(start) * 1000),
                                                "in": usage.inputTokens, "out": usage.outputTokens,
                                                "cache_read": usage.cacheReadTokens, "cache_write": usage.cacheWriteTokens,
                                                "stop": stop ?? "-"])
                        default: break
                        }
                        continuation.yield(e)
                    }
                }
                do {
                    var (bytes, response) = try await session.bytes(for: request)
                    // Transient gateway/overload errors before any byte: one retry after a short pause.
                    if let http = response as? HTTPURLResponse, Self.retryable.contains(http.statusCode) {
                        Metrics.log("llm_retry", ["provider": label, "status": http.statusCode])
                        let wait = (http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? 0.8).clamped(0.2, 5)
                        try await Task.sleep(for: .seconds(wait))
                        (bytes, response) = try await session.bytes(for: request)
                    }
                    guard let http = response as? HTTPURLResponse else { throw LLMError.stream("no HTTP response") }
                    guard http.statusCode == 200 else {
                        var body = ""
                        for try await l in bytes.lines { body += l; if body.count > 2000 { break } }
                        throw LLMError.http(status: http.statusCode, body: body)
                    }
                    got200 = true
                    for try await l in bytes.lines {
                        try Task.checkCancellation()
                        if let (event, data) = parser.line(l) {
                            emit(try decoder.consume(event: event, data: data))
                        }
                    }
                    if !finished { emit(decoder.finish()) }
                    if !usageRecorded { recordUsage(fallbackUsage()) }
                    continuation.finish()
                } catch {
                    // Consumer stopped reading (early exit / superseded) — still count the billable HTTP 200 call & tokens.
                    let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                    if got200 && !usageRecorded {
                        recordUsage(fallbackUsage())
                    }
                    if !cancelled { Metrics.log("llm_error", ["provider": label, "error": String(describing: error).prefix(300).description]) }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static let retryable: Set<Int> = [429, 502, 503, 504, 529]

    static func jsonRequest(url: URL, headers: [String: String], body: Data) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// Appends a path to a base URL without double slashes ("…/v1" + "chat/completions").
    static func endpoint(_ base: String, _ path: String) -> URL? {
        var b = base
        while b.hasSuffix("/") { b.removeLast() }
        return URL(string: b + "/" + path)
    }
}

extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(hi, Swift.max(lo, self)) }
}
