import Darwin
import Foundation
import PDFKit

// Web access for conversations: `web_search` and `fetch_page`, plain function tools, so they work with any chat
// model (DeepSeek through a relay included) — the search itself happens here, not inside the model's provider.
//
// Search: free Exa (its public MCP endpoint, called statelessly; an optional Exa key lifts the rate limit), or —
// when `roles.search` is on — a web-capable model (OpenAI Responses API with the built-in `web_search` tool), or
// any connected MCP server's search tool (`web.searchTool`). The model always sees the same two tools.
// Pages: fetched directly from this Mac; Exa's reader is the fallback for pages that refuse plain requests.

/// Errors shown to the model (and in the settings test) as plain sentences.
struct WebError: Error, CustomStringConvertible {
    let description: String
    var isRateLimited = false
    init(_ s: String, rateLimited: Bool = false) { description = s; isRateLimited = rateLimited }
    static var rateLimited: WebError {
        WebError(rateLimited: true, L10n.s("免费搜索暂时被限流了，稍后再试；在设置 → 联网与扩展里填一个 Exa Key（免费注册）可以不受限",
                        "Free search is rate-limited right now; try again later, or add an Exa key (free sign-up) in Settings → Web & MCP"))
    }
    private init(rateLimited: Bool, _ s: String) { description = s; isRateLimited = rateLimited }
}

enum WebSearch {
    static let exaEndpoint = "https://mcp.exa.ai/mcp"
    static let exaKeyName = "exa"

    enum Source: Equatable {
        case free
        case model(provider: String, model: String)
        case mcp(server: String, tool: String)
    }

    static func source(_ config: SideRayConfig) -> Source {
        if let st = config.web.searchTool, let (server, tool) = splitTool(st),
           let s = config.mcpServers[server], s.disabled != true {
            return .mcp(server: server, tool: tool)
        }
        if let r = config.roles.search, r.isOn, modelConfigured(config) { return .model(provider: r.provider, model: r.model) }
        return .free
    }

    /// `"server/tool"` → (server, tool); the tool name may itself contain slashes.
    static func splitTool(_ s: String) -> (String, String)? {
        guard let i = s.firstIndex(of: "/") else { return nil }
        let server = String(s[..<i]), tool = String(s[s.index(after: i)...])
        return server.isEmpty || tool.isEmpty ? nil : (server, tool)
    }

    /// A web-capable model is filled in (switched on or not): the free search falls back to it when throttled.
    static func modelConfigured(_ config: SideRayConfig) -> Bool {
        guard let r = config.roles.search else { return false }
        return config.providers[r.provider] != nil && !r.model.isEmpty
    }

    /// Search with whatever's configured. Returns text for the model (titles, URLs, excerpts / a cited answer).
    /// An MCP search source that fails hands over to the built-in chain (free Exa → web-capable model).
    @MainActor
    static func search(_ query: String, config: SideRayConfig, count: Int? = nil, mcp: MCPHub? = nil) async throws -> String {
        let n = count ?? config.web.maxResults
        switch source(config) {
        case .mcp(let server, let tool):
            do {
                guard let mcp else { throw WebError(L10n.s("扩展服务没有加载", "MCP isn't loaded")) }
                return try await mcpSearch(query, server: server, tool: tool, count: n, hub: mcp)
            } catch {
                Log.app.info("MCP search \(server, privacy: .public)/\(tool, privacy: .public) failed, using Exa: \(String(describing: error), privacy: .public)")
                return try await freeSearch(query, config: config, count: n)
            }
        case .free:
            return try await freeSearch(query, config: config, count: n)
        case .model:
            return try await modelSearch(query, config: config)
        }
    }

    private static func freeSearch(_ query: String, config: SideRayConfig, count: Int) async throws -> String {
        do {
            return try await exaSearch(query, count: count)
        } catch let e as WebError where e.isRateLimited && modelConfigured(config) {
            // The free quota is per exit IP — a shared proxy node can be out of it for everyone on it.
            return try await modelSearch(query, config: config)
        }
    }

