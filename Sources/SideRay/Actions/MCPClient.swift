import Foundation

// MARK: - Transports (JSON-RPC 2.0 over stdio or Streamable HTTP)

protocol MCPTransport: Sendable {
    /// Send a request and await the response message (raw JSON object bytes).
    func request(_ message: Data, id: Int) async throws -> Data
    func notify(_ message: Data) async throws
    func close()
}

enum MCPError: Error, CustomStringConvertible {
    case launch(String), closed, timeout(String), rpc(Int, String), protocolError(String)
    var description: String {
        switch self {
        case .launch(let s): L10n.s("MCP 服务启动失败：\(s)", "MCP server failed to start: \(s)")
        case .closed: L10n.s("MCP 连接已关闭", "MCP connection closed")
        case .timeout(let m): L10n.s("MCP 请求超时：\(m)", "MCP request timed out: \(m)")
        case .rpc(let c, let m): L10n.s("MCP 错误 \(c)：\(m)", "MCP error \(c): \(m)")
        case .protocolError(let m): L10n.s("MCP 协议错误：\(m)", "MCP protocol error: \(m)")
        }
    }
}

/// Newline-delimited JSON-RPC over a child process's stdin/stdout.
final class StdioTransport: MCPTransport, @unchecked Sendable {
    private let process = Process()
    private let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var closed = false
    private let timeout: TimeInterval

    init(command: String, args: [String], env: [String: String], timeout: TimeInterval = 30) throws {
        self.timeout = timeout
        // Resolve bare command names (npx, uvx, python3…) through PATH like a shell would.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command] + args
        var environment = ProcessRunner.environment
        for (k, v) in env { environment[k] = v }
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in self?.receive(h.availableData) }
        stderr.fileHandleForReading.readabilityHandler = { h in _ = h.availableData } // drain server logs
        process.terminationHandler = { [weak self] _ in self?.failAll(MCPError.closed) }
        do { try process.run() } catch { throw MCPError.launch("\(command): \(error.localizedDescription)") }
    }

    func request(_ message: Data, id: Int) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                    self.lock.lock()
                    if self.closed { self.lock.unlock(); c.resume(throwing: MCPError.closed); return }
                    self.pending[id] = c
                    self.lock.unlock()
                    self.write(message)
                }
            }
            group.addTask { [timeout] in
                try await Task.sleep(for: .seconds(timeout))
                throw MCPError.timeout("id \(id)")
            }
            defer { group.cancelAll() }
            do {
                let first = try await group.next()!
                return first
            } catch {
                let c = self.lock.withLock { self.pending.removeValue(forKey: id) }
                c?.resume(throwing: error)
                throw error
            }
        }
    }

    func notify(_ message: Data) async throws { write(message) }

    func close() {
        failAll(MCPError.closed)
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    private func write(_ message: Data) {
        var line = message
        line.append(0x0A)
        try? stdin.fileHandleForWriting.write(contentsOf: line)
    }

    private func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer[buffer.startIndex..<nl])
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        lock.unlock()
        for l in lines where !l.isEmpty { dispatch(Data(l)) }
    }

    private func dispatch(_ line: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        if obj["method"] != nil, let id = obj["id"] {
            // Server → client request (ping, roots/list…): answer so the server doesn't stall.
            let reply: [String: Any] = obj["method"] as? String == "ping"
                ? ["jsonrpc": "2.0", "id": id, "result": [:] as [String: Any]]
                : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "not supported"]]
            if let d = try? JSONSerialization.data(withJSONObject: reply) { write(d) }
            return
        }
        guard let id = (obj["id"] as? Int) ?? (obj["id"] as? String).flatMap(Int.init) else { return } // notification
        lock.lock(); let c = pending.removeValue(forKey: id); lock.unlock()
        c?.resume(returning: line)
    }

    private func failAll(_ error: Error) {
        lock.lock()
        closed = true
        let all = pending.values
        pending.removeAll()
        lock.unlock()
        all.forEach { $0.resume(throwing: error) }
    }
}

/// MCP Streamable HTTP: POST each message; the reply is JSON or an SSE stream carrying it.
final class HTTPTransport: MCPTransport, @unchecked Sendable {
    private let url: URL
    private let headers: [String: String]
    private let lock = NSLock()
    private var sessionID: String?
    private let session: URLSession

    init(url: URL, headers: [String: String], timeout: TimeInterval = 30) {
        self.url = url
        self.headers = headers
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        session = URLSession(configuration: cfg)
    }

