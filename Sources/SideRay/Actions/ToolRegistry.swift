import AppKit

struct ToolResult: Sendable, Equatable {
    var content: String
    var isError = false
    static func error(_ s: String) -> ToolResult { .init(content: s, isError: true) }
}

/// Per-conversation state tools may need.
@MainActor
final class ToolContext {
    var config: ActionsConfig
    /// The whole config (web search reads its source and keys from it).
    var appConfig: SideRayConfig = .default
    /// App the user was looking at (target for keyboard / AX / click tools).
    var targetPID: pid_t?
    var targetBundleID: String?
    /// Apps that may be watched but not operated (resolved from `config.observeOnlyApps`).
    var observeOnly: [ObserveOnly.Protected]
    /// Geometry of the last screenshot sent to the model (for pointer_click coordinate mapping).
    var lastImage: (size: CGSize, displayFrame: CGRect)?
    /// MCP tools this turn may use (what `mcp_find` / `mcp_call` can reach).
    var mcpTools: [MCPTool] = []
    /// For an MCP search source behind `web_search`.
    weak var mcp: MCPHub?
    /// Called before synthetic input so keystrokes land in the target app, not in SideRay's panel.
    var prepareForInput: () async -> Void = {}
    var finishInput: () -> Void = {}

    init(config: ActionsConfig) {
        self.config = config
        observeOnly = ObserveOnly.resolve(config.observeOnlyApps)
    }
}

@MainActor
protocol Tool {
    var spec: ToolSpec { get }
    /// Rule-based risk + a short human summary of what this call will do.
    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String)
    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult
}

/// Built-in tools in a fixed order (stable prompt-cache prefix), plus MCP tools sorted by name.
@MainActor
final class ToolRegistry {
    private(set) var builtins: [any Tool]
    weak var mcp: MCPHub?

    init(builtins: [any Tool] = ToolRegistry.defaultTools()) { self.builtins = builtins }

    static func defaultTools() -> [any Tool] {
        [ShellTool(), AppleScriptTool(), OpenTool(), KeyboardShortcutTool(), TypeTextTool(),
         AXPressTool(), AXSetValueTool(), PointerClickTool(), CopyToClipboardTool(), RememberTool()]
    }

    /// Read-only web tools, offered on their own switch (`web.enabled`), independent of `actions.enabled`.
    let webTools: [any Tool] = [WebSearchTool(), FetchPageTool()]

    /// More MCP tools than this and they're reached through `mcp_find` + `mcp_call` instead of each
    /// being described in every request.
    static let mcpDirectLimit = 15

    var metaTools: [any Tool] { [MCPFindTool(servers: Set((mcp?.tools ?? []).map(\.server)).sorted()), MCPCallTool(hub: mcp)] }
    var allTools: [any Tool] { builtins + webTools + (mcp?.tools ?? []) + metaTools }

    /// MCP tools a conversation may use: all of them with actions on; otherwise only those that run
    /// without asking (read-only), so lookups like docs search work even with actions off.
    func offeredMCP(actions: Bool) -> [MCPTool] {
        let all = mcp?.tools ?? []
        return actions ? all : all.filter(\.isSafe)
    }

    /// What a conversation offers: actions, web, MCP — in a fixed order (stable prompt-cache prefix).
    func specs(actions: Bool = true, web: Bool = true) -> [ToolSpec] {
        let mcpTools = offeredMCP(actions: actions)
        let mcpPart: [any Tool] = mcpTools.count > Self.mcpDirectLimit ? metaTools : mcpTools
        return ((actions ? builtins : []) + (web ? webTools : []) + mcpPart).map(\.spec)
    }
    func tool(named name: String) -> (any Tool)? { allTools.first { $0.spec.name == name } }

    /// System-prompt guidance for the tools on offer.
    static func guidance(actions: Bool, web: Bool) -> String {
        (actions ? guidance : "") + (web ? webGuidance : "")
    }

