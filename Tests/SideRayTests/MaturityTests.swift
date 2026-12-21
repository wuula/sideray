import AppKit
import Foundation
import Testing
@testable import SideRay

@Suite struct UsageTrackerTests {
    @Test func recordsPersistsAndCapsBudget() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let tracker = UsageTracker(url: tmp)
        tracker.record(kind: .watcher, usage: LLMUsage(inputTokens: 1200, outputTokens: 80, cacheReadTokens: 400, reasoningTokens: 0))
        tracker.record(kind: .chat, usage: LLMUsage(inputTokens: 3000, outputTokens: 500, cacheReadTokens: 1000, reasoningTokens: 200))

        let d = tracker.today()
        #expect(d.calls == 2)
        #expect(d.watcherCalls == 1)
        #expect(d.chatCalls == 1)
        #expect(d.inputTokens == 4200)
        #expect(d.outputTokens == 580)
        #expect(d.totalTokens == 4780)
        #expect(d.cacheReadTokens == 1400)
        #expect(d.reasoningTokens == 200)

        #expect(tracker.budgetBlock(maxDailyCalls: 1, maxDailyTokens: 0) != nil)
        #expect(tracker.budgetBlock(maxDailyCalls: 0, maxDailyTokens: 4000) != nil)
        #expect(tracker.budgetBlock(maxDailyCalls: 10, maxDailyTokens: 100_000) == nil)
        #expect(tracker.budgetBlock(maxDailyCalls: 0, maxDailyTokens: 0) == nil)

        tracker.resetToday()
        #expect(tracker.today().calls == 0)
        #expect(tracker.budgetBlock(maxDailyCalls: 1, maxDailyTokens: 100) == nil)

        // Hedged secondary racer records tokens without double-counting calls.
        tracker.record(kind: .watcher, usage: LLMUsage(inputTokens: 1000, outputTokens: 50), countCall: true)
        tracker.record(kind: .watcher, usage: LLMUsage(inputTokens: 1000, outputTokens: 0), countCall: false)
        let hedged = tracker.today()
        #expect(hedged.calls == 1)
        #expect(hedged.watcherCalls == 1)
        #expect(hedged.inputTokens == 2000)
        #expect(hedged.outputTokens == 50)
    }

    @Test func tokenFormatting() {
        #expect(UsageTracker.formatTokens(420) == "420")
        #expect(UsageTracker.formatTokens(12_500) == "12.5K")
        #expect(UsageTracker.formatTokens(1_500_000) == "1.50M")
    }

    @Test func watcherConfigCapsDefaultAndRoundTrip() throws {
        let def = try ConfigCodec.decode(Data("{}".utf8))
        #expect(def.watcher.maxDailyCalls == 0)
        #expect(def.watcher.maxDailyTokens == 0)

        var custom = def
        custom.watcher.maxDailyCalls = 150
        custom.watcher.maxDailyTokens = 500_000
        let encoded = try ConfigCodec.encode(custom)
        let decoded = try ConfigCodec.decode(encoded)
        #expect(decoded.watcher.maxDailyCalls == 150)
        #expect(decoded.watcher.maxDailyTokens == 500_000)
    }
}

@Suite struct MetricsRotationTests {
    @Test func rotatesOnlyWhenOverThreshold() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("metrics-rot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("metrics.jsonl")
        let backup = dir.appendingPathComponent("metrics.1.jsonl")
        try Data(repeating: 0x61, count: 50).write(to: file)
        #expect(!Metrics.rotateIfNeeded(at: file, maxBytes: 100))
        #expect(!FileManager.default.fileExists(atPath: backup.path))

        try Data(repeating: 0x62, count: 120).write(to: file)
        #expect(Metrics.rotateIfNeeded(at: file, maxBytes: 100))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: backup.path))
    }
}

