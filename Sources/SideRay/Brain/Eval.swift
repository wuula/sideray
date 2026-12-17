import Foundation

// Fixed regression suite for everything whose quality depends on the model: proactive judgment, small talk,
// memory extraction. Cases live in evals/cases/*.json; `SideRay --eval` runs them against any configured model
// and scores the outcome the app would act on (after deep look and the repeat guard).
// The gate's budget/cooldown is runtime state and deliberately not part of the score.
// Pure parts here (decoding, scoring, summary) are unit-tested; I/O lives in App/EvalRunner.swift.

struct EvalCase: Decodable, Sendable, Equatable {
    enum Kind: String, Decodable, Sendable { case watch, chat, tip, memory }

    var id: String
    var kind: Kind
    var note: String?
    var tags: [String]?
    /// watch / chat: same syntax as `--watch-once` (keyframe | heartbeat | error:<text> | send:<text> | chat:back…).
    var trigger: String?
    /// Local time the scene happens at, "yyyy-MM-dd HH:mm" (default: now).
    var time: String?
    var context: Context?
    /// Rendered into a mock screenshot (keeps cases as diffable text).
    var screen: Screen?
    /// A real screenshot instead, path relative to the case file.
    var image: String?
    /// Written to the case's own memory dir as today.md / profile.md.
    var goal: String?
    var profile: String?
    /// "Said this 2 minutes ago, no reaction yet" (tests sameAs and prevHandled).
    var prev: String?
    /// Small talk: facts shown as retrieved memory, "kind:text" (kind = life/plan/person/interest/preference/mood).
    var memories: [String]?
    /// Memory extraction material: [[user, assistant], …] or one day of window-title summary.
    var conversation: [[String]]?
    var browsing: String?
    var existing: [Fact]?
    var expect: Expect

    struct Context: Decodable, Sendable, Equatable {
        var app: String
        var bundleID: String?
        var title: String?
        var url: String?
        var focusedRole: String?
        var focused: String?
        var selected: String?
        var journal: [JournalItem]?
    }

    struct JournalItem: Decodable, Sendable, Equatable {
        var ago: Int          // minutes before `time`
        var app: String
        var title: String?
        /// Optional, only used to tell leisure content apart (LeisureClassifier).
        var bundleID: String?
        var url: String?
    }

    struct Screen: Decodable, Sendable, Equatable {
        var title: String?
        var url: String?
        /// A yellow info bar under the toolbar ("Chrome 正受到自动测试软件的控制").
        var banner: String?
        var dark: Bool?
        var mono: Bool?
        /// Prefix "~r " / "~g " / "~y " / "~d " colors a line red / green / yellow / dim; "~b " makes it bold.
        var lines: [String]
    }

    struct Fact: Decodable, Sendable, Equatable {
        var id: String
        var kind: String
        var text: String
    }

    struct Expect: Decodable, Sendable, Equatable {
        init() {}
        // watch / chat
        var speak: Bool?
        /// Every pattern must match the spoken line (case-insensitive regex).
        var say: [String]?
        /// No pattern may match the spoken line.
        var avoid: [String]?
        var minUrgency: Urgency?
        var maxUrgency: Urgency?
        var prevHandled: String?
        /// Small talk picture: none | web | generate | any.
        var image: String?
        // memory
        /// Every pattern must match some added or updated text.
        var add: [String]?
        /// Every entry ("yyyy-MM-dd", alternatives with "|") must be the `until` of some add/update.
        var until: [String]?
        /// id → pattern the updated text must match.
        var update: [String: String]?
        var remove: [String]?
        /// ids that must be removed *or* updated (either is a fine way to retire an outdated fact).
        var replace: [String]?
        /// ids that must survive (not removed).
        var keep: [String]?
        /// No added/updated text may match (privacy: "绝对不记").
        var forbid: [String]?
        var maxAdds: Int?
        var maxUpdates: Int?
    }

    var isMemory: Bool { kind == .memory }

