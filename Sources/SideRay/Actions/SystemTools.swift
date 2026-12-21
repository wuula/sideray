import AppKit
import ApplicationServices

// MARK: - Shell

struct ShellTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "run_shell",
            description: L10n.s(
                "在用户的 Mac 上用 zsh 执行一条 shell 命令，返回退出码和输出（过长会截断）。最快、最可靠的操作方式，优先使用。工作目录默认是用户主目录。",
                "Run a zsh shell command on the user's Mac and return exit code and output (truncated if long). Fastest and most reliable — prefer this first. Default cwd is the user's home directory."
            ),
            schemaJSON: Schema.object(
                L10n.s(
                    #""command":{"type":"string","description":"要执行的完整命令"},"cwd":{"type":"string","description":"工作目录（可选）"},"timeout_seconds":{"type":"number","description":"超时秒数，默认 30，最大 300"},"#,
                    #""command":{"type":"string","description":"Full shell command to execute"},"cwd":{"type":"string","description":"Working directory (optional)"},"timeout_seconds":{"type":"number","description":"Timeout in seconds, default 30, max 300"},"#
                ) + Schema.riskProperty,
                required: ["command"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let cmd = input.str("command") ?? ""
        return (RiskPolicy.shell(cmd), L10n.s("运行命令：\(cmd)", "Run command: \(cmd)"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let cmd = input.str("command") else { return .error(L10n.s("缺少 command", "Missing command")) }
        let timeout = min(300, input.num("timeout_seconds") ?? context.config.shellTimeoutSeconds)
        let cwd = input.str("cwd").map { NSString(string: $0).expandingTildeInPath }
        let out = await ProcessRunner.run("/bin/zsh", ["-c", cmd], cwd: cwd, timeout: timeout)
        var s = "exit=\(out.status)\(out.timedOut ? L10n.s("（超时被终止）", " (timed out)") : "")"
        if !out.stdout.isEmpty { s += "\n[stdout]\n" + out.stdout }
        if !out.stderr.isEmpty { s += "\n[stderr]\n" + out.stderr }
        return ToolResult(content: ProcessRunner.clip(s, max: context.config.maxOutputChars),
                          isError: out.status != 0 || out.timedOut)
    }
}

// MARK: - AppleScript / JXA

struct AppleScriptTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "run_applescript",
            description: L10n.s(
                "执行 AppleScript（或 JavaScript for Automation）来控制 App：读写备忘录/日历/提醒事项/邮件草稿、操作 Finder、获取浏览器标签页等。比模拟点击快得多也稳得多。",
                "Run AppleScript (or JXA) to control apps: read/write Notes, Calendar, Reminders, Mail drafts, Finder, browser tabs, etc. Faster and more reliable than simulated clicks."
            ),
            schemaJSON: Schema.object(
                L10n.s(
                    #""script":{"type":"string"},"language":{"type":"string","enum":["applescript","javascript"],"description":"默认 applescript"},"#,
                    #""script":{"type":"string"},"language":{"type":"string","enum":["applescript","javascript"],"description":"Default applescript"},"#
                ) + Schema.riskProperty,
                required: ["script"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let script = input.str("script") ?? ""
        let lines = script.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let meaningful = lines.filter { !($0.hasPrefix("--") || $0.hasPrefix("//") || $0.hasPrefix("#") || $0.hasPrefix("/*")) }
        let preview = (meaningful.isEmpty ? lines : meaningful).prefix(2).joined(separator: " ; ")
        let suffix = lines.count > 2 ? " (+\(lines.count - 2) lines)" : ""
        return (RiskPolicy.appleScript(script), L10n.s("运行脚本：\(preview.prefix(100))\(suffix)", "Run script: \(preview.prefix(100))\(suffix)"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let script = input.str("script") else { return .error(L10n.s("缺少 script", "Missing script")) }
        let args = input.str("language") == "javascript" ? ["-l", "JavaScript", "-"] : ["-"]
        let out = await ProcessRunner.run("/usr/bin/osascript", args, stdin: script, timeout: context.config.shellTimeoutSeconds)
        if out.status != 0 { return .error(ProcessRunner.clip(out.stderr.isEmpty ? "exit=\(out.status)" : out.stderr, max: 2000)) }
        return ToolResult(content: ProcessRunner.clip(out.stdout.isEmpty ? L10n.s("（完成，无输出）", "(done, no output)") : out.stdout, max: context.config.maxOutputChars))
    }
}

// MARK: - Open

struct OpenTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "open",
            description: L10n.s(
                "打开一个网址、文件/文件夹路径，或按名字启动 App（例如 \"Notes\"、\"Safari\"）。",
                "Open a URL, file/folder path, or launch an app by name (e.g. \"Notes\", \"Safari\")."
            ),
            schemaJSON: Schema.object(
                L10n.s(
                    #""target":{"type":"string","description":"URL、文件路径或 App 名称"}"#,
                    #""target":{"type":"string","description":"URL, file path, or app name"}"#
                ),
                required: ["target"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let target = input.str("target") ?? ""
        return (RiskPolicy.openTarget(target), L10n.s("打开：\(target)", "Open: \(target)"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let target = input.str("target") else { return .error(L10n.s("缺少 target", "Missing target")) }
        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1 {
            return NSWorkspace.shared.open(url)
                ? .init(content: L10n.s("已打开 \(target)", "Opened \(target)"))
                : .error(L10n.s("无法打开 \(target)", "Failed to open \(target)"))
        }
        let path = NSString(string: target).expandingTildeInPath
        if FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.open(URL(fileURLWithPath: path))
                ? .init(content: L10n.s("已打开 \(path)", "Opened \(path)"))
                : .error(L10n.s("无法打开 \(path)", "Failed to open \(path)"))
        }
        let out = await ProcessRunner.run("/usr/bin/open", ["-a", target], timeout: 10)
        return out.status == 0
            ? .init(content: L10n.s("已启动 \(target)", "Launched \(target)"))
            : .error(L10n.s("找不到 \(target)：\(out.stderr)", "Could not find \(target): \(out.stderr)"))
    }
}

// MARK: - Keyboard

enum SyntheticInput {
    static func flags(_ f: NSEvent.ModifierFlags) -> CGEventFlags {
        var c: CGEventFlags = []
        if f.contains(.command) { c.insert(.maskCommand) }
        if f.contains(.option) { c.insert(.maskAlternate) }
        if f.contains(.control) { c.insert(.maskControl) }
        if f.contains(.shift) { c.insert(.maskShift) }
        return c
    }

    static func press(_ combo: KeyCombo) {
        let src = CGEventSource(stateID: .hidSystemState)
        let code = CGKeyCode(combo.keyCode)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            e?.flags = flags(combo.modifierFlags)
            e?.post(tap: .cghidEventTap)
        }
    }

    static func type(_ text: String) async {
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                chunk.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress) }
                e?.post(tap: .cghidEventTap)
            }
            i += 16
            try? await Task.sleep(for: .milliseconds(8))
        }
    }
}

