import Foundation

// With many MCP tools, describing each one in every request costs tokens and latency on every question.
// Past `ToolRegistry.mcpDirectLimit` the model gets these two instead: find a tool by keywords, then call it.

struct MCPFindTool: Tool {
    var servers: [String] = []

    var spec: ToolSpec {
        let list = servers.isEmpty ? "" : L10n.s("（已接入：", " (connected: ") + servers.joined(separator: ", ") + L10n.s("）", ")")
        return ToolSpec(
            name: "mcp_find",
            description: L10n.s(
                "按关键词查找扩展工具（MCP）\(list)，返回工具名、用途和参数格式；找到后用 mcp_call 调用。",
                "Find extension (MCP) tools by keywords\(list); returns names, purpose and argument schema. Then call one with mcp_call."),
            schemaJSON: Schema.object(#""query":{"type":"string","description":"keywords, e.g. \"github issue\" or \"calendar\""}"#,
                                      required: ["query"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        (.safe, L10n.s("找扩展工具：", "Finding tools: ") + String((input.str("query") ?? "").prefix(40)))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        let hits = Self.rank(input.str("query") ?? "", in: context.mcpTools.map { ($0.spec.name, $0.spec.description) })
        let byName = Dictionary(context.mcpTools.map { ($0.spec.name, $0) }, uniquingKeysWith: { a, _ in a })
        guard !hits.isEmpty else {
            let names = context.mcpTools.map(\.spec.name).joined(separator: ", ")
            return .init(content: L10n.s("没有匹配的工具。全部工具：", "No matching tool. All tools: ") + String(names.prefix(3000)))
        }
        let text = hits.compactMap { byName[$0] }.map { t in
            "\(t.spec.name)\n  " + String(t.spec.description.prefix(400)) + "\n  " + L10n.s("参数：", "arguments: ")
                + String(t.spec.schemaJSON.prefix(800))
        }.joined(separator: "\n\n")
        return .init(content: text)
    }

    /// Pure: up to `limit` tool names, best keyword match first (name hits count double).
    nonisolated static func rank(_ query: String, in tools: [(name: String, description: String)], limit: Int = 6) -> [String] {
        let q = query.lowercased()
        var terms = q.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
        if terms.isEmpty && !q.trimmingCharacters(in: .whitespaces).isEmpty { terms = [q] }
        let scored = tools.map { t -> (String, Int) in
            let name = t.name.lowercased(), desc = t.description.lowercased()
            let s = terms.reduce(0) { $0 + (name.contains($1) ? 2 : 0) + (desc.contains($1) ? 1 : 0) }
            return (t.name, s)
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
}

struct MCPCallTool: Tool {
    weak var hub: MCPHub?

    var spec: ToolSpec {
        ToolSpec(
            name: "mcp_call",
            description: L10n.s("调用 mcp_find 找到的扩展工具。name 用 mcp_find 返回的工具名，arguments 按它的参数格式填。",
                                "Call an extension tool found with mcp_find: name as returned by mcp_find, arguments per its schema."),
            schemaJSON: Schema.object(#""name":{"type":"string"},"arguments":{"type":"object"},"# + Schema.riskProperty,
                                      required: ["name", "arguments"]))
    }

    private func target(_ input: [String: Any]) -> MCPTool? {
        guard let n = input.str("name") else { return nil }
        return hub?.tools.first { $0.spec.name == n }
    }

    /// Arguments as an object, or as JSON text (some models stringify nested objects).
    nonisolated static func arguments(_ input: [String: Any]) -> [String: Any] {
        if let o = input["arguments"] as? [String: Any] { return o }
        if let s = input["arguments"] as? String, let o = JSON.object(s) as? [String: Any] { return o }
        return [:]
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        guard let t = target(input) else { return (.high, L10n.s("未知扩展工具：", "Unknown tool: ") + (input.str("name") ?? "")) }
        return t.assess(Self.arguments(input))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let n = input.str("name"), let t = context.mcpTools.first(where: { $0.spec.name == n }) else {
            return .error(L10n.s("没有这个扩展工具（或现在不能用）：\(input.str("name") ?? "")；先用 mcp_find 查",
                                 "No such extension tool (or not available now): \(input.str("name") ?? ""); use mcp_find first"))
        }
        return await t.run(Self.arguments(input), context: context)
    }
}

/// One-click servers in settings → Add: free, no key, no install, read-only.
struct MCPPreset: Identifiable {
    let name: String
    let url: String
    let title: String
    let subtitle: String
    var id: String { name }

    var config: MCPServerConfig {
        var c = MCPServerConfig(url: url)
        c.trust = .readonly
        c.assumeReadOnly = true
        return c
    }

    static var all: [MCPPreset] {
        [
            MCPPreset(name: "context7", url: "https://mcp.context7.com/mcp",
                      title: L10n.s("Context7 · 编程文档", "Context7 · Library docs"),
                      subtitle: L10n.s("查各种库和框架的最新文档、示例代码", "Current docs and examples for libraries and frameworks")),
            MCPPreset(name: "deepwiki", url: "https://mcp.deepwiki.com/mcp",
                      title: L10n.s("DeepWiki · GitHub 仓库问答", "DeepWiki · GitHub repo Q&A"),
                      subtitle: L10n.s("问任意公开仓库怎么用、代码在哪", "Ask how any public repo works and where things are")),
        ]
    }
}
