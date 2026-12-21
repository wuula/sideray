import Foundation
import Testing
@testable import SideRay

@Suite struct WebSearchTests {
    @Test func freeByDefaultModelOnlyWhenSwitchedOn() throws {
        var cfg = try ConfigCodec.decode(Data("{}".utf8))
        #expect(cfg.web.enabled)
        #expect(WebSearch.source(cfg) == .free)
        #expect(!WebSearch.modelConfigured(cfg))

        cfg.providers["search"] = ProviderConfig(type: .openaiChat, baseURL: "http://relay/v1")
        cfg.roles.search = RoleConfig(provider: "search", model: "gpt-x", enabled: false)
        #expect(WebSearch.source(cfg) == .free)          // filled in but off = backup only
        #expect(WebSearch.modelConfigured(cfg))
        cfg.roles.search?.enabled = true
        #expect(WebSearch.source(cfg) == .model(provider: "search", model: "gpt-x"))
        cfg.roles.search?.model = ""
        #expect(WebSearch.source(cfg) == .free)          // incomplete → free
    }

    @Test func mcpSearchToolWinsWhenItsServerIsOn() throws {
        var cfg = try ConfigCodec.decode(Data(#"{"web": {"searchTool": "tav/tavily-search"}}"#.utf8))
        #expect(cfg.web.searchTool == "tav/tavily-search")
        #expect(WebSearch.source(cfg) == .free)                 // no such server → built-in
        cfg.mcpServers["tav"] = MCPServerConfig(url: "https://example.com/mcp")
        #expect(WebSearch.source(cfg) == .mcp(server: "tav", tool: "tavily-search"))
        cfg.mcpServers["tav"]?.disabled = true
        #expect(WebSearch.source(cfg) == .free)
        #expect(WebSearch.splitTool("a/b/c")! == ("a", "b/c"))
        #expect(WebSearch.splitTool("a/") == nil && WebSearch.splitTool("ab") == nil)
    }

    @Test func mcpSearchArgsFromSchema() {
        let exa = #"{"type":"object","properties":{"query":{"type":"string"},"numResults":{"type":"number"},"objective":{"type":"string"}},"required":["query"]}"#
        let a = MCPSearchArgs.make(schemaJSON: exa, query: "swift", count: 5)!
        #expect(a["query"] as? String == "swift" && a["numResults"] as? Int == 5 && a["objective"] == nil)

        let brave = #"{"type":"object","properties":{"q":{"type":"string"},"count":{"type":"integer","maximum":3}}}"#
        let b = MCPSearchArgs.make(schemaJSON: brave, query: "x", count: 5)!
        #expect(b["q"] as? String == "x" && b["count"] as? Int == 3)

        let batch = #"{"type":"object","properties":{"queries":{"type":"array"}},"required":["queries"]}"#
        #expect(MCPSearchArgs.make(schemaJSON: batch, query: "x", count: 5)?["queries"] as? [String] == ["x"])

        let odd = #"{"type":"object","properties":{"topicText":{"type":"string"}},"required":["topicText"]}"#
        #expect(MCPSearchArgs.make(schemaJSON: odd, query: "x", count: 5)?["topicText"] as? String == "x")

        let needsMore = #"{"type":"object","properties":{"query":{"type":"string"},"repo":{"type":"string"}},"required":["query","repo"]}"#
        #expect(MCPSearchArgs.make(schemaJSON: needsMore, query: "x", count: 5) == nil)

        let info = { (n: String, schema: String) in MCPToolInfo(name: n, description: "", schemaJSON: schema, readOnly: true, destructive: false) }
        #expect(MCPSearchArgs.looksLikeSearch(info("web_search_exa", exa)))
        #expect(!MCPSearchArgs.looksLikeSearch(info("web_fetch_exa", exa)))
        #expect(!MCPSearchArgs.looksLikeSearch(info("search_code", needsMore)))
    }

    @Test func decodesWebAndSearchRole() throws {
        let json = #"{"web": {"enabled": false}, "roles": {"search": {"provider": "p", "model": "m"}}}"#
        let cfg = try ConfigCodec.decode(Data(json.utf8))
        #expect(cfg.web.enabled == false)
        #expect(cfg.web.maxResults == 5)
        #expect(cfg.roles.search?.model == "m")
    }

    @Test func exaRequestHasNoToolFilterAndOptionalKey() throws {
        let plain = try WebSearch.exaRequest("web_search_exa", ["query": "x"], key: nil)
        #expect(plain.url?.absoluteString == "https://mcp.exa.ai/mcp")
        #expect(plain.value(forHTTPHeaderField: "Accept")?.contains("text/event-stream") == true)
        let keyed = try WebSearch.exaRequest("web_search_exa", ["query": "x"], key: "k1")
        #expect(keyed.url?.absoluteString == "https://mcp.exa.ai/mcp?exaApiKey=k1")
    }

    @Test func parsesMCPToolResults() throws {
        let sse = "event: message\ndata: {\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"Title: A\\nURL: https://a\"}]},\"jsonrpc\":\"2.0\",\"id\":1}\n\n"
        #expect(try WebSearch.parseMCPToolResult(Data(sse.utf8)) == "Title: A\nURL: https://a")
        let json = #"{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"ok"}]}}"#
        #expect(try WebSearch.parseMCPToolResult(Data(json.utf8)) == "ok")

        let limited = "data: {\"result\":{\"_meta\":{\"ai.exa/rateLimited\":true},\"content\":[{\"type\":\"text\",\"text\":\"You've hit the limit\"}]}}\n"
        do {
            _ = try WebSearch.parseMCPToolResult(Data(limited.utf8))
            Issue.record("rate-limit notice must not come back as results")
        } catch let e as WebError {
            #expect(e.isRateLimited)
        }
        #expect(throws: WebError.self) {
            try WebSearch.parseMCPToolResult(Data(#"{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"nope"}}"#.utf8))
        }
    }

    @Test func parsesResponsesWithCitations() {
        let body = #"""
        {"output":[{"type":"web_search_call","status":"completed"},
          {"type":"message","content":[{"type":"output_text","text":"Swift 6.4 shipped in September.",
            "annotations":[{"type":"url_citation","url":"https://swift.org/blog","title":"Swift Blog"},
                           {"type":"url_citation","url":"https://swift.org/blog","title":"dup"}]}]}]}
        """#
        let r = L10n.withLanguage(.en) { WebSearch.parseResponses(Data(body.utf8)) }
        #expect(r.searched)
        #expect(r.text == "Swift 6.4 shipped in September.\n\nSources:\n- Swift Blog https://swift.org/blog")
        let noSearch = #"{"output":[{"type":"message","content":[{"type":"output_text","text":"I can't browse."}]}]}"#
        #expect(!WebSearch.parseResponses(Data(noSearch.utf8)).searched)
    }

    @Test func modelRequestTargetsResponsesEndpoint() throws {
        var cfg = SideRayConfig.default
        cfg.providers["search"] = ProviderConfig(type: .openaiChat, baseURL: "http://relay:8317/v1/")
        cfg.roles.search = RoleConfig(provider: "search", model: "gpt-x")
        let r = try WebSearch.modelRequest("q", config: cfg)
        #expect(r.url?.absoluteString == "http://relay:8317/v1/responses")
        let body = try #require(JSON.object(String(decoding: r.httpBody ?? Data(), as: UTF8.self)) as? [String: Any])
        #expect(body["model"] as? String == "gpt-x")
        #expect((body["tools"] as? [[String: Any]])?.first?["type"] as? String == "web_search")

        cfg.providers["search"]?.baseURL = "https://gw.example.com/v1/responses"
        #expect(try WebSearch.modelRequest("q", config: cfg).url?.absoluteString == "https://gw.example.com/v1/responses")
    }
}

@Suite struct WebPageTests {
    @Test func onlyPublicHTTP() {
        for ok in ["https://example.com/a", "http://news.ycombinator.com", "https://fdroid.org", "https://172.32.0.1/"] {
            #expect(WebPage.isAllowed(URL(string: ok)!), "\(ok)")
        }
        for bad in ["file:///etc/passwd", "ftp://example.com", "http://localhost:3000", "http://localhost./",
                    "http://127.0.0.1/", "http://127.1/", "http://2130706433/", "http://0x7f000001/", "http://0177.0.0.1/",
                    "http://10.0.0.5", "http://100.64.0.1/", "http://192.168.1.1", "http://172.16.0.1",
                    "http://169.254.169.254/latest", "http://printer.local",
                    "http://[::1]:8080/", "http://[0:0:0:0:0:0:0:1]/", "http://[fd00::1]/", "http://[fe90::1]/",
                    "http://[::ffff:127.0.0.1]/", "http://[::ffff:169.254.169.254]/"] {
            #expect(!WebPage.isAllowed(URL(string: bad)!), "\(bad)")
        }
    }

    @Test func htmlToText() {
        let html = """
        <!doctype html><html><head><title> Hello &amp; World </title><style>.a{}</style></head>
        <body><nav>menu</nav><script>var x = 1;</script><h1>Big</h1><p>One&nbsp;two &#20013;&#x6587;</p>
        <ul><li>first</li><li><a href="#">second</a></li></ul><h2><img src=x></h2><footer>foot</footer></body></html>
        """
        let t = HTMLText.extract(html)
        #expect(t.hasPrefix("# Hello & World\n\n"))
        #expect(t.contains("## Big"))
        #expect(t.contains("One two 中文"))
        #expect(t.contains("- first") && t.contains("- second"))
        #expect(!t.contains("menu") && !t.contains("var x") && !t.contains("foot") && !t.contains(".a{}"))
        #expect(!t.components(separatedBy: "\n").contains("##"))
    }
}

@Suite @MainActor struct WebToolOfferTests {
    @Test func webToolsAreOfferedOnTheirOwnSwitch() {
        let r = ToolRegistry()
        #expect(r.specs(actions: false, web: true).map(\.name) == ["web_search", "fetch_page"])
        #expect(!r.specs(actions: true, web: false).map(\.name).contains("web_search"))
        #expect(r.specs(actions: true, web: true).map(\.name).suffix(2) == ["web_search", "fetch_page"])
        #expect(r.specs(actions: false, web: false).isEmpty)
        #expect(r.tool(named: "mcp_find") != nil && r.tool(named: "mcp_call") != nil)
        #expect(ToolRegistry.guidance(actions: false, web: false).isEmpty)
        #expect(ToolRegistry.guidance(actions: false, web: true) == ToolRegistry.webGuidance)
        #expect(r.tool(named: "fetch_page") != nil)
        #expect(WebSearchTool().assess(["query": "x"]).risk == .safe)
        #expect(FetchPageTool().assess(["url": "https://a"]).risk == .safe)
    }
}

@Suite struct MCPImportTests {
    @Test func claudeDesktopJSON() throws {
        let json = """
        {"mcpServers": {
          "filesystem": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"]},
          "Exa Search": {"type": "http", "url": "https://mcp.exa.ai/mcp", "headers": {"X": "1"}},
          "gemini-style": {"httpUrl": "https://x.example.com/mcp", "trust": "readonly"}
        }}
        """
        let s = try MCPImport.parse(json)
        #expect(s["filesystem"]?.command == "npx")
        #expect(s["filesystem"]?.args == ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"])
        #expect(s["exasearch"]?.url == "https://mcp.exa.ai/mcp")
        #expect(s["exasearch"]?.headers == ["X": "1"])
        #expect(s["gemini-style"]?.url == "https://x.example.com/mcp")
        #expect(s["gemini-style"]?.trust == .readonly)
    }

    @Test func singleServerURLAndCommandLine() throws {
        #expect(try MCPImport.parse(#"{"url": "https://mcp.exa.ai/mcp"}"#).keys.sorted() == ["exa"])
        #expect(try MCPImport.parse(#"{"command": "uvx", "args": ["mcp-server-git"]}"#, name: "My Git").keys.sorted() == ["mygit"])
        #expect(try MCPImport.parse("https://mcp.exa.ai/mcp")["exa"]?.url == "https://mcp.exa.ai/mcp")
        let cmd = try MCPImport.parse("npx -y @modelcontextprotocol/server-filesystem ~/Documents")
        #expect(cmd.keys.sorted() == ["filesystem"])
        #expect(cmd["filesystem"]?.args == ["-y", "@modelcontextprotocol/server-filesystem", "~/Documents"])
        #expect(try MCPImport.parse("uvx mcp-server-fetch").keys.sorted() == ["fetch"])
        #expect(try MCPImport.parse(#"{"github": {"command": "docker", "args": ["run", "ghcr.io/github/github-mcp-server"]}}"#)
            .keys.sorted() == ["github"])
    }

    @Test func rejectsJunk() {
        #expect(throws: MCPImport.Failure.self) { try MCPImport.parse("  ") }
        #expect(throws: MCPImport.Failure.self) { try MCPImport.parse("{not json") }
        #expect(throws: MCPImport.Failure.self) { try MCPImport.parse(#"{"mcpServers": {"x": {"args": ["a"]}}}"#) }
        #expect(throws: MCPImport.Failure.self) { try MCPImport.parse(#"{"foo": 1}"#) }
    }
}