    // MARK: MCP server's search tool

    @MainActor
    static func mcpSearch(_ query: String, server: String, tool: String, count: Int, hub: MCPHub) async throws -> String {
        guard let info = await hub.loadInfo(server: server, tool: tool) else {
            throw WebError(L10n.s("扩展服务 \(server) 里没有 \(tool)", "\(server) has no tool \(tool)"))
        }
        guard let args = MCPSearchArgs.make(schemaJSON: info.schemaJSON, query: query, count: count),
              let json = try? JSON.data(args) else {
            throw WebError(L10n.s("看不出 \(tool) 的搜索词该填哪个参数", "Can't tell which argument of \(tool) takes the query"))
        }
        let r = await hub.call(server: server, tool: tool, argumentsJSON: String(decoding: json, as: UTF8.self))
        if r.rateLimited { throw WebError(r.text, rateLimited: true) }
        if r.isError { throw WebError(String(r.text.prefix(300))) }
        return r.text
    }

    // MARK: Free (Exa)

    static func exaSearch(_ query: String, count: Int) async throws -> String {
        try await exaCall("web_search_exa", ["query": query, "numResults": min(max(count, 1), 10)])
    }

    static func exaFetch(_ url: String, maxChars: Int) async throws -> String {
        try await exaCall("web_fetch_exa", ["urls": [url], "maxCharacters": maxChars])
    }