    func request(_ message: Data, id: Int) async throws -> Data {
        let (data, resp) = try await session.data(for: makeRequest(message))
        guard let http = resp as? HTTPURLResponse else { throw MCPError.protocolError("no HTTP response") }
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") { lock.withLock { sessionID = sid } }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError.rpc(http.statusCode, String(decoding: data.prefix(300), as: UTF8.self))
        }
        guard let reply = Self.extractResponse(body: data, contentType: http.value(forHTTPHeaderField: "Content-Type") ?? "", id: id)
        else { throw MCPError.protocolError(L10n.s("没有找到 id=\(id) 的响应", "No response found for id=\(id)")) }
        return reply
    }

    func notify(_ message: Data) async throws { _ = try? await session.data(for: makeRequest(message)) }
    func close() { session.invalidateAndCancel() }

    private func makeRequest(_ body: Data) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        r.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        let sid = lock.withLock { sessionID }
        if let sid { r.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// Pure: pick the JSON-RPC response with `id` from a JSON body or an SSE body.
    static func extractResponse(body: Data, contentType: String, id: Int) -> Data? {
        func matches(_ d: Data) -> Bool {
            guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
            return (o["id"] as? Int) == id || (o["id"] as? String) == String(id)
        }
        if contentType.contains("text/event-stream") {
            var p = SSEParser()
            for (_, data) in p.chunk(String(decoding: body, as: UTF8.self) + "\n") {
                let d = Data(data.utf8)
                if matches(d) { return d }
            }
            return nil
        }
        return matches(body) ? body : nil
    }
}

// MARK: - Client

struct MCPToolInfo: Sendable, Equatable {
    let name: String
    let description: String
    let schemaJSON: String
    let readOnly: Bool
    let destructive: Bool
}