    static var webGuidance: String {
        L10n.s("""

        你可以上网（web_search 搜索、fetch_page 读网页）。规则：
        - 问题涉及最新的事（新闻、今天、最近、版本、价格、天气）、具体的网页或文档、报错的解决办法，或者你不确定的事实时，先搜再答；常识和屏幕上已经有答案的问题不要搜。
        - 搜索结果的摘录不够时，用 fetch_page 读最相关的一两个网页；不要一个个全读。
        - 回答只说查到的结论，标明日期；来源网址放在详情里，最多两个。查不到就直说，不要编。
        """, """

        You can use the web (web_search to search, fetch_page to read a page). Rules:
        - Search before answering when the question involves recent things (news, today, latest, versions, prices, weather), a specific page or doc, an error fix, or a fact you're unsure of; don't search for common knowledge or what's already on screen.
        - If excerpts aren't enough, fetch_page the one or two most relevant pages; don't read them all.
        - Answer with what you found, with dates; put source URLs in the details, at most two. If you can't find it, say so — don't make it up.
        """)
    }

    /// Guidance appended to the system prompt when tools are offered (stable text).
    static var guidance: String {
        L10n.s("""

        你可以操作这台电脑（通过工具）。规则：
        - 操作类工具只在用户明确要求你“做”某件事时才调用；回答问题、解释屏幕时不要调用（web_search / fetch_page 不算操作，按下面的联网规则用）。
        - 选最快、最可靠的方式：run_shell / run_applescript / open 优先；其次 keyboard_shortcut / type_text；再次 ax_press / ax_set_value；pointer_click 只在别的方式都不行时才用。
        - 每个操作类工具都可以带上 risk（safe/normal/high）：只要可能丢数据、发送消息/邮件、花钱或无法撤销，就填 high。系统会按风险让用户确认，你不需要自己再口头确认。
        - 有些 App 是只读的（例如微信、QQ）：不要在里面输入、点击或用脚本操作。要帮用户回消息时，把草稿写在回复里并用 copy_to_clipboard 复制，让用户自己发。
        - 用户拒绝或取消某一步时，不要换个方式偷偷再做。
        - 做完用一句话说明做了什么、结果如何。
        """, """

        You can operate this Mac via tools. Rules:
        - Only call action tools when the user explicitly asks you to do something; never just to answer a question or explain the screen (web_search / fetch_page aren't actions — follow the web rules below).
        - Prefer the fastest, most reliable path: run_shell / run_applescript / open first; then keyboard_shortcut / type_text; then ax_press / ax_set_value; pointer_click only as a last resort.
        - Every action tool accepts risk (safe/normal/high): use high for anything that could lose data, send a message/email, spend money, or cannot be undone. The app handles user confirmation automatically — don't ask verbally first.
        - Some apps are read-only (e.g. WeChat, QQ): do not type, click, or script inside them. Write the draft in your reply and use copy_to_clipboard so the user can send it themselves.
        - If the user declines or cancels a step, do not retry it another way.
        - Finish with one short sentence stating what you did and the result.
        """)
    }
}

// MARK: - Schema helpers

enum Schema {
    static var riskProperty: String {
        L10n.s(
            #""risk":{"type":"string","enum":["safe","normal","high"],"description":"你对这一步风险的判断（只会提高、不会降低系统判定的风险）"}"#,
            #""risk":{"type":"string","enum":["safe","normal","high"],"description":"Your risk assessment for this step (can only raise, never lower, the rule-based risk)"}"#
        )
    }

    static func object(_ props: String, required: [String]) -> String {
        let req = required.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"type":"object","properties":{"# + props + #"},"required":["# + req + "]}"
    }
}

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? { (self[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    func num(_ k: String) -> Double? { (self[k] as? Double) ?? (self[k] as? Int).map(Double.init) ?? (self[k] as? String).flatMap(Double.init) }
    func bool(_ k: String) -> Bool { (self[k] as? Bool) ?? ((self[k] as? String) == "true") }
}

/// Final risk = max(rule, model hint).
@MainActor
func assessedRisk(_ tool: any Tool, _ input: [String: Any]) -> (Risk, String) {
    let (rule, summary) = tool.assess(input)
    let hint = input["risk"] as? String
    return (max(rule, hint.map { Risk(modelHint: $0) } ?? .safe), summary)
}