    static func exaRequest(_ tool: String, _ args: [String: Any], key: String?) throws -> URLRequest {
        var comps = URLComponents(string: exaEndpoint)!
        // No `?tools=` filter: that variant shares a stricter free bucket with other clients.
        if let key { comps.queryItems = [URLQueryItem(name: "exaApiKey", value: key)] }
        var r = URLRequest(url: comps.url!, timeoutInterval: 45)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        r.httpBody = try JSON.data(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                    "params": ["name": tool, "arguments": args]])
        return r
    }

    private static func exaCall(_ tool: String, _ args: [String: Any]) async throws -> String {
        let key = KeyStore.apiKey(for: exaKeyName).flatMap { $0.isEmpty ? nil : $0 }
        let (data, resp) = try await URLSession.shared.data(for: exaRequest(tool, args, key: key))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if status == 429 { throw WebError.rateLimited }
        guard status == 200 else {
            throw WebError(L10n.s("搜索失败（HTTP \(status)）", "Search failed (HTTP \(status))") + ": "
                           + String(decoding: data.prefix(200), as: UTF8.self))
        }
        return try parseMCPToolResult(data)
    }

    /// The text of a JSON-RPC `tools/call` reply, sent as plain JSON or as SSE `data:` lines.
    static func parseMCPToolResult(_ body: Data) throws -> String {
        let s = String(decoding: body, as: UTF8.self)
        let candidates = s.contains("data:")
            ? s.components(separatedBy: "\n").filter { $0.hasPrefix("data:") }.map { String($0.dropFirst(5)) }
            : [s]
        for c in candidates {
            guard let obj = JSON.object(c.trimmingCharacters(in: .whitespaces)) as? [String: Any] else { continue }
            if let e = obj["error"] as? [String: Any] {
                throw WebError(e["message"] as? String ?? "MCP error")
            }
            guard let r = obj["result"] as? [String: Any] else { continue }
            // Exa answers a throttled call with 200 and a notice instead of results.
            if (r["_meta"] as? [String: Any])?["ai.exa/rateLimited"] as? Bool == true { throw WebError.rateLimited }
            let text = (r["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            if r["isError"] as? Bool == true { throw WebError(text.isEmpty ? "error" : String(text.prefix(300))) }
            return text
        }
        throw WebError(L10n.s("搜索服务的返回看不懂", "Unrecognized search response"))
    }

    // MARK: Web-capable model (OpenAI Responses + built-in web_search)

    static func modelRequest(_ query: String, config: SideRayConfig) throws -> URLRequest {
        guard let rc = config.roles.search, let pc = config.providers[rc.provider] else {
            throw LLMError.unknownProvider("roles.search")
        }
        var base = pc.baseURL ?? (pc.type == .openaiResponses ? "https://api.openai.com/v1" : "")
        guard !base.isEmpty else { throw WebError(L10n.s("联网模型的 Base URL 没有填", "Web model Base URL is not set")) }
        while base.hasSuffix("/") { base.removeLast() }
        if !base.hasSuffix("/responses") { base += "/responses" }
        guard let url = URL(string: base) else { throw WebError(L10n.s("联网模型的 Base URL 无效", "Invalid web model Base URL")) }
        let instructions = L10n.s(
            "上网搜索并回答。只写查到的事实，标出日期；每条要点后面附上来源网址。不要寒暄。",
            "Search the web and answer. Only facts you found, with dates; put the source URL after each point. No preamble.")
        var body: [String: Any] = ["model": rc.model, "instructions": instructions, "input": query,
                                   "tools": [["type": "web_search"]], "stream": false]
        if let e = rc.effort { body["reasoning"] = ["effort": e] }
        for (k, v) in rc.extraBody ?? [:] { body[k] = v.any }
        var r = URLRequest(url: url, timeoutInterval: 90)
        r.httpMethod = "POST"
        for (k, v) in pc.headers ?? [:] { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = KeyStore.apiKey(for: rc.provider) { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        r.httpBody = try JSON.data(body)
        return r
    }

    private static func modelSearch(_ query: String, config: SideRayConfig) async throws -> String {
        let (data, resp) = try await URLSession.shared.data(for: modelRequest(query, config: config))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            throw WebError(L10n.s("联网模型出错（HTTP \(status)）", "Web model failed (HTTP \(status))") + ": "
                                  + (ChatImages.errorMessage(data) ?? String(decoding: data.prefix(200), as: UTF8.self)))
        }
        let parsed = parseResponses(data)
        guard parsed.searched else {
            throw WebError(L10n.s("这个模型（或中转）没有真的去搜索：它不支持 Responses 的 web_search 工具",
                                         "This model (or relay) didn't actually search: no Responses web_search support"))
        }
        return parsed.text
    }

    /// Answer text + cited sources from a Responses API reply; `searched` = a `web_search_call` actually ran.
    static func parseResponses(_ data: Data) -> (text: String, searched: Bool) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ("", false) }
        let output = obj["output"] as? [[String: Any]] ?? []
        var text = "", sources: [(String, String)] = []
        for o in output where o["type"] as? String == "message" {
            for c in o["content"] as? [[String: Any]] ?? [] {
                text += c["text"] as? String ?? ""
                for a in c["annotations"] as? [[String: Any]] ?? [] where a["type"] as? String == "url_citation" {
                    if let u = a["url"] as? String, !sources.contains(where: { $0.1 == u }) {
                        sources.append((a["title"] as? String ?? u, u))
                    }
                }
            }
        }
        let searched = output.contains { $0["type"] as? String == "web_search_call" }
        if !sources.isEmpty {
            text += "\n\n" + L10n.s("来源：", "Sources:") + "\n" + sources.map { "- \($0.0) \($0.1)" }.joined(separator: "\n")
        }
        return (text, searched)
    }
}

/// Fills an arbitrary MCP search tool's arguments from its JSON schema: the query goes into the property
/// named like a query (or the only required string), the result count into a count-like integer property.
enum MCPSearchArgs {
    static let queryNames = ["query", "q", "search_query", "searchQuery", "keywords", "keyword", "search", "term", "text", "question"]
    static let countNames = ["numResults", "num_results", "count", "max_results", "maxResults", "limit", "top_k", "topK", "num"]

