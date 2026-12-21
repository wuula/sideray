import CryptoKit
import Foundation

// MARK: - Transports (JSON-RPC 2.0 over stdio or Streamable HTTP)

protocol MCPTransport: Sendable {
    /// Send a request and await the response message (raw JSON object bytes).
    func request(_ message: Data, id: Int) async throws -> Data
    func notify(_ message: Data) async throws
    func close()
}

enum MCPError: Error, CustomStringConvertible {
    case launch(String), closed, exited(String), timeout(String), rpc(Int, String), protocolError(String)
    var description: String {
        switch self {
        case .launch(let s): L10n.s("MCP 服务启动失败：\(s)", "MCP server failed to start: \(s)")
        case .closed: L10n.s("MCP 连接已关闭", "MCP connection closed")
        case .exited(let why): L10n.s("MCP 服务退出了：\(why)", "MCP server exited: \(why)")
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
    private let writeLock = NSLock()
    private var buffer = Data()
    private var errTail = Data()          // last bit of the server's stderr, shown if it dies
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var cancelledIDs: Set<Int> = []
    private var closed = false
    private let timeout: TimeInterval
    private static let maxBufferBytes = 16 * 1024 * 1024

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
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.receive(d)
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.keepErr(d)
        }
        process.terminationHandler = { [weak self] p in
            guard let self else { return }
            let tail = self.lock.withLock { String(decoding: self.errTail, as: UTF8.self) }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.failAll(tail.isEmpty ? MCPError.exited(L10n.s("退出码 \(p.terminationStatus)", "exit code \(p.terminationStatus)"))
                                      : MCPError.exited(String(tail.suffix(300))))
        }
        do { try process.run() } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw MCPError.launch("\(command): \(error.localizedDescription)")
        }
    }

    func request(_ message: Data, id: Int) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                    self.lock.lock()
                    if self.closed {
                        self.lock.unlock()
                        c.resume(throwing: MCPError.closed)
                        return
                    }
                    if self.cancelledIDs.remove(id) != nil || Task.isCancelled {
                        self.lock.unlock()
                        c.resume(throwing: CancellationError())
                        return
                    }
                    self.pending[id] = c
                    self.lock.unlock()
                    do {
                        try self.write(message)
                    } catch {
                        let pendingCont = self.lock.withLock { self.pending.removeValue(forKey: id) }
                        pendingCont?.resume(throwing: error)
                    }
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
                let c: CheckedContinuation<Data, Error>? = self.lock.withLock {
                    if let existing = self.pending.removeValue(forKey: id) {
                        return existing
                    }
                    // Cancellation/timeout won before Task 1 inserted into `pending`: mark cancelled so Task 1 exits cleanly.
                    self.cancelledIDs.insert(id)
                    return nil
                }
                c?.resume(throwing: error)
                throw error
            }
        }
    }

    func notify(_ message: Data) async throws { try write(message) }

    func close() {
        failAll(MCPError.closed)
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        writeLock.withLock { try? stdin.fileHandleForWriting.close() }
        if process.isRunning {
            let pid = process.processIdentifier
            ProcessRunner.killTree(pid: pid, signal: SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [process] in
                if process.isRunning { ProcessRunner.killTree(pid: pid, signal: SIGKILL) }
            }
        }
    }

    private func keepErr(_ d: Data) {
        guard !d.isEmpty else { return }
        lock.withLock {
            errTail.append(d)
            if errTail.count > 2000 { errTail = errTail.suffix(1000) }
        }
    }

    private func write(_ message: Data) throws {
        var line = message
        line.append(0x0A)
        try writeLock.withLock {
            try stdin.fileHandleForWriting.write(contentsOf: line)
        }
    }

    private func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        buffer.append(data)
        if buffer.count > Self.maxBufferBytes {
            buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            failAll(MCPError.protocolError(L10n.s("MCP 输出超过体积上限", "MCP stdout exceeded buffer limit")))
            close()
            return
        }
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
            if let d = try? JSONSerialization.data(withJSONObject: reply) { try? write(d) }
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

    /// Notifications get no reply worth waiting for: some servers hold the request open (Exa does when the
    /// protocol version doesn't match), which would stall connecting for the whole request timeout.
    func notify(_ message: Data) async throws {
        var r = makeRequest(message)
        r.timeoutInterval = 5
        _ = try? await session.data(for: r)
    }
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

struct MCPToolInfo: Sendable, Equatable, Codable {
    let name: String
    let description: String
    let schemaJSON: String
    let readOnly: Bool
    let destructive: Bool
}