struct KeyboardShortcutTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "keyboard_shortcut",
            description: L10n.s(
                "向用户当前的前台 App 发送一个快捷键，例如 \"cmd+t\"、\"cmd+shift+n\"、\"ctrl+tab\"、\"escape\"、\"down\"。",
                "Send a keyboard shortcut to the active frontmost app, e.g. \"cmd+t\", \"cmd+shift+n\", \"ctrl+tab\", \"escape\", \"down\"."
            ),
            schemaJSON: Schema.object(
                L10n.s(
                    #""keys":{"type":"string","description":"用 + 连接，修饰键为 cmd/option/ctrl/shift"},"#,
                    #""keys":{"type":"string","description":"Joined with +, modifiers: cmd/option/ctrl/shift"},"#
                ) + Schema.riskProperty,
                required: ["keys"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let k = input.str("keys") ?? ""
        return (RiskPolicy.shortcut(k), L10n.s("按快捷键：\(k)", "Press shortcut: \(k)"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let keys = input.str("keys"), let combo = KeyCombo.parse(keys) else {
            return .error(L10n.s("无法识别的快捷键：\(input.str("keys") ?? "")", "Unrecognized shortcut: \(input.str("keys") ?? "")"))
        }
        await context.prepareForInput()
        SyntheticInput.press(combo)
        try? await Task.sleep(for: .milliseconds(150))
        context.finishInput()
        return .init(content: L10n.s("已按下 \(keys)", "Pressed \(keys)"))
    }
}

struct TypeTextTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "type_text",
            description: L10n.s(
                "在用户当前聚焦的输入框里输入一段文字（模拟键盘）。注意：文字里的换行在聊天软件里通常会直接发送。",
                "Type text into the currently focused field (simulated keyboard). Note: newlines often send messages in chat apps."
            ),
            schemaJSON: Schema.object(#""text":{"type":"string"},"# + Schema.riskProperty, required: ["text"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let t = input.str("text") ?? ""
        return (RiskPolicy.typing(t), L10n.s("输入文字：\(t.prefix(60))", "Type text: \(t.prefix(60))"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let text = input["text"] as? String else { return .error(L10n.s("缺少 text", "Missing text")) }
        await context.prepareForInput()
        await SyntheticInput.type(text)
        context.finishInput()
        return .init(content: L10n.s("已输入 \(text.count) 个字符", "Typed \(text.count) characters"))
    }
}

// MARK: - Accessibility element actions

enum AXFinder {
    struct Found { let element: AXUIElement; let role: String; let label: String }

    static func attr<T>(_ el: AXUIElement, _ a: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, a as CFString, &v) == .success, let v else { return nil }
        if T.self == AXUIElement.self { return CFGetTypeID(v) == AXUIElementGetTypeID() ? (v as! T) : nil }
        return v as? T
    }

    static func label(_ el: AXUIElement) -> String {
        for a in ["AXTitle", "AXDescription", "AXValue", "AXHelp", "AXIdentifier", "AXPlaceholderValue"] {
            if let s: String = attr(el, a), !s.isEmpty { return s }
        }
        return ""
    }

    /// Breadth-first search of the target app's focused window for an element whose label matches.
    /// Exact (case-insensitive) matches win over substring matches. Bounded to keep it fast.
    static func find(pid: pid_t, label wanted: String, role: String?, limit: Int = 4000) -> (Found?, [String]) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let root: AXUIElement = attr(app, "AXFocusedWindow") ?? app
        let w = wanted.lowercased()
        var queue = [root], seen = 0
        var exact: Found?, partial: Found?
        var candidates: [String] = []
        while !queue.isEmpty, seen < limit {
            let el = queue.removeFirst()
            seen += 1
            let r: String = attr(el, "AXRole") ?? ""
            let l = label(el)
            if !l.isEmpty, role == nil || r == role {
                let ll = l.lowercased()
                if ll == w, exact == nil { exact = Found(element: el, role: r, label: l) }
                else if ll.contains(w), partial == nil { partial = Found(element: el, role: r, label: l) }
                if ["AXButton", "AXMenuItem", "AXLink", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea"].contains(r),
                   candidates.count < 40 { candidates.append("\(r): \(l.prefix(40))") }
            }
            if exact != nil { break }
            if let kids: [AXUIElement] = attr(el, "AXChildren") { queue.append(contentsOf: kids) }
        }
        return (exact ?? partial, candidates)
    }
}

struct AXPressTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "ax_press",
            description: L10n.s(
                "在前台 App 的当前窗口里，按名字（按钮文字/描述）找到一个界面元素并点击它，不需要坐标。找不到时会返回可点击元素列表。",
                "Find and press a UI element by label/description in the frontmost app's window without coordinates. Returns available elements if not found."
            ),
            schemaJSON: Schema.object(
                L10n.s(
                    #""label":{"type":"string","description":"按钮或菜单项上的文字"},"role":{"type":"string","description":"可选，如 AXButton、AXMenuItem、AXLink"},"#,
                    #""label":{"type":"string","description":"Text on the button or menu item"},"role":{"type":"string","description":"Optional, e.g. AXButton, AXMenuItem, AXLink"},"#
                ) + Schema.riskProperty,
                required: ["label"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let l = input.str("label") ?? ""
        return (RiskPolicy.uiLabel(l), L10n.s("点击「\(l)」", "Click \"\(l)\""))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let label = input.str("label") else { return .error(L10n.s("缺少 label", "Missing label")) }
        guard let pid = context.targetPID else { return .error(L10n.s("不知道目标 App", "Unknown target app")) }
        let (found, candidates) = AXFinder.find(pid: pid, label: label, role: input.str("role"))
        guard let f = found else {
            return .error(L10n.s("没找到「\(label)」。当前窗口里的元素：\n", "Could not find \"\(label)\". Elements in window:\n")
                          + candidates.joined(separator: "\n"))
        }
        let err = AXUIElementPerformAction(f.element, "AXPress" as CFString)
        return err == .success
            ? .init(content: L10n.s("已点击 \(f.role)「\(f.label)」", "Clicked \(f.role) \"\(f.label)\""))
            : .error(L10n.s("点击失败（AX 错误 \(err.rawValue)）", "Click failed (AX error \(err.rawValue))"))
    }
}

struct AXSetValueTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "ax_set_value",
            description: L10n.s(
                "在前台 App 的当前窗口里，按名字找到一个输入框并直接设置它的内容（比逐字输入快、可靠）。",
                "Find a text field by label in the frontmost app's window and set its value directly (faster and more reliable than typing)."
            ),
            schemaJSON: Schema.object(
                L10n.s(
                    #""label":{"type":"string","description":"输入框的标签、占位文字或描述"},"value":{"type":"string"},"#,
                    #""label":{"type":"string","description":"Label, placeholder, or description of the input field"},"value":{"type":"string"},"#
                ) + Schema.riskProperty,
                required: ["label", "value"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let label = input.str("label") ?? ""
        let val = (input.str("value") ?? "").prefix(50)
        return (.normal, L10n.s("把「\(label)」设为：\(val)", "Set \"\(label)\" to: \(val)"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let label = input.str("label"), let value = input["value"] as? String else {
            return .error(L10n.s("缺少 label 或 value", "Missing label or value"))
        }
        guard let pid = context.targetPID else { return .error(L10n.s("不知道目标 App", "Unknown target app")) }
        let (found, candidates) = AXFinder.find(pid: pid, label: label, role: nil)
        guard let f = found else {
            return .error(L10n.s("没找到「\(label)」。当前窗口里的元素：\n", "Could not find \"\(label)\". Elements in window:\n")
                          + candidates.joined(separator: "\n"))
        }
        let err = AXUIElementSetAttributeValue(f.element, "AXValue" as CFString, value as CFString)
        return err == .success
            ? .init(content: L10n.s("已设置「\(f.label)」", "Set \"\(f.label)\""))
            : .error(L10n.s("设置失败（AX 错误 \(err.rawValue)）", "Failed to set value (AX error \(err.rawValue))"))
    }
}

// MARK: - Pointer (last resort)

struct PointerClickTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "pointer_click",
            description: L10n.s(
                "最后手段：按最近一张截图里的像素坐标点击（左上角为原点）。只有在 shell/AppleScript/快捷键/ax_press 都不行时才用。",
                "Last resort: click pixel coordinates from the latest screenshot (top-left origin). Use only when shell/AppleScript/shortcut/ax_press won't work."
            ),
            schemaJSON: Schema.object(#""x":{"type":"number"},"y":{"type":"number"},"button":{"type":"string","enum":["left","right"]},"double":{"type":"boolean"},"# + Schema.riskProperty,
                                      required: ["x", "y"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        let x = Int(input.num("x") ?? 0), y = Int(input.num("y") ?? 0)
        return (.normal, L10n.s("点击截图坐标 (\(x), \(y))", "Click screenshot point (\(x), \(y))"))
    }

    /// Image pixel → global screen point (top-left origin, points).
    static func map(x: Double, y: Double, imageSize: CGSize, display: CGRect) -> CGPoint {
        CGPoint(x: display.minX + x / imageSize.width * display.width,
                y: display.minY + y / imageSize.height * display.height)
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let x = input.num("x"), let y = input.num("y") else { return .error(L10n.s("缺少 x/y", "Missing x/y")) }
        guard let img = context.lastImage else { return .error(L10n.s("这轮对话没有截图，无法按坐标点击", "No screenshot in this turn for coordinate clicking")) }
        guard x >= 0, y >= 0, x <= img.size.width, y <= img.size.height else {
            return .error(L10n.s("坐标超出截图范围 \(Int(img.size.width))×\(Int(img.size.height))",
                                 "Coordinates out of screenshot bounds \(Int(img.size.width))×\(Int(img.size.height))"))
        }
        let p = Self.map(x: x, y: y, imageSize: img.size, display: img.displayFrame)
        let right = input.str("button") == "right"
        let (downT, upT): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        await context.prepareForInput()
        let src = CGEventSource(stateID: .hidSystemState)
        for clickState in (input.bool("double") ? [1, 2] : [1]) {
            for t in [downT, upT] {
                let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: right ? .right : .left)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
                e?.post(tap: .cghidEventTap)
            }
        }
        try? await Task.sleep(for: .milliseconds(150))
        context.finishInput()
        return .init(content: L10n.s("已点击屏幕坐标 (\(Int(p.x)), \(Int(p.y)))", "Clicked screen point (\(Int(p.x)), \(Int(p.y)))"))
    }
}

// MARK: - Memory

struct RememberTool: Tool {
    var spec: ToolSpec {
        ToolSpec(
            name: "remember",
            description: L10n.s(
                "把关于用户的长期信息记下来（以后每次对话都会参考）。只在用户明确让你记住、或者用户说了明显长期有效的偏好/事实时使用。",
                "Save a long-term note about the user for future turns. Use only when the user explicitly asks you to remember something or states a clear long-term preference/fact."
            ),
            schemaJSON: Schema.object(
                L10n.s(
                    #""text":{"type":"string","description":"一句话"},"kind":{"type":"string","enum":["profile","notes"],"description":"profile=关于用户本人；notes=其他要记住的事"}"#,
                    #""text":{"type":"string","description":"One sentence"},"kind":{"type":"string","enum":["profile","notes"],"description":"profile=about the user; notes=other things to remember"}"#
                ),
                required: ["text"]))
    }

    func assess(_ input: [String: Any]) -> (risk: Risk, summary: String) {
        (.safe, L10n.s("记住：\(input.str("text") ?? "")", "Remember: \(input.str("text") ?? "")"))
    }

    func run(_ input: [String: Any], context: ToolContext) async -> ToolResult {
        guard let text = input.str("text") else { return .error(L10n.s("缺少 text", "Missing text")) }
        let file = input.str("kind") == "profile" ? "profile.md" : "notes.md"
        let url = Paths.memoryDir.appendingPathComponent(file)
        let line = "- \(text) (\(DailyGoal.dayKey(Date())))\n"
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        return .init(content: L10n.s("已记到 memory/\(file)", "Saved to memory/\(file)"))
    }
}
