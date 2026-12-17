import AppKit

/// Apps SideRay may watch and comment on but never drive: no synthetic keys/clicks, no AX writes, no scripts
/// addressing them. Chat clients like WeChat ban accounts for automation; keeping every outgoing message a
/// real human action is the only reliable protection. Enforced in `ToolLoop.execute` *before* approval.
enum ObserveOnly {
    struct Protected: Sendable, Equatable {
        let bundleID: String
        let names: [String]          // how a script would address it ("WeChat", "微信", …)
        var displayName: String { names.first ?? bundleID }
    }

    static let defaultApps = ["com.tencent.xinWeChat", "com.tencent.WeWorkMac", "com.tencent.qq"]

    static let aliases: [String: [String]] = [
        "com.tencent.xinWeChat": ["微信", "WeChat"],
        "com.tencent.WeWorkMac": ["企业微信", "WeCom", "WeWork"],
        "com.tencent.qq": ["QQ"],
    ]

    /// Tools that deliver input to the target (frontmost) app.
    static let inputTools: Set<String> = ["keyboard_shortcut", "type_text", "ax_press", "ax_set_value", "pointer_click"]

    /// Resolve configured bundle IDs to the names scripts would use (aliases + the installed bundle's names).
    @MainActor
    static func resolve(_ bundleIDs: [String]) -> [Protected] {
        bundleIDs.map { id in
            var names = aliases[id] ?? []
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), let b = Bundle(url: url) {
                for k in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"] {
                    if let n = b.object(forInfoDictionaryKey: k) as? String, !n.isEmpty { names.append(n) }
                }
                names.append(url.deletingPathExtension().lastPathComponent)
            }
            var seen = Set<String>()
            return Protected(bundleID: id, names: names.filter { seen.insert($0.lowercased()).inserted })
        }
    }

    /// Why this call is refused, or nil if it's allowed. Pure (unit-tested).
    /// - targetBundleID: the app keyboard/AX tools would act on (the app the user was looking at).
    /// - clickBundleID: for pointer_click, the app owning the window under the click point.
    static func violation(tool: String, input: [String: Any], targetBundleID: String?, clickBundleID: String? = nil,
                          protected: [Protected]) -> String? {
        guard !protected.isEmpty else { return nil }
        func refuse(_ p: Protected) -> String {
            L10n.s(
                "「\(p.displayName)」设为只读（防止被识别成自动化而封号）：SideRay 不会替用户在里面输入、点击或运行脚本。"
                    + "把拟好的内容直接写在回复里（需要的话用 copy_to_clipboard 复制），让用户自己粘贴发送。不要换别的方式再试。",
                "\"\(p.displayName)\" is read-only (to avoid automation detection): SideRay won't type, click, or script inside it. "
                    + "Put the draft in your reply (and use copy_to_clipboard if helpful) so the user can paste and send it themselves. Do not try another way."
            )
        }
        if inputTools.contains(tool) {
            for id in [targetBundleID, tool == "pointer_click" ? clickBundleID : nil].compactMap({ $0 }) {
                if let p = protected.first(where: { $0.bundleID.caseInsensitiveCompare(id) == .orderedSame }) { return refuse(p) }
            }
        }
        let text: String? = tool == "run_applescript" ? input["script"] as? String
            : tool == "run_shell" ? input["command"] as? String : nil
        if let text, let p = protected.first(where: { addresses(text, $0) }) { return refuse(p) }
        return nil
    }

    /// Does a script/command address the app? Bundle ID anywhere, or a name as a quoted literal
    /// (`application "WeChat"`, `process "微信"`, `Application('WeChat')`).
    static func addresses(_ text: String, _ p: Protected) -> Bool {
        let t = text.lowercased()
        if t.contains(p.bundleID.lowercased()) { return true }
        for n in p.names.map({ $0.lowercased() }) {
            for q in ["\"", "'", "\\\""] where t.contains(q + n + q) { return true }
        }
        return false
    }

    /// Owner of the topmost normal window containing a global (top-left origin) point, excluding SideRay.
    static func windowOwnerBundleID(at point: CGPoint) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary), rect.contains(point) else { continue }
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        }
        return nil
    }
}

/// Puts text on the clipboard — how SideRay hands over a draft for observe-only apps.
struct CopyToClipboardTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "copy_to_clipboard",
            description: L10n.s(
                "把一段文字放进剪贴板，让用户自己粘贴。用于替用户拟消息草稿（尤其是只读 App，比如微信）。",
                "Copy text to the clipboard so the user can paste it themselves (especially useful for drafting messages in read-only apps)."
            ),
            schemaJSON: Schema.object(#""text":{"type":"string"}"#, required: ["text"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let preview = (input.str("text") ?? "").prefix(40)
        return (.safe, L10n.s("复制到剪贴板：\(preview)", "Copy to clipboard: \(preview)"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let text = input["text"] as? String, !text.isEmpty else { return .error(L10n.s("缺少 text", "Missing text")) }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
            ? .init(content: L10n.s("已复制 \(text.count) 个字，用户可以 ⌘V 粘贴", "Copied \(text.count) characters; user can press ⌘V to paste"))
            : .error(L10n.s("复制失败", "Failed to copy"))
    }
}
