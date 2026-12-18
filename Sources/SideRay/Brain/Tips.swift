import Foundation

// Tips: the "tech-savvy friend looking over your shoulder" — better approaches, pitfalls, recommendations.
// Separate from reminders (errors/risks, strict) and small talk (friendly chat): own moments, prompt and gate.
// No user-facing frequency setting: how often she speaks follows from how valuable the tip is and how the
// user has been reacting (TipGate.requiredValue). Pure value types (time injected) → unit-tested.

/// Why this moment might be good for a tip.
enum TipReason: Equatable, Sendable {
    /// Was typing in a work app, stopped for a bit — reading or thinking about what's on screen.
    case pause(app: String)
    /// Going back and forth between code/terminal and search/docs/AI chat — probably stuck on something.
    case stuck

    var name: String {
        switch self {
        case .pause: "pause"
        case .stuck: "stuck"
        }
    }

    var describe: String {
        switch self {
        case .pause(let app):
            L10n.s(
                "建议时机：用户刚在「\(app)」里停下手（十几秒没打字），正在看或在想。看看屏幕上有没有值得一提的更好做法或隐患。",
                "Tip moment: the user just paused in \"\(app)\" (no typing for a dozen seconds), reading or thinking. See if there's a better approach or a pitfall worth pointing out."
            )
        case .stuck:
            L10n.s(
                "建议时机：用户最近十分钟在写代码/终端和搜索、文档、AI 对话之间来回切了好几次，像是卡在某个问题上、在找办法。能直接给出具体方案就说。",
                "Tip moment: in the last ten minutes the user bounced between code/terminal and search, docs, or AI chat several times — probably stuck and looking for a way. If you can give a concrete solution, say it."
            )
        }
    }
}

/// Timing constants for tip moments.
enum TipMoments {
    /// Typed within this long before the screen settled → a pause can follow.
    static let typedWithin: TimeInterval = 90
    /// No key for this long (but still at the computer, same app) = a pause.
    static let pauseSeconds: TimeInterval = 12
    /// At most one pause check per this long (the gate's own floor is longer).
    static let pauseRecheck: TimeInterval = 90
    static let stuckSettleSeconds: Double = 4
}

/// Code-level rules for tips. The bar (minimum `value`) rises right after a tip and with recent Esc presses,
/// and drops when the user took a recent tip up — so frequency adapts instead of being a setting.
struct TipGate {
    /// Explicit user pace shift (-2 = much more active … +2 = much quieter).
    var paceOffset = 0
    private(set) var shownAt: [Date] = []
    private(set) var dismissedAt: [Date] = []
    private(set) var acceptedAt: [Date] = []
    private(set) var dismissedTopics: [(topic: String, at: Date)] = []

    static let baseValue = 3
    /// Anti-burst floor between two tips, and after any other remark.
    static let minGap: TimeInterval = 120
    static let afterRemarkGap: TimeInterval = 60
    /// Safety net only — the value bar is what normally paces her.
    static let hourlyCap = 12
    /// A tip shown this recently → the next one must be worth more.
    static let recentWindow: TimeInterval = 600
    static let dismissMemory: TimeInterval = 7200
    static let acceptMemory: TimeInterval = 3600
    /// Esc on a tip topic → that topic stays quiet this long.
    static let topicQuiet: TimeInterval = 86400

    /// Recently accepted ≥2 tips without a newer dismissal → the user clearly welcomes tips right now.
    private func isWarm(now: Date) -> Bool {
        let lastDismiss = dismissedAt.filter { now.timeIntervalSince($0) < Self.dismissMemory }.max()
        let recentAccepted = acceptedAt.filter { t in
            now.timeIntervalSince(t) < Self.acceptMemory && (lastDismiss.map { t > $0 } ?? true)
        }
        return recentAccepted.count >= 2
    }

    func effectiveMinGap(now: Date = Date()) -> TimeInterval {
        if paceOffset > 0 { return Self.minGap * Double(1 + paceOffset) }
        if paceOffset < 0 || isWarm(now: now) { return 60 }
        return Self.minGap
    }

    var effectiveHourlyCap: Int {
        if paceOffset < 0 { return Self.hourlyCap + (-paceOffset) * 6 }
        if paceOffset > 0 { return max(4, Self.hourlyCap - paceOffset * 4) }
        return Self.hourlyCap
    }

    /// Minimum `value` (1–5) a tip needs right now.
    func requiredValue(now: Date = Date()) -> Int {
        var r = Self.baseValue
        let warm = isWarm(now: now)
        if (!warm && paceOffset == 0) || paceOffset > 0, let last = shownAt.last, now.timeIntervalSince(last) < Self.recentWindow { r += 1 }
        r += min(2, dismissedAt.filter { now.timeIntervalSince($0) < Self.dismissMemory }.count)
        if let a = acceptedAt.last, now.timeIntervalSince(a) < Self.acceptMemory,
           dismissedAt.last.map({ $0 < a }) ?? true {
            r -= 1
        }
        r += paceOffset
        return min(5, max(2, r))
    }