    static func make(schemaJSON: String, query: String, count: Int) -> [String: Any]? {
        guard let schema = JSON.object(schemaJSON) as? [String: Any] else { return nil }
        let props = schema["properties"] as? [String: Any] ?? [:]
        let required = schema["required"] as? [String] ?? []
        func type(_ k: String) -> String? { (props[k] as? [String: Any])?["type"] as? String }
        var args: [String: Any] = [:]
        if let k = queryNames.first(where: { props[$0] != nil && (type($0) ?? "string") == "string" }) {
            args[k] = query
        } else if props["queries"] != nil, type("queries") == "array" {
            args["queries"] = [query]
        } else {
            let strings = required.filter { type($0) == "string" }
            guard strings.count == 1 else { return nil }
            args[strings[0]] = query
        }
        if let k = countNames.first(where: { props[$0] != nil && ["integer", "number"].contains(type($0) ?? "") }) {
            var n = count
            if let max = (props[k] as? [String: Any])?["maximum"] as? Int { n = min(n, max) }
            args[k] = max(n, 1)
        }
        // Any other required argument we can't fill means this isn't a plain search tool.
        return required.allSatisfy { args[$0] != nil } ? args : nil
    }

    /// Named like a search tool and fillable with just a query.
    static func looksLikeSearch(_ t: MCPToolInfo) -> Bool {
        t.name.lowercased().contains("search") && make(schemaJSON: t.schemaJSON, query: "x", count: 5) != nil
    }
}

enum WebPage {
    static let maxDownloadBytes = 3_000_000

