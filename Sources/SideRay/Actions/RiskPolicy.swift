import Foundation

enum Risk: Int, Comparable, Sendable, CustomStringConvertible {
    case safe = 0     // read-only / trivially reversible → run immediately
    case normal = 1   // changes something, reversible-ish → short Esc-cancellable countdown
    case high = 2     // destructive, outward-facing or irreversible → explicit confirmation

    static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
    var description: String { ["safe", "normal", "high"][rawValue] }

    init(modelHint: String?) {
        switch modelHint?.lowercased() {
        case "high": self = .high
        case "safe", "low": self = .safe
        default: self = .normal
        }
    }
}

/// Rule-based risk classification. Final risk = max(rules, model's own `risk` hint) — the model can
/// only raise risk, never lower it below what the rules say.
enum RiskPolicy {
    // MARK: Shell

    private static let highShell: [NSRegularExpression] = [
        #"(^|[;&|]\s*|\s)(sudo|su)\s"#,
        #"(^|[;&|]\s*|\s)rm\s"#, #"(^|[;&|]\s*|\s)rmdir\s"#, #"\bunlink\s"#, #"\bshred\b"#,
        #"(^|[;&|]\s*)mv\s"#,                                     // can overwrite/lose files
        #"[^>]>\s*[^>&\s]"#,                                      // truncating redirect (not >>, not 2>&1)
        #"\bdd\s"#, #"\bmkfs"#, #"\bdiskutil\s+(erase|partition|unmount)"#,
        #"\bgit\s+(push|reset\s+--hard|clean\s+-[a-z]*f|checkout\s+--\s|branch\s+-D|rebase|filter-branch|stash\s+(drop|clear))"#,
        #"\bchmod\s+-R\b"#, #"\bchown\s+-R\b"#,
        #"\b(kill|killall|pkill)\b"#, #"\b(shutdown|reboot|halt)\b"#, #"\blaunchctl\s+(unload|remove|bootout)"#,
        #"\b(curl|wget)\b[^|]*\|\s*(ba|z)?sh\b"#,
        #"\b(npm|pnpm|yarn)\s+publish\b"#, #"\bcargo\s+publish\b"#, #"\btwine\s+upload\b"#,
        #"\bbrew\s+(uninstall|remove)\b"#, #"\bdocker\s+(rm|rmi|system\s+prune|volume\s+rm)\b"#,
        #"\bkubectl\s+(delete|apply|scale)\b"#,
        #"\b(drop|truncate)\s+(table|database)\b"#, #"\bdelete\s+from\b"#,
        #"\bdefaults\s+(write|delete)\b"#, #"\bcrontab\s+-r\b"#,
        #"\bosascript\b"#,                                        // nested automation: treat as opaque
        // Inline interpreters, subshells, and dynamic execution (classic prompt-injection bypasses).
        #"\bpython[0-9.]*\s+(?:[^;&|]*\s)?-[a-z]*c\b"#,
        #"\b(?:node|deno|bun|ruby|perl|php|lua|swift)\s+(?:[^;&|]*\s)?(?:-e|--eval|--execute)\b"#,
        #"(^|[;&|]\s*|\s)(?:ba|z|da|fi|k|c)?sh\s+(?:[^;&|]*\s)?-c\b"#,
        #"\|\s*(?:ba|z|da|fi|k|c)?sh\b"#,
        #"\|\s*(?:python[0-9.]*|node|ruby|perl|php)\b"#,
        #"(^|[;&|]\s*|\s)(?:eval|exec|xargs|source)\b"#,
        // In-place file mutation, credential stores, and outward network writes.
        #"\bsed\s+(?:[^;&|]*\s)?-i\b"#,
        #"\bawk\b[^;&|]*\bsystem\s*\("#,
        #"(^|[;&|]\s*|\s)tee\s"#,
        #"\bln\s+(?:[^;&|]*\s)?-[a-z]*f"#,
        #"\bcurl\b[^;&|]*(?:\s(?:-X|--request)\s*(?:POST|PUT|DELETE|PATCH)\b|\s(?:-d|--data|--data-raw|--data-binary|--data-urlencode|-F|--form|-T|--upload-file)\b)"#,
        #"\bwget\b[^;&|]*(?:--post-data|--post-file|--method)"#,
        #"(^|[;&|]\s*|\s)(?:ssh|scp|sftp|rsync|nc|ncat|telnet)\s"#,
        #"(^|[;&|]\s*|\s)(?:security|tccutil|dscl)\s"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let safeShellCommands: Set<String> = [
        "ls", "pwd", "cat", "head", "tail", "less", "wc", "grep", "rg", "find", "which", "whoami", "date", "echo",
        "ps", "top", "df", "du", "file", "stat", "uname", "sw_vers", "printenv", "diff", "sort", "uniq",
        "tree", "mdfind", "mdls", "pbpaste", "uptime", "id", "jq", "lsof", "netstat", "ping", "dig", "nslookup",
    ]
    private static let safeGitSubcommands: Set<String> = ["status", "log", "diff", "show", "branch", "remote", "blame"]

