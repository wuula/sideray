import SwiftUI

/// 联网与扩展: web search (free Exa or a web-capable model) and MCP servers.
struct ToolsTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var exaKey = Local("")
    @StateObject private var searchKey = Local("")
    @StateObject private var adding = Local(false)

    var body: some View {
        RayPage(page: .tools) {
            RaySection {
                HelpToggleRow(title: L10n.s("联网搜索", "Web Search"),
                              subtitle: L10n.s("问到最新的事、发她链接时，先查再答",
                                               "Looks things up before answering about recent things or links"),
                              help: .webAccess, isOn: $model.config.web.enabled)
                if model.config.web.enabled {
                    // No "search with" choice: free Exa first, the web-capable model below steps in when it's rate-limited.
                    // An MCP search tool is only offered when one is connected.
                    if !model.mcpSearchTools.isEmpty || !model.searchTool.isEmpty {
                        LabeledContent(L10n.s("搜索工具", "Search tool")) {
                            Picker("", selection: $model.mcpSearchChoice) {
                                Text(L10n.s("内置（免费）", "Built-in (free)")).tag("")
                                ForEach(Array(Set(model.mcpSearchTools + [model.searchTool])).filter { !$0.isEmpty }.sorted(), id: \.self) {
                                    Text($0).tag($0)
                                }
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                    if model.searchTool.isEmpty {
                        KeyField(model: model, provider: WebSearch.exaKeyName, draft: exaKey, label: L10n.s("Exa Key（可选）", "Exa key (optional)"))
                        Text(L10n.s("只在你提问时联网。Exa Key 可以不填；被限流时填一个就不受限（exa.ai 免费注册），下面填好的联网模型也会自动顶上。",
                                    "Only for questions you ask. The Exa key is optional — add one (free at exa.ai) if you get rate-limited; a web-capable model filled in below also steps in automatically."))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(L10n.s("搜索交给这个 MCP 工具（不用每次确认）；它出错时自动改用免费 Exa。",
                                    "Searches go to this MCP tool (no confirmation each time); if it fails, free Exa takes over."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(L10n.s("测试", "Test")) { model.testWeb() }
                        if let r = model.webStatus {
                            Text(r).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                        }
                    }
                }
            } header: {
                Text(L10n.s("联网", "Web"))
            }

            if model.config.web.enabled {
                RaySection {
                    Text(model.searchSource == .model
                         ? L10n.s("搜索交给这个模型（config.json 里设的）：它自己上网查，整理好再交给对话模型。", "Searches go to this model (set in config.json); it looks things up and hands a summary to your chat model.")
                         : L10n.s("可选。填好后，免费搜索被限流时会自动改用它。", "Optional. Once filled in, it takes over when free search is rate-limited."))
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Base URL") {
                        TextField("", text: $model.searchURL, prompt: Text("https://api.openai.com/v1")).labelsHidden()
                    }
                    KeyField(model: model, provider: model.searchProvider, draft: searchKey)
                    LabeledContent(L10n.s("模型 ID", "Model ID")) {
                        TextField("", text: $model.searchModel, prompt: Text("gpt-5.5")).labelsHidden()
                    }
                } header: {
                    HStack(spacing: 4) {
                        Text(L10n.s("备用的联网模型", "Backup web-capable model"))
                        HelpButton(title: SettingsHelp.webModel.title, text: SettingsHelp.webModel.text)
                    }
                } footer: {
                    Text(L10n.s("需要支持 OpenAI Responses 接口和 web_search 工具（如 GPT）。",
                                "Needs the OpenAI Responses API with the web_search tool (e.g. GPT)."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            RaySection {
                let names = model.config.mcpServers.keys.sorted()
                if names.isEmpty {
                    Text(L10n.s("还没有接 MCP 服务。点“添加…”，粘贴 Claude Desktop / Cursor 配置里的 JSON、一个服务地址或一条启动命令。",
                                "No MCP servers yet. Click \"Add…\" and paste the JSON from Claude Desktop / Cursor, a server URL, or a launch command."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(names, id: \.self) { name in
                    MCPServerRow(model: model, name: name)
                }
                let presets = MCPPreset.all.filter { model.config.mcpServers[$0.name] == nil }
                if !presets.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.s("推荐（免费、不用 Key、只读）", "Suggested (free, no key, read-only)"))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(presets) { p in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.title)
                                    Text(p.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L10n.s("加上", "Add")) { model.addPreset(p) }
                            }
                        }
                    }
                }
                HStack {
                    Button(L10n.s("添加…", "Add…")) { adding.v = true }
                    Button(L10n.s("在 config.json 里编辑", "Edit in config.json")) {
                        NSWorkspace.shared.open(Paths.config)
                    }
                    .buttonStyle(.link)
                }
            } header: {
                HStack(spacing: 4) {
                    Text(L10n.s("MCP 服务", "MCP Servers"))
                    HelpButton(title: SettingsHelp.mcp.title, text: SettingsHelp.mcp.text)
                }
            } footer: {
                Text(L10n.s("新加的服务默认“每次询问”，信任之后再放宽。“只读”的服务关掉动手操作也能用。平时不连接，她第一次用到时才连，闲置 10 分钟自动断开。",
                            "New servers start at \"Ask every time\"; loosen once you trust them. Read-only servers work even with actions off. Servers aren't connected until first used and disconnect after 10 idle minutes."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $adding.v) { AddMCPSheet(model: model, shown: adding) }
    }
}

private struct MCPServerRow: View {
    @ObservedObject var model: SettingsModel
    let name: String

    private var config: MCPServerConfig? { model.config.mcpServers[name] }
    private var enabled: Bool { config?.disabled != true }
    private var status: String {
        enabled ? (model.mcpStatus[name] ?? L10n.s("等待连接", "Waiting")) : L10n.s("已停用", "Disabled")
    }
    private var color: Color {
        guard enabled else { return .gray }
        if model.mcpTools[name] != nil { return (model.mcpStatus[name] ?? "").hasPrefix(L10n.s("待命", "Standby")) ? .mint : .green }
        let s = model.mcpStatus[name] ?? ""
        return s.hasPrefix(L10n.s("失败", "Failed")) ? .red : .orange
    }
    private var target: String {
        if let u = config?.url { return u }
        return ([config?.command ?? ""] + (config?.args ?? [])).joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(name).fontWeight(.semibold)
                Text(target).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Toggle("", isOn: model.mcpEnabled(name)).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 10) {
                Text(status).font(.caption).foregroundStyle(color == .red ? .red : .secondary)
                    .lineLimit(2).textSelection(.enabled)
                Spacer()
                Picker("", selection: model.mcpTrust(name)) {
                    Text(L10n.s("只读", "Read-only")).tag(MCPServerConfig.Trust.readonly)
                    Text(L10n.s("每次询问", "Ask every time")).tag(MCPServerConfig.Trust.ask)
                    Text(L10n.s("自动", "Automatic")).tag(MCPServerConfig.Trust.auto)
                }
                .labelsHidden().fixedSize()
                if enabled {
                    Button(L10n.s("重新连接", "Reconnect")) { model.reconnectMCP(name) }.buttonStyle(.link)
                }
                Button(L10n.s("删除", "Remove"), role: .destructive) { model.removeMCP(name) }.buttonStyle(.link)
            }
            if let tools = model.mcpTools[name], !tools.isEmpty, enabled {
                Text(tools.joined(separator: " · ")).font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct AddMCPSheet: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var shown: Local<Bool>
    @StateObject private var text = Local("")
    @StateObject private var name = Local("")
    @StateObject private var error = Local<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.s("添加 MCP 服务", "Add MCP Server")).font(.headline)
            Text(L10n.s("粘贴任意一种：\n· Claude Desktop / Cursor 配置里的 JSON（{\"mcpServers\": {…}}，可以一次加好几个）\n· 服务地址，例如 https://mcp.exa.ai/mcp\n· 启动命令，例如 npx -y @modelcontextprotocol/server-filesystem ~/Documents",
                        "Paste any of:\n· the JSON from Claude Desktop / Cursor ({\"mcpServers\": {…}}, several at once is fine)\n· a server URL, e.g. https://mcp.exa.ai/mcp\n· a launch command, e.g. npx -y @modelcontextprotocol/server-filesystem ~/Documents"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text.v)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 150)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            LabeledContent(L10n.s("名字", "Name")) {
                TextField("", text: $name.v, prompt: Text(L10n.s("可选，留空自动起名（JSON 里的名字优先）", "Optional; auto-named if blank (names in JSON win)")))
                    .labelsHidden()
            }
            if let e = error.v { Text(e).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.s("取消", "Cancel")) { shown.v = false }.keyboardShortcut(.cancelAction)
                Button(L10n.s("添加", "Add")) {
                    if let e = model.addMCP(text.v, name: name.v) { error.v = e } else { shown.v = false }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