    /// True if an IPv4 address (network byte order) is loopback, private, link-local, CGNAT, multicast, or reserved.
    static func isPrivateIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let a = (ip >> 24) & 0xff
        let b = (ip >> 16) & 0xff
        return a == 0 || a == 10 || a == 127
            || (a == 100 && (64...127).contains(b))     // CGNAT / Tailscale 100.64.0.0/10
            || (a == 169 && b == 254)                    // link-local / cloud metadata
            || (a == 172 && (16...31).contains(b))       // RFC 1918
            || (a == 192 && b == 168)                    // RFC 1918
            || a >= 224                                  // multicast & reserved
    }

    /// True if an IPv6 address is loopback, unspecified, link-local, unique-local, multicast, or maps a private IPv4.
    static func isPrivateIPv6(_ addr: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return true }
        let allZero = bytes.allSatisfy { $0 == 0 }
        let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        if allZero || isLoopback { return true }
        // Link-local fe80::/10, unique-local fc00::/7, multicast ff00::/8
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
        if (bytes[0] & 0xfe) == 0xfc { return true }
        if bytes[0] == 0xff { return true }
        // IPv4-mapped ::ffff:a.b.c.d (or IPv4-compatible ::a.b.c.d) and NAT64 64:ff9b::/96
        let isMapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff
        let isCompat = bytes[0..<12].allSatisfy { $0 == 0 }
        let isNAT64 = bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b && bytes[4..<12].allSatisfy { $0 == 0 }
        if isMapped || isCompat || isNAT64 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPrivateIPv4(in_addr(s_addr: v4.bigEndian))
        }
        return false
    }

    /// http(s) only, and not this Mac or the local network (a page's text could try to point her there).
    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host?.lowercased(), !host.isEmpty else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty || host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") {
            return false
        }
        let unbracketed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // Check IPv6 literal via inet_pton (handles non-compressed ::0:1, ::ffff:127.0.0.1, fe90::, etc.).
        if unbracketed.contains(":") {
            var v6 = in6_addr()
            if inet_pton(AF_INET6, unbracketed, &v6) == 1 {
                return !isPrivateIPv6(v6)
            }
            return false
        }
        // Check all IPv4 literal notations accepted by Darwin (127.1, 2130706433, 0x7f000001, 0177.0.0.1).
        var v4 = in_addr()
        if inet_aton(unbracketed, &v4) == 1 {
            return !isPrivateIPv4(v4)
        }
        return true
    }

    /// Resolves `host` via DNS and rejects if any returned A/AAAA record points to a private/loopback/link-local address.
    static func ensurePublicDNS(_ url: URL) throws {
        guard isAllowed(url), var host = url.host?.lowercased(), !host.isEmpty else {
            throw WebError(L10n.s("只能读公开的 http(s) 网页", "Only public http(s) pages can be read"))
        }
        while host.hasSuffix(".") { host.removeLast() }
        let unbracketed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        let err = getaddrinfo(unbracketed, nil, &hints, &res)
        guard err == 0, let head = res else { return }    // let URLSession report DNS failure naturally
        defer { freeaddrinfo(head) }
        var cur: UnsafeMutablePointer<addrinfo>? = head
        while let node = cur {
            if let sa = node.pointee.ai_addr {
                if node.pointee.ai_family == AF_INET {
                    let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    if isPrivateIPv4(sin.sin_addr) {
                        throw WebError(L10n.s("目标域名解析到了本机或内网地址", "Target host resolves to a local/private address"))
                    }
                } else if node.pointee.ai_family == AF_INET6 {
                    let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    if isPrivateIPv6(sin6.sin6_addr) {
                        throw WebError(L10n.s("目标域名解析到了本机或内网地址", "Target host resolves to a local/private address"))
                    }
                }
            }
            cur = node.pointee.ai_next
        }
    }

    /// Validating redirect delegate: refuses any redirect hop to a local/private URL or DNS target before connecting.
    private final class PublicRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let nextURL = request.url, WebPage.isAllowed(nextURL) else {
                completionHandler(nil)
                return
            }
            do {
                try WebPage.ensurePublicDNS(nextURL)
                completionHandler(request)
            } catch {
                completionHandler(nil)
            }
        }
    }

    private static let publicSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        return URLSession(configuration: cfg, delegate: PublicRedirectDelegate(), delegateQueue: nil)
    }()

    /// Readable text of a page: fetched here first; Exa's reader when the site refuses or returns next to nothing.
    static func read(_ raw: String, maxChars: Int) async throws -> String {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespaces)), isAllowed(url) else {
            throw WebError(L10n.s("只能读公开的 http(s) 网页", "Only public http(s) pages can be read"))
        }
        try await Task.detached(priority: .utility) { try ensurePublicDNS(url) }.value
        var localError = ""
        do {
            let text = try await fetchLocally(url)
            if text.count >= 200 { return String(text.prefix(maxChars)) }
            localError = L10n.s("页面几乎没有文字", "page has almost no text")
        } catch {
            localError = "\(error)"
        }
        do {
            return String(try await WebSearch.exaFetch(url.absoluteString, maxChars: maxChars).prefix(maxChars))
        } catch {
            throw WebError(L10n.s("读不到这个网页（\(localError)；备用读取也失败：\(error)）",
                                         "Couldn't read the page (\(localError); fallback reader failed too: \(error))"))
        }
    }

    static func fetchLocally(_ url: URL) async throws -> String {
        try await Task.detached(priority: .utility) { try ensurePublicDNS(url) }.value
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/pdf,text/plain;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        req.setValue(L10n.s("zh-CN,zh;q=0.9,en;q=0.8", "en-US,en;q=0.9"), forHTTPHeaderField: "Accept-Language")
        let (bytes, resp) = try await publicSession.bytes(for: req)
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? -1
        if (300..<400).contains(status) {
            throw WebError(L10n.s("跳转到了受限地址", "redirected to a blocked address"))
        }
        guard (200..<300).contains(status) else { throw WebError("HTTP \(status)") }
        if let final = http?.url, !isAllowed(final) { throw WebError(L10n.s("跳转到了本地地址", "redirected to a local address")) }
        // Stream-read with a hard byte cap so giant payloads / PDFs cannot exhaust memory.
        var data = Data()
        data.reserveCapacity(min(Int(http?.expectedContentLength ?? 65536).clamped(to: 0...maxDownloadBytes), maxDownloadBytes))
        for try await byte in bytes {
            data.append(byte)
            if data.count >= maxDownloadBytes { break }
        }
        let type = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.contains("pdf") || data.starts(with: Array("%PDF".utf8)) {
            return PDFDocument(data: data)?.string ?? ""
        }
        let body = String(decoding: data, as: UTF8.self)
        if type.contains("html") || body.prefix(500).lowercased().contains("<html") || body.prefix(500).lowercased().contains("<!doctype") {
            return HTMLText.extract(body)
        }
        return body
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(range.upperBound, Swift.max(range.lowerBound, self)) }
}

