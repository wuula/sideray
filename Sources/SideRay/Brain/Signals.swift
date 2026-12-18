import AppKit
import CoreGraphics

/// Detects *new* error output in terminals / IDE consoles from the focused element's text tail.
enum ErrorRadar {
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm",
    ]
    static let ides: Set<String> = [
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
    ]

    static func appliesTo(_ bundleID: String) -> Bool {
        terminals.contains(bundleID) || ides.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.")
    }

    /// Terminal-like apps: read the *end* of the text (errors appear at the bottom).
    static func wantsTail(_ bundleID: String) -> Bool { terminals.contains(bundleID) }

    private static let pattern = try! NSRegularExpression(pattern: #"""
    (\berror(\[E\d+\])?:|\bError:|\bERROR\b|Traceback \(most recent call last\)|\b[A-Z][A-Za-z]*(Error|Exception)\b|\bFAILED\b|\bfatal:|\bpanic:|command not found|No such file or directory|Permission denied|Segmentation fault|npm ERR!|\bnpm error\b|\bERR_PNPM_[A-Z_]+|BUILD FAILED|✘|✗|\bfailed\b)
    """#.trimmingCharacters(in: .whitespacesAndNewlines))
    private static let benign = try! NSRegularExpression(
        pattern: #"\b0 (errors?|failed|failures)\b|\bno errors?\b|error-free|errors?: 0\b|\bwarnings? only\b"#,
        options: [.caseInsensitive])

    /// The part of `new` that was appended since `old` (terminals scroll, so match on overlap).
    /// Terminal.app's text ends with one blank line per empty row below the cursor, and those rows fill up as
    /// output arrives — so compare without trailing blank space.
    static func appended(old: String, new: String) -> String {
        let old = trimmedEnd(old), new = trimmedEnd(new)
        if old.isEmpty { return "" }                       // first sight: don't flag history
        if new.hasPrefix(old) { return tidy(new.dropFirst(old.count)) }
        // The last line may have been redrawn in place (spinner, progress bar): align on the lines before it.
        if let nl = old.lastIndex(of: "\n") {
            let stable = old[..<nl]
            if stable.count >= 20, new.hasPrefix(stable) { return tidy(new[nl...]) }
        }
        // Anchor on the end of the old text. Size it to a third of the old text (20…200 chars) so it still
        // fits inside the overlap when the visible window has shifted a lot.
        let anchor = String(old.suffix(min(200, max(20, old.count / 3))))
        if anchor.count >= 20, let r = new.range(of: anchor, options: .backwards) {
            return tidy(new[r.upperBound...])
        }
        return ""                                          // can't align (cleared/switched tab) → stay quiet
    }

    private static func trimmedEnd(_ s: String) -> String {
        var s = Substring(s)
        while let c = s.last, c.isWhitespace { s = s.dropLast() }
        return String(s)
    }

    /// New lines only: no leading line break (the rest of the old line), one trailing newline if any.
    private static func tidy(_ s: Substring) -> String {
        let body = s.drop { $0 == "\n" }
        return body.isEmpty ? "" : String(body) + "\n"
    }

    /// Returns a compact snippet (≤ 15 lines ending at the last error line) if new text contains an error.
    /// `before` is the text that preceded `added` (the previous tail): it tells which command produced output
    /// that streams in without its command line (`tail -f`). Error words in the output of commands that *show*
    /// text — searching or reading logs (`grep ERROR app.log`, `kubectl logs`) — are what the user is looking
    /// at, not a failure; the command lines themselves are user input. Neither counts.
    static func detect(_ added: String, before: String = "") -> String? {
        let lines = added.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var viewing = before.split(separator: "\n").reversed().lazy.compactMap { command(in: String($0)) }.first.map(isViewer) ?? false
        var lastHit: Int?
        for (i, l) in lines.enumerated() {
            if let cmd = command(in: l) { viewing = isViewer(cmd); continue }
            if viewing { continue }
            let ns = l as NSString
            let full = NSRange(location: 0, length: ns.length)
            if pattern.firstMatch(in: l, range: full) != nil, benign.firstMatch(in: l, range: full) == nil {
                lastHit = i
            }
        }
        guard let hit = lastHit else { return nil }
        let end = min(lines.count, hit + 3)
        let start = max(0, end - 15)
        let snippet = lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return snippet.isEmpty ? nil : String(snippet.suffix(1500))
    }

    // Shell prompts: "$ cmd", "% cmd", "user@host:~/dir$ cmd", "user@host dir % cmd", "❯ cmd", "# cmd",
    // and oh-my-zsh "➜  dir git:(main) ✗ cmd". A short prefix ending in a path/host-ish character, then the marker.
    private static let promptRE = try! NSRegularExpression(
        pattern: #"^(?:➜\s+\S+(?:\s+git:\([^)]*\))?(?:\s+✗)?|(?:[^\s].{0,79}?[\w~)\]/])?\s?[$%#❯»])\s+(\S.*)$"#)

    /// The command typed on a prompt line, or nil when the line is output.
    static func command(in line: String) -> String? {
        let ns = line as NSString
        guard let m = promptRE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        // An error word *before* the marker means it's output that happens to contain "x % y" — keep it a hit.
        // (oh-my-zsh's "✗" = dirty git tree, not an error.)
        let prefix = ns.substring(to: m.range(at: 1).location).replacingOccurrences(of: "✗", with: "")
        if pattern.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) != nil { return nil }
        return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
    }

    /// Tools whose output is text being looked at (logs, search results, file contents).
    static let viewerTools: Set<String> = [
        "grep", "egrep", "fgrep", "zgrep", "rg", "ag", "ack", "tail", "head", "cat", "zcat", "bat", "less", "more",
        "jq", "awk", "wc", "sort", "uniq", "cut", "journalctl", "lnav", "hexdump", "xxd", "strings",
    ]
    /// `<tool> <subcommand>` pairs that show text (git push failing must still count, git log must not).
    static let viewerSubcommands: Set<String> = [
        "git log", "git grep", "git show", "git diff", "git blame", "kubectl logs", "docker logs", "podman logs",
        "docker-compose logs", "heroku logs", "gh run", "fly logs", "log show", "log stream",
    ]
    /// Harmless steps that can be chained in front (`cd logs && grep ERROR app.log`).
    private static let neutralTools: Set<String> = ["cd", "pushd", "ls", "echo", "clear", "pwd"]

    /// True when every step of the command only shows text. Only the first stage of a pipeline counts — it
    /// produces the text (`npm test | tail` still reports test failures; `cat app.log | grep ERROR` doesn't).
    static func isViewer(_ command: String) -> Bool {
        let steps = command.replacingOccurrences(of: "&&", with: ";").replacingOccurrences(of: "||", with: ";")
            .split(separator: ";").map { $0.split(separator: "|").first.map(String.init) ?? "" }
        var sawViewer = false
        for step in steps {
            var words = step.split(whereSeparator: \.isWhitespace).map(String.init)
            // Prefixes that don't change what runs.
            while let w = words.first, ["sudo", "env", "time", "nohup", "command", "noglob"].contains(w) || (w.contains("=") && !w.hasPrefix("-")) {
                words.removeFirst()
            }
            guard let tool = words.first.map({ ($0 as NSString).lastPathComponent }) else { continue }
            let sub = words.dropFirst().first { !$0.hasPrefix("-") }
            if viewerTools.contains(tool) || sub.map({ viewerSubcommands.contains(tool + " " + $0) }) == true
                || (tool == "docker" && words.contains("logs")) {
                sawViewer = true
            } else if !neutralTools.contains(tool) {
                return false
            }
        }
        return sawViewer
    }
}

/// "About to send" contexts: chat / mail compose boxes, git commit messages.
enum SendGuard {
    static let messaging: Set<String> = [
        "com.tencent.xinWeChat", "com.tinyspeck.slackmacgap", "com.electron.lark", "com.bytedance.macos.feishu",
        "com.alibaba.DingTalkMac", "ru.keepcoder.Telegram", "com.hnc.Discord", "com.apple.MobileSMS",
        "net.whatsapp.WhatsApp", "com.microsoft.teams2", "com.tencent.WeWorkMac",
    ]
    static let mail: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
        "com.netease.macmail",
    ]

    static func appliesTo(_ bundleID: String) -> Bool { messaging.contains(bundleID) || mail.contains(bundleID) }

    static func isCompose(_ ctx: ScreenContext, minLength: Int = 12) -> Bool {
        guard let v = ctx.focusedValue, v.count >= minLength else { return false }
        let editable = ["AXTextArea", "AXTextField", "AXComboBox"].contains(ctx.focusedRole ?? "")
        if appliesTo(ctx.bundleID) && editable { return true }
        if let t = ctx.windowTitle, t.contains("COMMIT_EDITMSG") { return true }
        return false
    }
}

enum MeetingDetector {
    static let apps: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.cisco.webexmeetingsapp",
        "com.apple.FaceTime", "com.tencent.meeting", "com.tencent.wemeet",
    ]
    static let titleHints = ["Google Meet", "Zoom Meeting", "腾讯会议", "飞书会议", "Microsoft Teams 会议", "Meet - "]

    static func inMeeting(_ ctx: ScreenContext) -> Bool {
        if apps.contains(ctx.bundleID) { return true }
        guard let t = ctx.windowTitle else { return false }
        return titleHints.contains { t.contains($0) }
    }
}

/// Keyboard *timing* only (never key contents): typing bursts for the gate, pauses for pre-send checks.
@MainActor
final class ActivityMonitor {
    private var keyTimes: [TimeInterval] = []
    private var monitors: [Any] = []
    private(set) var lastKeyAt: TimeInterval = 0

    func start() {
        guard monitors.isEmpty else { return }
        let note: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.noteKey() }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: note) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { note($0); return $0 }) { monitors.append(m) }
    }

    func noteKey(at t: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastKeyAt = t
        keyTimes.append(t)
        keyTimes.removeAll { t - $0 > 5 }
    }

    func isTyping(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        keyTimes.filter { now - $0 <= 3 }.count >= 3
    }

    func secondsSinceKey(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval { now - lastKeyAt }

    /// Any input (mouse/keyboard) idle time, system-wide.
    static func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

/// The watcher's structured verdict.
struct WatcherDecision: Equatable, Sendable {
    /// Did the user act on the previous remark? (Implicit feedback — judged from the current screen.)
    enum Handled: String, Sendable { case yes, no, unclear }

    var speak: Bool
    var urgency: Urgency
    var line: String
    var topic: String
    var reason: String
    var needsDeepLook: Bool
    /// 1-based number of a recent remark (as listed in the prompt) this one is about; 0 = something new.
    var sameAs: Int = 0
    var prevHandled: Handled = .unclear
    /// What the model saw, written *before* deciding (a tiny reasoning step; logged, never spoken).
    var seen: String = ""
    /// Small talk only: a picture to go with the line (web photo query, or a drawing prompt).
    var image: ChatImageKind = .none
    var imageQuery: String = ""
    /// Tips only: how much this suggestion is worth, 1–5 (the tip gate's bar moves with the user's reactions).
    var value: Int = 0

    static func silent(prevHandled: Handled = .unclear, seen: String = "") -> WatcherDecision {
        WatcherDecision(speak: false, urgency: .low, line: "", topic: L10n.s("其他", "other"), reason: "", needsDeepLook: false,
                        prevHandled: prevHandled, seen: seen)
    }

    /// For the log / review: what it saw and why it spoke.
    var logReason: String {
        let sep = L10n.isEnglish ? " | " : "｜"
        return [seen.isEmpty ? nil : L10n.s("[看到] ", "[saw] ") + seen,
                reason.isEmpty ? nil : L10n.s("[理由] ", "[reason] ") + reason]
            .compactMap { $0 }.joined(separator: sep)
    }

    /// Small-talk variant: no urgency / prevHandled; optional picture fields come *before* `line`, because the
    /// stream parser stops reading once `line` is complete.
    static let companionSchemaJSON = #"""
    {"type":"object","additionalProperties":false,
     "required":["seen","speak","needsDeepLook","topic","sameAs","image","imageQuery","reason","line"],
     "properties":{
       "seen":{"type":"string"},
       "speak":{"type":"boolean"},
       "needsDeepLook":{"type":"boolean"},
       "topic":{"type":"string"},
       "sameAs":{"type":"integer"},
       "image":{"type":"string","enum":["none","web","generate"]},
       "imageQuery":{"type":"string"},
       "reason":{"type":"string"},
       "line":{"type":"string"}}}
    """#

    /// Tip variant (technical suggestions): `value` before `line` (the stream parser stops at `line`).
    static let tipSchemaJSON = #"""
    {"type":"object","additionalProperties":false,
     "required":["seen","speak","needsDeepLook","value","topic","sameAs","reason","line"],
     "properties":{
       "seen":{"type":"string"},
       "speak":{"type":"boolean"},
       "needsDeepLook":{"type":"boolean"},
       "value":{"type":"integer","minimum":0,"maximum":5},
       "topic":{"type":"string"},
       "sameAs":{"type":"integer"},
       "reason":{"type":"string"},
       "line":{"type":"string"}}}
    """#

    static let schemaJSON = #"""
    {"type":"object","additionalProperties":false,
     "required":["prevHandled","seen","speak","needsDeepLook","urgency","topic","sameAs","reason","line"],
     "properties":{
       "prevHandled":{"type":"string","enum":["yes","no","unclear"]},
       "seen":{"type":"string"},
       "speak":{"type":"boolean"},
       "needsDeepLook":{"type":"boolean"},
       "urgency":{"type":"string","enum":["low","medium","high"]},
       "topic":{"type":"string"},
       "sameAs":{"type":"integer"},
       "reason":{"type":"string"},
       "line":{"type":"string"}}}
    """#

    /// Lenient: tolerates code fences, prose around the JSON, string booleans, missing fields.
    static func parse(_ raw: String) -> WatcherDecision? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end,
              let obj = JSON.dict(String(raw[start...end])) else { return nil }
        func bool(_ k: String) -> Bool {
            if let b = obj[k] as? Bool { return b }
            if let s = obj[k] as? String { return ["true", "yes", "1"].contains(s.lowercased()) }
            if let n = obj[k] as? Int { return n != 0 }
            return false
        }
        func str(_ k: String) -> String { ((obj[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let line = str("line")
        let sameAs = (obj["sameAs"] as? Int) ?? Int(str("sameAs")) ?? 0
        let handled: Handled = (obj["prevHandled"] as? Bool).map { $0 ? .yes : .no }
            ?? Handled(rawValue: str("prevHandled").lowercased()) ?? .unclear
        return WatcherDecision(
            speak: bool("speak") && !line.isEmpty,
            urgency: Urgency(rawValue: str("urgency").lowercased()) ?? .low,
            line: line, topic: str("topic").isEmpty ? L10n.s("其他", "other") : str("topic"),
            reason: str("reason"), needsDeepLook: bool("needsDeepLook"),
            sameAs: max(0, sameAs), prevHandled: handled, seen: str("seen"),
            image: ChatImageKind(rawValue: str("image").lowercased()) ?? .none, imageQuery: str("imageQuery"),
            value: min(5, max(0, (obj["value"] as? Int) ?? Int(str("value")) ?? 0)))
    }
}

/// Incremental parse of a streaming watcher decision, so we can stop reading as soon as the outcome is
/// known: silent once `speak:false` and `needsDeepLook:false` have arrived; speaking once `line` is closed.
/// Relies on the prompt's field order (prevHandled, seen, speak, needsDeepLook, urgency, topic, sameAs, reason, line)
/// but works with any order (fields arriving after the early exit are simply lost).
struct WatcherStreamParser {
    private(set) var text = ""

    enum State: Equatable { case undecided, silent, remark(WatcherDecision) }

    private static func bool(_ key: String, in s: String) -> Bool? {
        guard let r = s.range(of: #""\#(key)"\s*:\s*"?(true|false)"#, options: .regularExpression) else { return nil }
        return s[r].hasSuffix("true")
    }

    private static func int(_ key: String, in s: String) -> Int? {
        guard let r = s.range(of: #""\#(key)"\s*:\s*"?\d+"#, options: .regularExpression) else { return nil }
        return Int(String(s[r].reversed().prefix(while: \.isNumber).reversed()))
    }

    /// Value of a *completed* JSON string field (closing quote seen), unescaped.
    private static func string(_ key: String, in s: String) -> String? {
        guard let r = s.range(of: #""\#(key)"\s*:\s*"((?:[^"\\]|\\.)*)""#, options: .regularExpression) else { return nil }
        let match = String(s[r])
        guard let colon = match.firstIndex(of: ":") else { return nil }
        let literal = match[match.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return (try? JSONSerialization.jsonObject(with: Data(literal.utf8), options: .fragmentsAllowed)) as? String
    }

    var seen: String { Self.string("seen", in: text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    var prevHandled: WatcherDecision.Handled {
        if let b = Self.bool("prevHandled", in: text) { return b ? .yes : .no }
        return Self.string("prevHandled", in: text).flatMap { WatcherDecision.Handled(rawValue: $0.lowercased()) } ?? .unclear
    }

    mutating func feed(_ chunk: String) -> State {
        text += chunk
        guard let speak = Self.bool("speak", in: text) else { return .undecided }
        guard let deep = Self.bool("needsDeepLook", in: text) else { return .undecided }
        if !speak { return deep ? .undecided : .silent }   // a deep look wants the full answer + escalation
        guard let line = Self.string("line", in: text) else { return .undecided }
        let line2 = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line2.isEmpty else { return .silent }
        let urgency = Self.string("urgency", in: text).flatMap { Urgency(rawValue: $0.lowercased()) } ?? .low
        let topic = Self.string("topic", in: text).flatMap { $0.isEmpty ? nil : $0 } ?? L10n.s("其他", "other")
        return .remark(WatcherDecision(speak: true, urgency: urgency, line: line2, topic: topic,
                                       reason: Self.string("reason", in: text) ?? "", needsDeepLook: deep,
                                       sameAs: Self.int("sameAs", in: text) ?? 0, prevHandled: prevHandled, seen: seen,
                                       image: Self.string("image", in: text).flatMap { ChatImageKind(rawValue: $0.lowercased()) } ?? .none,
                                       imageQuery: Self.string("imageQuery", in: text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                       value: min(5, max(0, Self.int("value", in: text) ?? 0))))
    }
}

/// Once-a-day "today's most important thing" prompt.
enum DailyGoal {
    static func isFromToday(_ url: URL, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else {
            return false
        }
        return calendar.isDate(m, inSameDayAs: now)
    }

    /// Mornings in a row without an answer before she stops asking every day.
    static let giveUpAfter = 3
    /// Once given up, ask again at most this often (in case things changed).
    static let retryDays = 7

    /// Ask after 5:00, once per day, only if today's goal isn't written yet — and stop pestering someone who keeps not
    /// answering: after `giveUpAfter` unanswered mornings, only once every `retryDays` until they answer again (or a
    /// goal turns up some other way, e.g. said in a chat). No setting.
    static func shouldAsk(now: Date, lastAskedDay: String?, goalWrittenToday: Bool, unanswered: Int = 0,
                          calendar: Calendar = .current) -> Bool {
        guard !goalWrittenToday, calendar.component(.hour, from: now) >= 5 else { return false }
        guard lastAskedDay != dayKey(now, calendar: calendar) else { return false }
        if unanswered >= giveUpAfter, let last = lastAskedDay.flatMap({ date($0, calendar: calendar) }),
           let days = calendar.dateComponents([.day], from: last, to: calendar.startOfDay(for: now)).day, days < retryDays {
            return false
        }
        return true
    }

    /// The unanswered streak after the last question (`lastAskedDay`) has had its day: answered = a goal was written that
    /// day; a goal written later (from a chat) also resets it. `checkedDay` makes it count each question once.
    static func unanswered(current: Int, lastAskedDay: String?, checkedDay: String?, goalDay: String?) -> (count: Int, checked: String?) {
        var n = current
        var checked = checkedDay
        if let asked = lastAskedDay, checkedDay != asked {
            n = goalDay == asked ? 0 : n + 1
            checked = asked
        }
        if let g = goalDay, let asked = lastAskedDay, g > asked { n = 0 }
        return (n, checked)
    }

    /// Day the file was last written ("yyyy-MM-dd"), nil if missing.
    static func modifiedDay(_ url: URL, calendar: Calendar = .current) -> String? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date).map { dayKey($0, calendar: calendar) }
    }

    static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    static func dayKey(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}