    func evaluate(value: Int, topic: String, situation s: InterruptGate.Situation, lastAnyRemark: Date?,
                  now: Date = Date()) -> InterruptGate.Verdict {
        if s.userBusy { return .block("user busy") }
        if s.inMeeting { return .block("in meeting") }
        if s.isFullscreen { return .block("fullscreen") }
        if s.isTyping { return .block("typing") }
        if dismissedTopics.contains(where: { GateTopic.same($0.topic, topic) && now.timeIntervalSince($0.at) < Self.topicQuiet }) {
            return .block("tip topic dismissed")
        }
        if let last = lastAnyRemark, now.timeIntervalSince(last) < Self.afterRemarkGap { return .block("just spoke") }
        if let last = shownAt.last, now.timeIntervalSince(last) < effectiveMinGap(now: now) { return .block("tip gap") }
        let cap = effectiveHourlyCap
        if shownAt.filter({ now.timeIntervalSince($0) < 3600 }).count >= cap {
            return .block("hourly tip cap \(cap)")
        }
        let need = requiredValue(now: now)
        if value < need { return .block("value \(value) < \(need)") }
        return .allow
    }

    /// Before paying for a call: could a top-value tip get through right now?
    func couldAllow(situation: InterruptGate.Situation, lastAnyRemark: Date?, now: Date = Date()) -> Bool {
        evaluate(value: 5, topic: "\u{0}probe", situation: situation, lastAnyRemark: lastAnyRemark, now: now).allowed
    }

    mutating func recordShown(at now: Date = Date()) {
        shownAt.append(now)
        shownAt.removeAll { now.timeIntervalSince($0) > 3600 }
    }

    mutating func record(_ reaction: Reaction, topic: String, at now: Date = Date()) {
        switch reaction {
        case .accepted: acceptedAt.append(now)
        case .ignored: break   // no reply while working usually means "busy", not "wrong"
        case .dismissed, .muted:
            dismissedAt.append(now)
            dismissedTopics.append((topic, now))
        }
        acceptedAt.removeAll { now.timeIntervalSince($0) > Self.acceptMemory }
        dismissedAt.removeAll { now.timeIntervalSince($0) > Self.dismissMemory }
        dismissedTopics.removeAll { now.timeIntervalSince($0.at) > Self.topicQuiet }
    }

    /// Rebuild from the log after a restart (records in any order).
    mutating func restore(_ records: [InterventionLog.Record], now: Date = Date()) {
        for r in records.sorted(by: { $0.ts < $1.ts }) where WatchTrigger.isTipName(r.trigger) && r.speak && r.gate == "allowed" {
            if now.timeIntervalSince(r.ts) < 3600 { shownAt.append(r.ts) }
            if let reaction = r.reaction.flatMap(Reaction.init(rawValue:)) { record(reaction, topic: r.topic ?? "", at: r.ts) }
        }
        acceptedAt.removeAll { now.timeIntervalSince($0) > Self.acceptMemory }
        dismissedAt.removeAll { now.timeIntervalSince($0) > Self.dismissMemory }
        dismissedTopics.removeAll { now.timeIntervalSince($0.at) > Self.topicQuiet }
    }
}

/// "Stuck" = bouncing between code/terminal and lookup pages (search, Q&A, docs, AI chat). Fed on context
/// changes only (event-driven); other apps in between don't break the pattern.
struct StuckDetector {
    enum Place: Equatable { case code, lookup, other }

    static let window: TimeInterval = 600
    /// Code→lookup and lookup→code hops in the window (5 ≈ two and a half round trips).
    static let minHops = 5
    static let cooldown: TimeInterval = 900

    private(set) var hops: [Date] = []
    private var last: Place = .other
    private var firedAt: Date = .distantPast

    mutating func note(_ p: Place, at now: Date) -> Bool {
        guard p != .other else { return false }
        defer { last = p }
        guard last != .other, p != last else { return false }
        hops.append(now)
        hops.removeAll { now.timeIntervalSince($0) > Self.window }
        guard hops.count >= Self.minHops, now.timeIntervalSince(firedAt) >= Self.cooldown else { return false }
        firedAt = now
        hops.removeAll()
        return true
    }

    static let lookupHosts = [
        "stackoverflow.com", "stackexchange.com", "superuser.com", "serverfault.com", "developer.mozilla.org",
        "readthedocs.io", "readthedocs.org", "devdocs.io", "pkg.go.dev", "docs.rs", "npmjs.com", "pypi.org",
        "chatgpt.com", "chat.openai.com", "claude.ai", "chat.deepseek.com", "gemini.google.com", "perplexity.ai",
        "kimi.com", "kimi.moonshot.cn", "doubao.com", "poe.com", "csdn.net", "juejin.cn", "segmentfault.com", "cnblogs.com",
    ]

    static func place(bundleID: String, url: String?) -> Place {
        if ErrorRadar.appliesTo(bundleID) { return .code }
        guard Browsers.isBrowser(bundleID), let u = url.flatMap(URL.init(string:)), let host = u.host?.lowercased() else {
            return .other
        }
        let path = u.path.lowercased()
        if lookupHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return .lookup }
        if host.hasPrefix("docs.") || host.hasPrefix("developer.") || host.hasPrefix("dev.") { return .lookup }
        if (host.hasSuffix("google.com") || host.hasSuffix("bing.com")) && path.hasPrefix("/search") { return .lookup }
        if host.hasSuffix("baidu.com") && path.hasPrefix("/s") { return .lookup }
        if host.hasSuffix("duckduckgo.com") { return .lookup }
        if host == "github.com", ["/issues", "/discussions", "/search", "/pull"].contains(where: path.contains) { return .lookup }
        return .other
    }
}