    static func shell(_ command: String) -> Risk {
        // Discarding output is harmless; don't let it look like a truncating redirect.
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(&|[0-9])?>>?\s*/dev/null"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "2>&1", with: " ")
        // Command substitution can hide arbitrary commands from static checks → require confirmation.
        if cmd.contains("$(") || cmd.contains("`") { return .high }
        let full = NSRange(cmd.startIndex..., in: cmd)
        if highShell.contains(where: { $0.firstMatch(in: cmd, range: full) != nil }) { return .high }
        if cmd.contains("find") && (cmd.contains("-delete") || cmd.contains("-exec")) { return .high }
        // Safe only if *every* pipeline/sequence segment is a known read-only command.
        let segments = cmd.components(separatedBy: CharacterSet(charactersIn: "|;&")).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        // Any remaining redirect writes a file → never "safe" (">>" appends are normal, ">" is caught above as high).
        if cmd.contains(">") { return .normal }
        let allSafe = !segments.isEmpty && segments.allSatisfy { seg in
            let words = seg.split(separator: " ").map(String.init)
            guard let first = words.first else { return true }
            if first == "env" { return words.count == 1 }
            if first == "git", words.count > 1 { return safeGitSubcommands.contains(words[1]) }
            return safeShellCommands.contains(first)
        }
        return allSafe ? .safe : .normal
    }

    // MARK: AppleScript / JXA

    private static let highScript: [NSRegularExpression] = [
        #"\bsend\b"#, #"\bdelete\b"#, #"\bempty\s+(the\s+)?trash\b"#, #"\bdo\s+shell\s+script\b"#,
        #"\bmove\b.+\bto\s+trash\b"#, #"\bshut\s*down\b"#, #"\brestart\b"#, #"\blog\s*out\b"#,
        #"outgoing\s+message"#, #"\.send\(\)"#, #"\bpurchase\b"#, #"\bclose\s+(every|all)\s+window"#,
        #"\bsave\b.+\breplacing\s+yes\b"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func appleScript(_ script: String) -> Risk {
        let r = NSRange(script.startIndex..., in: script)
        return highScript.contains(where: { $0.firstMatch(in: script, range: r) != nil }) ? .high : .normal
    }

    // MARK: UI actions

    /// Buttons whose names mean "this leaves the machine or can't be undone".
    private static let highLabels = [
        "发送", "send", "删除", "delete", "移除", "remove", "支付", "付款", "pay", "购买", "buy", "purchase", "下单",
        "提交", "submit", "确认付款", "转账", "transfer", "发布", "publish", "post", "推送", "push", "合并", "merge",
        "退出登录", "log out", "sign out", "格式化", "erase", "清空", "empty",
    ]

    static func uiLabel(_ label: String) -> Risk {
        let l = label.lowercased()
        return highLabels.contains { l.contains($0) } ? .high : .normal
    }

    /// Shortcuts that send, delete, quit or force things.
    static func shortcut(_ keys: String) -> Risk {
        let k = keys.lowercased().replacingOccurrences(of: " ", with: "")
        let high = ["cmd+delete", "cmd+backspace", "cmd+shift+delete", "cmd+option+escape", "cmd+option+esc",
                    "cmd+return", "cmd+enter", "cmd+shift+d", "ctrl+cmd+q"]
        return high.contains(k) ? .high : .normal
    }

    static func typing(_ text: String) -> Risk {
        // Typing a newline into a chat box usually sends it.
        text.contains("\n") || text.contains("\r") ? .high : .normal
    }
}