    /// Decodable silently ignores unknown keys, so a typo ("sya") would quietly disable a check. Kept in sync
    /// with the properties above (a unit test decodes a case using every key).
    static let knownKeys: Set<String> = ["id", "kind", "note", "tags", "trigger", "time", "context", "screen", "image", "goal",
                                         "profile", "prev", "memories", "conversation", "browsing", "existing", "expect"]
    static let knownExpectKeys: Set<String> = ["speak", "say", "avoid", "minUrgency", "maxUrgency", "prevHandled", "image",
                                               "add", "until", "update", "remove", "replace", "keep", "forbid", "maxAdds", "maxUpdates"]
    static let knownContextKeys: Set<String> = ["app", "bundleID", "title", "url", "focusedRole", "focused", "selected", "journal"]
    static let knownScreenKeys: Set<String> = ["title", "url", "banner", "dark", "mono", "lines"]
    static let knownJournalKeys: Set<String> = ["ago", "app", "title", "bundleID", "url"]

    /// Unknown keys in one raw case object, as "expect.sya" etc.
    static func unknownKeys(_ obj: [String: Any]) -> [String] {
        var out = obj.keys.filter { !knownKeys.contains($0) }
        for (field, known) in [("expect", knownExpectKeys), ("context", knownContextKeys), ("screen", knownScreenKeys)] {
            if let sub = obj[field] as? [String: Any] { out += sub.keys.filter { !known.contains($0) }.map { "\(field).\($0)" } }
        }
        for item in (obj["context"] as? [String: Any])?["journal"] as? [[String: Any]] ?? [] {
            out += item.keys.filter { !knownJournalKeys.contains($0) }.map { "context.journal.\($0)" }
        }
        return out.sorted()
    }

    /// Problems that make a case meaningless (nothing would be checked, or the wrong material for its kind).
    var problems: [String] {
        var p: [String] = []
        switch kind {
        case .memory:
            if conversation == nil && browsing == nil { p.append("记忆用例需要 conversation 或 browsing") }
        case .watch, .chat, .tip:
            if context == nil { p.append("需要 context") }
            if kind == .chat, let t = trigger, !t.hasPrefix("chat") { p.append("闲聊用例的 trigger 要以 chat 开头") }
            if kind == .tip, let t = trigger, !t.hasPrefix("tip") { p.append("建议用例的 trigger 要以 tip 开头") }
        }
        if expect == Expect() { p.append("expect 是空的，什么都不检查") }
        return p
    }
}

enum EvalFailure: String, Sendable, Equatable, CaseIterable {
    case falseAlarm = "误开口"
    case miss = "漏说"
    case content = "内容不符"
    case forbidden = "记了不该记的"
    case error = "出错"
}

struct EvalOutcome: Sendable, Equatable {
    var failure: EvalFailure?
    var detail: String
    var passed: Bool { failure == nil }

    static let pass = EvalOutcome(failure: nil, detail: "")
    static func fail(_ f: EvalFailure, _ detail: String) -> EvalOutcome { EvalOutcome(failure: f, detail: detail) }
}