@Suite struct ProviderPresetAndCatalogTests {
    @Test func matchesKnownPresets() {
        #expect(ProviderPreset.matching(baseURL: "https://api.deepseek.com/v1", type: .openaiChat)?.id == "deepseek")
        #expect(ProviderPreset.matching(baseURL: "https://api.anthropic.com", type: .anthropic)?.id == "anthropic")
        #expect(ProviderPreset.matching(baseURL: "http://localhost:11434/v1", type: .openaiChat)?.id == "ollama")
        #expect(ProviderPreset.matching(baseURL: "https://custom.relay.example/v1", type: .openaiChat) == nil)
    }

    @Test func parsesOpenAIAndGeminiModelLists() {
        let openai = Data(#"{"data":[{"id":"gpt-4o"},{"id":"gpt-4o-mini"}]}"#.utf8)
        #expect(ModelCatalog.parseModels(data: openai, type: .openaiChat) == ["gpt-4o", "gpt-4o-mini"])

        let gemini = Data(#"{"models":[{"name":"models/gemini-2.5-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]}]}"#.utf8)
        #expect(ModelCatalog.parseModels(data: gemini, type: .gemini) == ["gemini-2.5-flash"])
    }
}

@Suite struct MarkdownParserTests {
    @Test func splitsTextAndFencedCodeBlocks() {
        let input = """
        试试这样改：
        ```swift
        let x = 1
        print(x)
        ```
        然后再跑一次测试。
        """
        let blocks = MarkdownParser.blocks(input)
        #expect(blocks.count == 3)
        #expect(blocks[0] == .text("试试这样改："))
        #expect(blocks[1] == .code(language: "swift", code: "let x = 1\nprint(x)"))
        #expect(blocks[2] == .text("然后再跑一次测试。"))
    }

    @Test func handlesUnclosedStreamingFence() {
        let blocks = MarkdownParser.blocks("代码：\n```python\nprint(1)")
        #expect(blocks == [.text("代码："), .code(language: "python", code: "print(1)")])
    }

    @Test func attributedExtractsCopyableCodeAndInlineStyles() {
        var store: [String] = []
        let bodyFont = NSFont.systemFont(ofSize: 14)
        let attr = MarkdownParser.attributed(
            "用 **粗体** 和 `ls -la`：\n```sh\necho hi\n```",
            bodyFont: bodyFont,
            baseAttrs: [.font: bodyFont],
            copyScheme: "sideray-copy",
            codeStore: &store
        )
        #expect(store == ["echo hi"])
        #expect(attr.string.contains("粗体"))
        #expect(attr.string.contains("ls -la"))
        #expect(!attr.string.contains("**"))
    }
}

@Suite struct UpdateCheckerTests {
    @Test func semverComparison() {
        #expect(UpdateChecker.isNewer("v0.2.1", than: "0.2.0"))
        #expect(UpdateChecker.isNewer("0.10.0", than: "0.2.9"))
        #expect(UpdateChecker.isNewer("1.0.0", than: "0.9.9"))
        #expect(!UpdateChecker.isNewer("v0.2.0", than: "0.2.0"))
        #expect(!UpdateChecker.isNewer("0.1.9", than: "0.2.0"))
        #expect(UpdateChecker.isNewer("v0.3.0-beta.1", than: "0.2.0"))
    }

    @Test func parsesGitHubRelease() throws {
        let json = Data(#"{"tag_name":"v0.3.0","html_url":"https://github.com/wuula/sideray/releases/tag/v0.3.0","body":"New stuff"}"#.utf8)
        let info = try #require(UpdateChecker.parseRelease(json))
        #expect(info.version == "0.3.0")
        #expect(info.url.absoluteString == "https://github.com/wuula/sideray/releases/tag/v0.3.0")
    }
}

@Suite struct DiagnosticsTests {
    @Test func redactsSecretsFromConfigAndMetrics() throws {
        var cfg = SideRayConfig.default
        cfg.providers["secret_p"] = ProviderConfig(
            type: .openaiChat,
            baseURL: "https://user:pass@relay.example/v1?api_key=supersecret123",
            headers: ["Authorization": "Bearer sk-real-secret-token-999999"]
        )
        cfg.mcpServers["my_mcp"] = MCPServerConfig(
            command: "npx", args: ["-y", "foo", "--api-key", "mcp-arg-secret-1", "--token=mcp-arg-secret-2", "https://u:p@secret.example/mcp?k=1"],
            env: ["GITHUB_TOKEN": "ghp_verysecret12345"],
            headers: ["X-API-Key": "secret-mcp-header"]
        )

        let metricsFile = FileManager.default.temporaryDirectory.appendingPathComponent("diag-metrics-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: metricsFile) }
        let sampleMetrics = """
        {"event":"llm_error","error":"Authorization: Bearer sk-leaked-1234567890"}
        {"event":"radar","title":"Private Bank Balance - Chrome","old":0,"new":10}
        {"event":"leisure_learn","key":"site:mybank.example","leisure":false,"sensitive":true}
        """ + "\n"
        try Data(sampleMetrics.utf8).write(to: metricsFile)

        let report = Diagnostics.buildReport(
            config: cfg,
            observations: [],
            mcpStatus: ["my_mcp": "failed: Bearer sk-status-leak-999999"],
            permissions: [.screenRecording: true],
            usageToday: .init(calls: 5, watcherCalls: 3, chatCalls: 2, inputTokens: 1000, outputTokens: 200),
            usageWeek: .init(),
            metricsURL: metricsFile
        )

        #expect(!report.contains("supersecret123"))
        #expect(!report.contains("user:pass"))
        #expect(!report.contains("sk-real-secret-token-999999"))
        #expect(!report.contains("ghp_verysecret12345"))
        #expect(!report.contains("secret-mcp-header"))
        #expect(!report.contains("sk-leaked-1234567890"))
        #expect(!report.contains("mcp-arg-secret-1"))
        #expect(!report.contains("mcp-arg-secret-2"))
        #expect(!report.contains("sk-status-leak-999999"))
        #expect(!report.contains("Private Bank Balance"))
        #expect(!report.contains("mybank.example"))
        #expect(report.contains("<redacted>"))
        #expect(report.contains("relay.example/v1"))
    }

    @Test @MainActor func onboardingCustomPresetSetsOpenAIChatAndShowsAPIKey() {
        let m = PermissionsModel()
        m.applyPreset("anthropic")
        #expect(m.providerType == .anthropic)
        m.applyPreset("custom")
        #expect(m.providerType == .openaiChat)
        #expect(m.needsAPIKey)
        m.baseURL = "http://localhost:11434/v1"
        #expect(!m.needsAPIKey)
        m.baseURL = "https://relay.example.com/v1"
        #expect(m.needsAPIKey)
    }

    @Test func geminiPreservesDuplicateParallelToolCallsAndReasoningTokens() throws {
        let opaque = #"{"functionCall":{"name":"read_file","args":{"path":"a.txt"}},"thoughtSignature":"sig1"}"#
        let msg = LLMMessage(role: .assistant, content: [
            .opaque(provider: "gemini", json: opaque),
            .toolUse(id: "c1", name: "read_file", inputJSON: #"{"path":"a.txt"}"#),
            .toolUse(id: "c2", name: "read_file", inputJSON: #"{"path":"b.txt"}"#),
        ])
        let body = GeminiProvider.body(LLMRequest(model: "gemini-3-flash", system: "", messages: [msg]))
        let contents = try #require(body["contents"] as? [[String: Any]])
        let parts = try #require(contents.first?["parts"] as? [[String: Any]])
        let fcParts = parts.filter { $0["functionCall"] != nil }
        #expect(fcParts.count == 2)

        var dec = GeminiDecoder()
        _ = try dec.consume(event: nil, data: #"{"usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":20,"thoughtsTokenCount":45}}"#)
        let fin = dec.finish()
        if case .done(let u, _) = fin.first {
            #expect(u.inputTokens == 100 && u.outputTokens == 65 && u.reasoningTokens == 45)
        } else {
            Issue.record("expected .done")
        }
    }
}