/// Crude but dependency-free HTML → readable text: title, then the body without scripts, styles and chrome.
enum HTMLText {
    static func extract(_ html: String) -> String {
        var s = html
        let title = firstMatch(#"<title[^>]*>([\s\S]*?)</title>"#, in: s).map {
            decode(strip($0)).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for tag in ["script", "style", "noscript", "svg", "head", "nav", "footer", "form", "iframe", "template"] {
            s = s.replacingOccurrences(of: "<\(tag)\\b[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)
        // Block boundaries become line breaks; list items get a bullet.
        s = s.replacingOccurrences(of: "<li\\b[^>]*>", with: "\n- ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<(br|/p|/div|/h[1-6]|/tr|/li|/section|/article|/pre|/blockquote)\\b[^>]*>", with: "\n",
                                   options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<h([1-6])\\b[^>]*>", with: "\n## ", options: [.regularExpression, .caseInsensitive])
        s = decode(strip(s))
        let lines = s.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "[ \\t\\u00A0]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        for var l in lines {
            if ["##", "-", "#"].contains(l) { l = "" }   // headings / bullets whose text was all markup
            if l.isEmpty && (out.last?.isEmpty ?? true) { continue }
            out.append(l)
        }
        let body = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let title, !title.isEmpty, !body.hasPrefix(title) { return "# " + title + "\n\n" + body }
        return body
    }

    private static func strip(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }

    static func decode(_ s: String) -> String {
        var t = s
        for (k, v) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&mdash;": "—",
                       "&ndash;": "–", "&hellip;": "…", "&middot;": "·", "&copy;": "©"] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        // Numeric entities (&#20013; / &#x4E2D;).
        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = t as NSString
            var result = "", last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let hex = ns.substring(with: m.range(at: 1)) == "x"
                let num = UInt32(ns.substring(with: m.range(at: 2)), radix: hex ? 16 : 10)
                result += num.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ns.substring(with: m.range)
                last = m.range.location + m.range.length
            }
            result += ns.substring(from: last)
            t = result
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func firstMatch(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }
}

// MARK: - Tools

struct WebSearchTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "web_search",
            description: L10n.s(
                "上网搜索，返回网页标题、网址和正文摘录。用于最新消息、新闻、版本号、价格、文档、报错的解决办法，以及你不确定的事实。query 写成描述想找的网页的一句话。",
                "Search the web; returns page titles, URLs and excerpts. Use for recent news, versions, prices, docs, error fixes, or facts you're unsure of. Write query as one sentence describing the page you want."
            ),
            schemaJSON: Schema.object(#""query":{"type":"string"},"count":{"type":"integer","description":"results, 1-10 (default 5)"}"#,
                                      required: ["query"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        (.safe, L10n.s("搜索：", "Searching: ") + String((input.str("query") ?? "").prefix(40)))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let q = input.str("query"), !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .error(L10n.s("缺少 query", "Missing query"))
        }
        do {
            let text = try await WebSearch.search(q, config: context.appConfig, count: input.num("count").map { Int($0) },
                                                  mcp: context.mcp)
            return .init(content: ProcessRunner.clip(text, max: context.config.maxOutputChars))
        } catch {
            return .error("\(error)")
        }
    }
}

struct FetchPageTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "fetch_page",
            description: L10n.s(
                "读取一个公开网页（或 PDF）的正文。用户给了链接、或者搜索结果的摘录不够时用。",
                "Read the text of a public web page (or PDF). Use when the user gives a link or search excerpts aren't enough."
            ),
            schemaJSON: Schema.object(#""url":{"type":"string"}"#, required: ["url"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        (.safe, L10n.s("读网页：", "Reading: ") + String((input.str("url") ?? "").prefix(60)))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let u = input.str("url"), !u.isEmpty else { return .error(L10n.s("缺少 url", "Missing url")) }
        do {
            return .init(content: try await WebPage.read(u, maxChars: context.config.maxOutputChars))
        } catch {
            return .error("\(error)")
        }
    }
}