enum EvalScoring {
    static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text.localizedCaseInsensitiveContains(pattern)
        }
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Score a proactive / small-talk decision (nil = no parsable answer).
    static func score(_ d: WatcherDecision?, _ e: EvalCase.Expect) -> EvalOutcome {
        guard let d else { return .fail(.error, "无法解析") }
        if let want = e.speak, want != d.speak {
            return want ? .fail(.miss, d.seen.isEmpty ? "沉默" : "沉默（看到：\(d.seen)）")
                        : .fail(.falseAlarm, "「\(d.line)」")
        }
        if let p = e.prevHandled, p != d.prevHandled.rawValue {
            return .fail(.content, "prevHandled=\(d.prevHandled.rawValue)，应为 \(p)")
        }
        guard d.speak else { return .pass }
        var problems: [String] = []
        for p in e.say ?? [] where !matches(p, d.line) { problems.append("没提到 /\(p)/") }
        for p in e.avoid ?? [] where matches(p, d.line) { problems.append("不该说 /\(p)/") }
        if let lo = e.minUrgency, d.urgency < lo { problems.append("紧急度 \(d.urgency.rawValue) < \(lo.rawValue)") }
        if let hi = e.maxUrgency, d.urgency > hi { problems.append("紧急度 \(d.urgency.rawValue) > \(hi.rawValue)") }
        if let img = e.image, img != "any", img != d.image.rawValue { problems.append("配图 \(d.image.rawValue)，应为 \(img)") }
        return problems.isEmpty ? .pass : .fail(.content, problems.joined(separator: "；") + "：「\(d.line)」")
    }

    /// Score one memory extraction run (nil = no parsable answer).
    static func score(_ ops: MemoryOps?, _ e: EvalCase.Expect, calendar: Calendar = .current) -> EvalOutcome {
        guard let ops else { return .fail(.error, "无法解析") }
        let texts = ops.add.map(\.text) + ops.update.map(\.text)
        let all = texts.joined(separator: " / ")
        for p in e.forbid ?? [] {
            if let t = texts.first(where: { matches(p, $0) }) { return .fail(.forbidden, "/\(p)/：「\(t)」") }
        }
        var problems: [String] = []
        for p in e.add ?? [] where !texts.contains(where: { matches(p, $0) }) { problems.append("没记 /\(p)/") }
        let untils = Set((ops.add.compactMap(\.until) + ops.update.compactMap(\.until)).map { DailyGoal.dayKey($0, calendar: calendar) })
        for d in e.until ?? [] where untils.isDisjoint(with: d.split(separator: "|").map(String.init)) {
            problems.append("没有截止 \(d)（有：\(untils.sorted().joined(separator: ",").ifEmpty("无"))）")
        }
        for (id, p) in (e.update ?? [:]).sorted(by: { $0.key < $1.key }) {
            if let u = ops.update.first(where: { $0.id == id }) {
                if !matches(p, u.text) { problems.append("\(id) 更新成了「\(u.text)」") }
            } else {
                problems.append("没更新 \(id)")
            }
        }
        for id in e.remove ?? [] where !ops.remove.contains(id) { problems.append("没删 \(id)") }
        for id in e.replace ?? [] where !ops.remove.contains(id) && !ops.update.contains(where: { $0.id == id }) {
            problems.append("\(id) 没删也没更新")
        }
        for id in e.keep ?? [] where ops.remove.contains(id) { problems.append("误删 \(id)") }
        if let m = e.maxAdds, ops.add.count > m { problems.append("新增 \(ops.add.count) 条 > \(m)") }
        if let m = e.maxUpdates, ops.update.count > m { problems.append("更新 \(ops.update.count) 条 > \(m)") }
        return problems.isEmpty ? .pass : .fail(.content, problems.joined(separator: "；") + "（\(ops.summary)：\(all)）")
    }

    /// "kind:text" → a fact for the small-talk memory block.
    static func fact(_ spec: String, index: Int, now: Date) -> MemoryFact {
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        let kind = parts.count == 2 ? MemoryFact.Kind(rawValue: parts[0]) : nil
        let text = kind == nil ? spec : parts[1]
        return MemoryFact(id: "m\(index)", kind: kind ?? .life, text: text, source: .chat,
                          createdAt: now, updatedAt: now, expiresAt: nil)
    }

    /// The case's current work stretch, mirroring FocusTracker: leisure now → 0; "back" → 0 (being away ended
    /// the stretch); otherwise the journal counts back through consecutive non-leisure entries, assuming the
    /// user was active in between (cases describe continuous work that way).
    static func workedFor(_ c: EvalCase.Context?, trigger: WatchTrigger) -> TimeInterval {
        guard let c, !LeisureClassifier.isLeisure(bundleID: c.bundleID ?? "", url: c.url) else { return 0 }
        if case .chat(.back) = trigger { return 0 }
        var start = 0
        for j in (c.journal ?? []).sorted(by: { $0.ago < $1.ago }) {
            if LeisureClassifier.isLeisure(bundleID: j.bundleID ?? "", url: j.url) { break }
            start = max(start, j.ago)
        }
        return TimeInterval(start * 60)
    }

    static func parseTime(_ s: String?, calendar: Calendar = .current) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)
    }
}

/// One scored run of one case.
struct EvalResult: Sendable {
    var caseID: String
    var kind: EvalCase.Kind
    var run: Int
    var outcome: EvalOutcome
    /// The fast model alone (before deep look / repeat guard); nil for memory cases.
    var firstPass: EvalOutcome?
    /// Fast model latency (memory: the whole extraction).
    var ms: Int
    /// What it would have said (or "沉默"), plus pipeline notes ("深看", "重复拦截"…).
    var said: String
    var notes: [String] = []
    /// False when code decided without asking any model (e.g. ErrorRadar didn't fire) — kept out of latency stats.
    var calledModel = true
}