struct MCPCallResult: Sendable, Equatable {
    var text: String
    var isError: Bool
    /// The server said it's throttled (HTTP 429, or a `…rateLimited` flag in `_meta`): not a real result.
    var rateLimited = false
    /// The connection died under the call (process exited / closed): worth one reconnect.
    var connectionLost = false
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
        var pages = 0
        repeat {
            pages += 1
            let result = try await call("tools/list", cursor.map { ["cursor": $0] } ?? [:])
            let batch = result["tools"] as? [[String: Any]] ?? []
            for t in batch {
                guard let n = t["name"] as? String else { continue }
                let ann = t["annotations"] as? [String: Any] ?? [:]
                let schema = (try? JSON.data(t["inputSchema"] as? [String: Any] ?? ["type": "object"]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? #"{"type":"object"}"#
                all.append(MCPToolInfo(name: n, description: t["description"] as? String ?? "", schemaJSON: schema,
                                       readOnly: ann["readOnlyHint"] as? Bool ?? false,
                                       destructive: ann["destructiveHint"] as? Bool ?? false))
            }
            let next = result["nextCursor"] as? String
            cursor = (next?.isEmpty == false && !batch.isEmpty) ? next : nil
        } while cursor != nil && all.count < 500 && pages < 50
        tools = all
    }

    /// Arguments cross as JSON text (Sendable).
    func callTool(_ tool: String, argumentsJSON: String) async -> MCPCallResult {
        do {
            let args = JSON.object(argumentsJSON) as? [String: Any] ?? [:]
            return Self.toolResult(try await call("tools/call", ["name": tool, "arguments": args]))
        } catch let e as MCPError {
            switch e {
            case .closed, .exited: return MCPCallResult(text: "\(e)", isError: true, connectionLost: true)
            case .rpc(429, _): return MCPCallResult(text: "\(e)", isError: true, rateLimited: true)
            default: return MCPCallResult(text: "\(e)", isError: true)
            }
        } catch {
            return MCPCallResult(text: "\(error)", isError: true)
        }
    }

    /// Pure: the text of a `tools/call` result.
    static func toolResult(_ r: [String: Any]) -> MCPCallResult {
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
        if isRateLimited(r["_meta"] as? [String: Any]) {
            return MCPCallResult(text: L10n.s("服务暂时被限流了", "The server is rate-limiting right now")
                                 + (text.isEmpty ? "" : "：" + String(text.prefix(200))), isError: true, rateLimited: true)
        }
        return MCPCallResult(text: text.isEmpty ? L10n.s("（无输出）", "(no output)") : text, isError: r["isError"] as? Bool ?? false)
    }

    /// Servers flag a throttled call in `_meta` under their own namespace (Exa: `ai.exa/rateLimited`).
    static func isRateLimited(_ meta: [String: Any]?) -> Bool {
        (meta ?? [:]).contains { k, v in
            let key = k.lowercased()
            return (key.hasSuffix("ratelimited") || key.hasSuffix("rate_limited")) && (v as? Bool) == true
        }
    }

    func readResource(_ uri: String) async -> String? {
        guard let r = try? await call("resources/read", ["uri": uri]) else { return nil }
        let texts = (r["contents"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    func close() { transport.close() }
    /// Synchronous transport close for `applicationWillTerminate` so stdio children are terminated before exit.
    nonisolated func closeSync() { transport.close() }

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

/// Owns the MCP servers, lazily: nothing is connected at launch when a server's tool list is cached
/// (`Paths.mcpCache`, keyed by a hash of how it's launched); a server is connected on its first tool call
/// and dropped again after `idleTimeout` without calls, so local servers don't keep a process around.
@MainActor
final class MCPHub {
    private var clients: [String: MCPClient] = [:]
    private var connecting: [String: Task<MCPClient, Error>] = [:]
    private var connectGen: [String: Int] = [:]
    private var isShutDown = false
    private var configs: [String: MCPServerConfig] = [:]
    /// Tool list per server: from the cache until connected, then live.
    private var infos: [String: [MCPToolInfo]] = [:]
    private var idle: [String: Task<Void, Never>] = [:]
    private(set) var tools: [MCPTool] = []
    private(set) var status: [String: String] = [:]
    /// The MCP tool used behind `web_search` (`"server/tool"`); not offered on its own as well.
    private(set) var searchTool: String?
    var onChange: (() -> Void)?

    private let cacheURL: URL
    private let idleTimeout: Duration
    private var cache: [String: CacheEntry]

    struct CacheEntry: Codable, Equatable {
        var fingerprint: String
        var tools: [MCPToolInfo]
    }

    init(cacheURL: URL = Paths.mcpCache, idleTimeout: Duration = .seconds(600)) {
        self.cacheURL = cacheURL
        self.idleTimeout = idleTimeout
        cache = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode([String: CacheEntry].self, from: $0) } ?? [:]
    }

    /// Tool names per server (for the settings page).
    var toolNames: [String: [String]] { infos.mapValues { $0.map(\.name).sorted() } }
    var isConnected: Set<String> { Set(clients.keys) }
    func info(server: String, tool: String) -> MCPToolInfo? { infos[server]?.first { $0.name == tool } }
    /// Like `info`, but connects first when the server's tools aren't known yet (no cache).
    func loadInfo(server: String, tool: String) async -> MCPToolInfo? {
        if infos[server] == nil { _ = try? await client(server) }
        return info(server: server, tool: tool)
    }

    /// `"server/tool"` of every tool that looks like a web search and takes a query we can fill in.
    var searchCandidates: [String] {
        configs.keys.sorted().flatMap { name in
            (infos[name] ?? []).filter { MCPSearchArgs.looksLikeSearch($0) }.map { "\(name)/\($0.name)" }.sorted()
        }
    }

    /// Take a new config. Servers with a cached tool list stay disconnected; the rest connect once
    /// in the background to learn their tools (then idle out).
    func apply(_ servers: [String: MCPServerConfig], searchTool: String? = nil) {
        let wanted = servers.filter { $0.value.disabled != true }
        let old = configs
        for name in Set(old.keys).union(clients.keys) where wanted[name] != old[name] {
            drop(name)
            infos[name] = nil
            status[name] = nil
        }
        configs = wanted
        self.searchTool = searchTool
        for (name, cfg) in wanted where old[name] != cfg {
            if let hit = cache[name], hit.fingerprint == Self.fingerprint(cfg) {
                infos[name] = hit.tools
                status[name] = standby(hit.tools.count)
            } else {
                status[name] = L10n.s("连接中…", "Connecting…")
                Task { _ = try? await self.client(name) }
            }
        }
        rebuildTools()
    }

    /// Settings "Reconnect": connect now and refresh the tool list.
    func reconnect(_ name: String) {
        guard configs[name] != nil else { return }
        drop(name)
        status[name] = L10n.s("连接中…", "Connecting…")
        onChange?()
        Task { _ = try? await self.client(name) }
    }

    /// Call a tool, connecting first if needed; one reconnect if the connection died under it.
    func call(server: String, tool: String, argumentsJSON: String) async -> MCPCallResult {
        for attempt in 0..<2 {
            let c: MCPClient
            do { c = try await client(server) } catch { return MCPCallResult(text: "\(error)", isError: true) }
            let r = await c.callTool(tool, argumentsJSON: argumentsJSON)
            if r.connectionLost && attempt == 0 { drop(server); continue }
            armIdle(server)
            return r
        }
        return MCPCallResult(text: "\(MCPError.closed)", isError: true)
    }

    func shutdown() {
        isShutDown = true
        configs.removeAll()
        for name in Set(clients.keys).union(connecting.keys).union(idle.keys) { drop(name) }
    }

    private var contextCache: (text: String?, at: Date) = (nil, .distantPast)

    /// Text of configured `contextResources` across servers, cached for 5 minutes (for the watcher).
    func contextText(maxChars: Int = 2000) async -> String? {
        if Date().timeIntervalSince(contextCache.at) < 300 { return contextCache.text }
        var parts: [String] = []
        for name in configs.keys.sorted() {
            guard let uris = configs[name]?.contextResources, !uris.isEmpty,
                  let client = try? await client(name) else { continue }
            for uri in uris {
                if let t = await client.readResource(uri) { parts.append("[\(name) · \(uri)]\n" + String(t.prefix(maxChars))) }
            }
            armIdle(name)
        }
        let text = parts.isEmpty ? nil : parts.joined(separator: "\n\n")
        contextCache = (text, Date())
        return text
    }

    /// The live client, connecting (once, shared by concurrent callers) if needed.
    private func client(_ name: String) async throws -> MCPClient {
        guard !isShutDown else { throw MCPError.closed }
        if let c = clients[name] { return c }
        if let t = connecting[name] { return try await t.value }
        guard let cfg = configs[name] else { throw MCPError.closed }
        let gen = (connectGen[name] ?? 0) + 1
        connectGen[name] = gen
        let task = Task { () throws -> MCPClient in
            let c = try MCPClient.make(name: name, config: cfg)
            do { try await c.connect() } catch { c.closeSync(); throw error }
            return c
        }
        connecting[name] = task
        do {
            let c = try await task.value
            if connectGen[name] == gen { connecting[name] = nil }
            guard !isShutDown, connectGen[name] == gen, configs[name] == cfg else {
                c.closeSync()
                throw MCPError.closed
            }
            clients.removeValue(forKey: name)?.closeSync()
            clients[name] = c
            let list = await c.tools
            if infos[name] != list { infos[name] = list }
            remember(name, cfg, list)
            status[name] = L10n.s("已连接（\(list.count) 个工具）", "Connected (\(list.count) \(list.count == 1 ? "tool" : "tools"))")
            Log.app.info("MCP \(name, privacy: .public): \(list.count) tools")
            armIdle(name)
            rebuildTools()
            return c
        } catch {
            if connectGen[name] == gen { connecting[name] = nil }
            if !isShutDown, connectGen[name] == gen, configs[name] == cfg {
                status[name] = L10n.s("失败：\(error)", "Failed: \(error)")
                onChange?()
            }
            Log.app.error("MCP \(name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private func armIdle(_ name: String) {
        idle[name]?.cancel()
        let timeout = idleTimeout
        idle[name] = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, self.clients[name] != nil else { return }
            self.drop(name)
            self.status[name] = self.standby(self.infos[name]?.count ?? 0)
            self.onChange?()
        }
    }

    private func drop(_ name: String) {
        connectGen[name] = (connectGen[name] ?? 0) + 1
        idle.removeValue(forKey: name)?.cancel()
        connecting.removeValue(forKey: name)?.cancel()
        if let c = clients.removeValue(forKey: name) { c.closeSync() }
    }

    private func standby(_ n: Int) -> String {
        L10n.s("待命（\(n) 个工具，用到时再连）", "Standby (\(n) \(n == 1 ? "tool" : "tools"), connects when used)")
    }

    private func remember(_ name: String, _ cfg: MCPServerConfig, _ list: [MCPToolInfo]) {
        let entry = CacheEntry(fingerprint: Self.fingerprint(cfg), tools: list)
        guard cache[name] != entry else { return }
        cache[name] = entry
        cache = cache.filter { configs[$0.key] != nil || $0.key == name }
        if let d = try? JSONEncoder().encode(cache) { try? d.write(to: cacheURL, options: .atomic) }
    }

    /// What determines a server's tool list: how it's launched / reached. Hashed (headers may hold tokens).
    nonisolated static func fingerprint(_ c: MCPServerConfig) -> String {
        var launch = MCPServerConfig()
        (launch.command, launch.args, launch.env, launch.url, launch.headers) = (c.command, c.args, c.env, c.url, c.headers)
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        let data = (try? enc.encode(launch)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func rebuildTools() {
        var out: [MCPTool] = []
        for name in configs.keys.sorted() {
            guard let cfg = configs[name] else { continue }
            let trust = cfg.trust ?? .auto
            for var info in (infos[name] ?? []).sorted(by: { $0.name < $1.name }) {
                if cfg.assumeReadOnly == true && !info.readOnly {
                    info = MCPToolInfo(name: info.name, description: info.description, schemaJSON: info.schemaJSON,
                                       readOnly: true, destructive: false)
                }
                if trust == .readonly && !info.readOnly { continue }
                if "\(name)/\(info.name)" == searchTool { continue }
                out.append(MCPTool(server: name, info: info, trust: trust, hub: self))
            }
        }
        tools = out
        onChange?()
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
    weak var hub: MCPHub?

    var spec: ToolSpec {
        ToolSpec(name: MCPHub.toolName(server: server, tool: info.name),
                 description: "[MCP: \(server)] " + info.description, schemaJSON: info.schemaJSON)
    }

    /// Runs without asking (offered even when actions are off).
    var isSafe: Bool { Self.risk(trust: trust, info: info) == .safe }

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
        guard let hub else { return .error(MCPError.closed.description) }
        var args = input
        args.removeValue(forKey: "risk")
        let json = (try? JSON.data(args)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let r = await hub.call(server: server, tool: info.name, argumentsJSON: json)
        return ToolResult(content: ProcessRunner.clip(r.text, max: context.config.maxOutputChars), isError: r.isError)
    }
}

// MARK: - Import (settings "Add server")

/// Turns whatever the user pastes into named server configs: a Claude Desktop / Cursor style
/// `{"mcpServers": {…}}`, a bare `{name: {…}}` map, a single server object, a URL, or a command line.
enum MCPImport {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func parse(_ raw: String, name: String? = nil) throws -> [String: MCPServerConfig] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure(description: L10n.s("内容是空的", "Nothing to import")) }
        let given = name.map(sanitize).flatMap { $0.isEmpty ? nil : $0 }

        if text.hasPrefix("{") {
            guard let obj = JSON.object(text) as? [String: Any] else {
                throw Failure(description: L10n.s("不是合法的 JSON", "Not valid JSON"))
            }
            if let servers = (obj["mcpServers"] ?? obj["servers"]) as? [String: Any] { return try map(servers) }
            if obj["command"] != nil || url(in: obj) != nil {
                let cfg = try server(obj, name: given ?? "server")
                return [given ?? derivedName(cfg): cfg]
            }
            if !obj.isEmpty, obj.values.allSatisfy({ $0 is [String: Any] }) { return try map(obj) }
            throw Failure(description: L10n.s("没找到 mcpServers、command 或 url", "No mcpServers, command or url found"))
        }
        if let u = URL(string: text), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", u.host != nil {
            let cfg = MCPServerConfig(url: text)
            return [given ?? derivedName(cfg): cfg]
        }
        // A command line: `npx -y @modelcontextprotocol/server-filesystem ~/Documents`
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let cfg = MCPServerConfig(command: parts[0], args: parts.count > 1 ? Array(parts.dropFirst()) : nil)
        return [given ?? derivedName(cfg): cfg]
    }

    private static func map(_ servers: [String: Any]) throws -> [String: MCPServerConfig] {
        var out: [String: MCPServerConfig] = [:]
        for (k, v) in servers {
            guard let o = v as? [String: Any] else { continue }
            let n = sanitize(k)
            out[n.isEmpty ? "server" : n] = try server(o, name: k)
        }
        if out.isEmpty { throw Failure(description: L10n.s("里面没有服务", "No servers in it")) }
        return out
    }

    private static func url(in o: [String: Any]) -> String? {
        (o["url"] ?? o["serverUrl"] ?? o["httpUrl"]) as? String
    }

    private static func server(_ o: [String: Any], name: String) throws -> MCPServerConfig {
        var c = MCPServerConfig()
        c.command = o["command"] as? String
        c.args = (o["args"] as? [Any])?.map { "\($0)" }
        c.env = (o["env"] as? [String: Any])?.mapValues { "\($0)" }
        c.url = url(in: o)
        c.headers = (o["headers"] as? [String: Any])?.mapValues { "\($0)" }
        c.trust = (o["trust"] as? String).flatMap(MCPServerConfig.Trust.init(rawValue:))
        c.disabled = o["disabled"] as? Bool
        c.contextResources = o["contextResources"] as? [String]
        if c.command == nil && c.url == nil {
            throw Failure(description: L10n.s("「\(name)」既没有 command 也没有 url", "\"\(name)\" has neither command nor url"))
        }
        return c
    }

    /// A short name from the URL host or the package / script name.
    static func derivedName(_ c: MCPServerConfig) -> String {
        if let u = c.url.flatMap(URL.init(string:)), let host = u.host {
            let labels = host.split(separator: ".").filter { !["www", "mcp", "api", "com", "ai", "io", "dev", "net", "org", "app"].contains($0) }
            return sanitize(String(labels.first ?? Substring(host)))
        }
        let candidates = (c.args ?? []).filter { !$0.hasPrefix("-") } + [c.command ?? "server"]
        let pick = candidates.first { $0.contains("mcp") || $0.contains("server") || $0.hasPrefix("@") } ?? candidates[0]
        var n = pick.split(separator: "/").last.map(String.init) ?? pick
        for p in ["server-", "mcp-server-", "mcp-"] where n.hasPrefix(p) { n.removeFirst(p.count) }
        for p in ["-mcp-server", "-mcp", "-server"] where n.hasSuffix(p) { n.removeLast(p.count) }
        n = n.components(separatedBy: "@").first ?? n
        let s = sanitize(n)
        return s.isEmpty ? "server" : s
    }

    static func sanitize(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" }
            .map(Character.init).prefix(32))
    }
}