actor MCPClient {
    let name: String
    private let transport: any MCPTransport
    private var nextID = 1
    private(set) var tools: [MCPToolInfo] = []

    init(name: String, transport: any MCPTransport) {
        self.name = name
        self.transport = transport
    }

    static func make(name: String, config c: MCPServerConfig) throws -> MCPClient {
        if let cmd = c.command {
            return MCPClient(name: name, transport: try StdioTransport(command: cmd, args: c.args ?? [], env: c.env ?? [:]))
        }
        if let u = c.url, let url = URL(string: u) {
            return MCPClient(name: name, transport: HTTPTransport(url: url, headers: c.headers ?? [:]))
        }
        throw MCPError.launch(L10n.s("\(name): 需要 command 或 url", "\(name): command or url required"))
    }

    func connect() async throws {
        _ = try await call("initialize", [
            "protocolVersion": "2025-06-18",
            "capabilities": [String: Any](),
            "clientInfo": ["name": "SideRay", "version": "0.1.0"],
        ])
        try await transport.notify(try JSON.data(["jsonrpc": "2.0", "method": "notifications/initialized"]))
        var all: [MCPToolInfo] = []
        var cursor: String?
        repeat {
            let result = try await call("tools/list", cursor.map { ["cursor": $0] } ?? [:])
            for t in result["tools"] as? [[String: Any]] ?? [] {
                guard let n = t["name"] as? String else { continue }
                let ann = t["annotations"] as? [String: Any] ?? [:]
                let schema = (try? JSON.data(t["inputSchema"] as? [String: Any] ?? ["type": "object"]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? #"{"type":"object"}"#
                all.append(MCPToolInfo(name: n, description: t["description"] as? String ?? "", schemaJSON: schema,
                                       readOnly: ann["readOnlyHint"] as? Bool ?? false,
                                       destructive: ann["destructiveHint"] as? Bool ?? false))
            }
            cursor = result["nextCursor"] as? String
        } while cursor != nil && all.count < 500
        tools = all
    }

    /// Returns (text, isError). Arguments cross as JSON text (Sendable).
    func callTool(_ tool: String, argumentsJSON: String) async -> (String, Bool) {
        do {
            let args = JSON.object(argumentsJSON) as? [String: Any] ?? [:]
            let r = try await call("tools/call", ["name": tool, "arguments": args])
            let parts = (r["content"] as? [[String: Any]] ?? []).map { p -> String in
                switch p["type"] as? String {
                case "text": return p["text"] as? String ?? ""
                case "image": return L10n.s("[图片]", "[image]")
                case "resource": return ((p["resource"] as? [String: Any])?["text"] as? String) ?? L10n.s("[资源]", "[resource]")
                default: return ""
                }
            }
            var text = parts.joined(separator: "\n")
            if text.isEmpty, let structured = r["structuredContent"], let d = try? JSON.data(structured) {
                text = String(decoding: d, as: UTF8.self)
            }
            return (text.isEmpty ? L10n.s("（无输出）", "(no output)") : text, r["isError"] as? Bool ?? false)
        } catch {
            return ("\(error)", true)
        }
    }

    func readResource(_ uri: String) async -> String? {
        guard let r = try? await call("resources/read", ["uri": uri]) else { return nil }
        let texts = (r["contents"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    func close() { transport.close() }

    private func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let id = nextID
        nextID += 1
        let msg = try JSON.data(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let reply = try await transport.request(msg, id: id)
        guard let obj = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] else {
            throw MCPError.protocolError(L10n.s("响应不是 JSON", "Response is not JSON"))
        }
        if let e = obj["error"] as? [String: Any] {
            throw MCPError.rpc(e["code"] as? Int ?? 0, e["message"] as? String ?? "")
        }
        return obj["result"] as? [String: Any] ?? [:]
    }
}

// MARK: - Hub + tool adapter

@MainActor
final class MCPHub {
    private var clients: [String: MCPClient] = [:]
    private var configs: [String: MCPServerConfig] = [:]
    private(set) var tools: [any Tool] = []
    private(set) var status: [String: String] = [:]
    var onChange: (() -> Void)?

    /// (Re)connect servers whose config changed. Connections happen in the background (lazy, non-blocking).
    func apply(_ servers: [String: MCPServerConfig]) {
        let wanted = servers.filter { $0.value.disabled != true }
        for (name, client) in clients where wanted[name] != configs[name] {
            Task { await client.close() }
            clients[name] = nil
            status[name] = nil
        }
        configs = wanted
        for (name, cfg) in wanted where clients[name] == nil {
            status[name] = L10n.s("连接中…", "Connecting…")
            Task { await self.connect(name, cfg) }
        }
        rebuildTools()
    }

    func shutdown() { for c in clients.values { Task { await c.close() } } }

    private var contextCache: (text: String?, at: Date) = (nil, .distantPast)

    /// Text of configured `contextResources` across servers, cached for 5 minutes (for the watcher).
    func contextText(maxChars: Int = 2000) async -> String? {
        if Date().timeIntervalSince(contextCache.at) < 300 { return contextCache.text }
        var parts: [String] = []
        for name in clients.keys.sorted() {
            guard let client = clients[name], let uris = configs[name]?.contextResources else { continue }
            for uri in uris {
                if let t = await client.readResource(uri) { parts.append("[\(name) · \(uri)]\n" + String(t.prefix(maxChars))) }
            }
        }
        let text = parts.isEmpty ? nil : parts.joined(separator: "\n\n")
        contextCache = (text, Date())
        return text
    }

    private func connect(_ name: String, _ cfg: MCPServerConfig) async {
        do {
            let client = try MCPClient.make(name: name, config: cfg)
            try await client.connect()
            guard configs[name] == cfg else { await client.close(); return }   // config changed meanwhile
            clients[name] = client
            let n = await client.tools.count
            status[name] = L10n.s("已连接（\(n) 个工具）", "Connected (\(n) \(n == 1 ? "tool" : "tools"))")
            Log.app.info("MCP \(name, privacy: .public): \(n) tools")
        } catch {
            status[name] = L10n.s("失败：\(error)", "Failed: \(error)")
            Log.app.error("MCP \(name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
        rebuildTools()
    }

    private func rebuildTools() {
        Task {
            var out: [any Tool] = []
            for name in clients.keys.sorted() {
                guard let client = clients[name] else { continue }
                let trust = configs[name]?.trust ?? .auto
                for info in await client.tools.sorted(by: { $0.name < $1.name }) {
                    if trust == .readonly && !info.readOnly { continue }
                    out.append(MCPTool(server: name, info: info, trust: trust, client: client))
                }
            }
            tools = out
            onChange?()
        }
    }

    /// `mcp__<server>__<tool>`, restricted to [A-Za-z0-9_-] and 64 chars (provider tool-name rules).
    nonisolated static func toolName(server: String, tool: String) -> String {
        let raw = "mcp__\(server)__\(tool)"
        let cleaned = String(raw.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_" || $0 == "-" ? Character($0) : "_" })
        return String(cleaned.prefix(64))
    }
}

struct MCPTool: Tool {
    let server: String
    let info: MCPToolInfo
    let trust: MCPServerConfig.Trust
    let client: MCPClient

    var spec: ToolSpec {
        ToolSpec(name: MCPHub.toolName(server: server, tool: info.name),
                 description: "[MCP: \(server)] " + info.description, schemaJSON: info.schemaJSON)
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        (Self.risk(trust: trust, info: info), "\(server) · \(info.name)")
    }

    nonisolated static func risk(trust: MCPServerConfig.Trust, info: MCPToolInfo) -> Risk {
        switch trust {
        case .ask: return .high
        case .readonly: return .safe
        case .auto: return info.destructive ? .high : (info.readOnly ? .safe : .normal)
        }
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        var args = input
        args.removeValue(forKey: "risk")
        let json = (try? JSON.data(args)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let (text, isError) = await client.callTool(info.name, argumentsJSON: json)
        return ToolResult(content: ProcessRunner.clip(text, max: context.config.maxOutputChars), isError: isError)
    }
}