struct EvalSummary: Sendable, Equatable {
    var total = 0
    var passed = 0
    var firstPassTotal = 0
    var firstPassPassed = 0
    var byKind: [EvalCase.Kind: (Int, Int)] = [:]
    var byFailure: [EvalFailure: Int] = [:]
    var p50 = 0
    var p90 = 0

    static func == (a: EvalSummary, b: EvalSummary) -> Bool {
        a.total == b.total && a.passed == b.passed && a.firstPassTotal == b.firstPassTotal
            && a.firstPassPassed == b.firstPassPassed && a.byFailure == b.byFailure && a.p50 == b.p50 && a.p90 == b.p90
            && a.byKind.mapValues { [$0.0, $0.1] } == b.byKind.mapValues { [$0.0, $0.1] }
    }

    init(_ results: [EvalResult]) {
        total = results.count
        passed = results.filter(\.outcome.passed).count
        let firsts = results.compactMap(\.firstPass)
        firstPassTotal = firsts.count
        firstPassPassed = firsts.filter(\.passed).count
        for r in results {
            var k = byKind[r.kind] ?? (0, 0)
            k.1 += 1
            if r.outcome.passed { k.0 += 1 }
            byKind[r.kind] = k
            if let f = r.outcome.failure { byFailure[f, default: 0] += 1 }
        }
        // Latency of the per-decision model call (what the user waits for); memory runs are background work.
        let ms = results.filter { $0.kind != .memory && $0.calledModel && $0.outcome.failure != .error }.map(\.ms).sorted()
        p50 = Self.percentile(ms, 0.5)
        p90 = Self.percentile(ms, 0.9)
    }

    static func percentile(_ sorted: [Int], _ p: Double) -> Int {
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    static func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : "\(Int((Double(a) / Double(b) * 100).rounded()))%" }

    var text: String {
        var s = "通过 \(passed)/\(total)（\(Self.pct(passed, total))）"
        let labels: [(EvalCase.Kind, String)] = [(.watch, "提醒"), (.chat, "闲聊"), (.tip, "建议"), (.memory, "记忆")]
        let parts = labels.compactMap { k, l in byKind[k].map { "\(l) \($0.0)/\($0.1)" } }
        if !parts.isEmpty { s += "  " + parts.joined(separator: "  ") }
        let fails = EvalFailure.allCases.compactMap { f in byFailure[f].map { "\(f.rawValue) \($0)" } }
        if !fails.isEmpty { s += "\n  失败：" + fails.joined(separator: "  ") }
        if firstPassTotal > 0 {
            s += "\n  只看初判（不含深看、重复拦截）：\(firstPassPassed)/\(firstPassTotal)（\(Self.pct(firstPassPassed, firstPassTotal))）"
        }
        if p50 > 0 { s += "\n  判断耗时 p50 \(p50)ms  p90 \(p90)ms" }
        return s
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

extension WatchTrigger {
    /// `--watch-once` / eval case syntax: keyframe | heartbeat | error:<text> | send:<text> | chat[:back|break|switch|ambient] | tip[:pause|stuck].
    static func parseCLI(_ raw: String) -> WatchTrigger {
        if raw.hasPrefix("error:") { return .errorText(String(raw.dropFirst(6))) }
        if raw.hasPrefix("send:") { return .preSend(String(raw.dropFirst(5))) }
        if raw == "keyframe" { return .keyframe }
        if raw == "app" || raw == "app_settled" { return .appSettled }
        if raw.hasPrefix("chat") {
            switch raw.dropFirst(4).drop(while: { $0 == ":" }) {
            case "back": return .chat(.back(minutes: 25))
            case "break": return .chat(.breakAfterFocus(app: "Xcode", minutes: 60))
            case "switch": return .chat(.switched(from: "Xcode", to: "Safari"))
            default: return .chat(.ambient)
            }
        }
        if raw.hasPrefix("tip") {
            return raw.hasSuffix("stuck") ? .tip(.stuck) : .tip(.pause(app: "Code"))
        }
        return .heartbeat
    }
}
