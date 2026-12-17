import Foundation

// Friend mode: small talk at natural moments. Pure value types (time injected) → unit-tested.
// Design follows companion-app community feedback: memory/continuity and restraint are what people
// value; unprompted generic check-ins, judging, clinginess and engagement bait are what they hate.

/// Why this moment might be good for a word.
enum ChatReason: Equatable, Sendable {
    /// No input for a while, now active again.
    case back(minutes: Int)
    /// Long stretch of work in `app`, just switched to something leisurely.
    case breakAfterFocus(app: String, minutes: Int)
    /// Randomized moment with no particular event.
    case ambient

    var name: String {
        switch self {
        case .back: "back"
        case .breakAfterFocus: "break"
        case .ambient: "ambient"
        }
    }

    var describe: String {
        switch self {
        case .back(let m):
            L10n.s(
                "闲聊时机：用户大约 \(m) 分钟没有操作电脑（可能离开了，也可能在看视频或想事情），刚开始操作。",
                "Small-talk moment: the user was idle for about \(m) minutes (may have stepped away, watched something, or been thinking) and just became active again."
            )
        case .breakAfterFocus(let app, let m):
            L10n.s(
                "闲聊时机：用户在「\(app)」等工作里连续忙了大约 \(m) 分钟，刚切到轻松的内容，可能在歇口气。",
                "Small-talk moment: after about \(m) minutes of steady work (in \"\(app)\" etc.), the user just switched to something leisurely for a breather."
            )
        case .ambient:
            L10n.s(
                "闲聊时机：没有特别的事件，这是一个随机的搭话机会。",
                "Small-talk moment: no specific trigger — just an occasional ambient opportunity."
            )
        }
    }
}

/// Code-level rules for small talk, separate from the reminder gate (own budget, own backoff).
struct CompanionGate {
    var config: CompanionConfig
    private(set) var spokenAt: [Date] = []
    /// Consecutive "not welcome" signals (ignored = 1, dismissed = 2); engagement resets it.
    private(set) var streak = 0
    /// "闭嘴" on a small-talk remark → no more small talk that day.
    private(set) var mutedDay: String?

    static let maxBackoffDoublings = 3
    /// Don't chat right after any other remark.
    static let afterRemarkGap: TimeInterval = 300
    /// This long in work without a break or leisure content = in flow; small talk would be an interruption
    /// (Clippy's lesson). "Back" and "break" moments come right after such a stretch ends, so they're unaffected.
    static let deepWorkMinutes: Double = 20

    /// Shared with `--eval` (the one context rule that needs no runtime state).
    static func deepWorkBlock(workedFor: TimeInterval) -> String? {
        workedFor >= deepWorkMinutes * 60 ? "deep work \(Int(workedFor / 60))m" : nil
    }

    init(config: CompanionConfig) { self.config = config }

    /// Current minimum gap since the last small-talk remark (base × 2^streak, capped).
    var currentGap: TimeInterval {
        config.minGapMinutes * 60 * pow(2, Double(min(streak, Self.maxBackoffDoublings)))
    }

    /// `workedFor`: length of the current work stretch (`FocusTracker.workedFor`).
    func evaluate(situation s: InterruptGate.Situation, lastAnyRemark: Date?, workedFor: TimeInterval = 0, now: Date = Date(),
                  calendar: Calendar = .current) -> InterruptGate.Verdict {
        if !config.enabled { return .block("companion off") }
        if mutedDay == DailyGoal.dayKey(now, calendar: calendar) { return .block("small talk muted today") }
        if Self.inQuietHours(now, start: config.quietStart, end: config.quietEnd, calendar: calendar) {
            return .block("quiet hours")
        }
        if s.userBusy { return .block("user busy") }
        if s.inMeeting { return .block("in meeting") }
        if s.isFullscreen { return .block("fullscreen") }
        if s.isTyping { return .block("typing") }
        if let why = Self.deepWorkBlock(workedFor: workedFor) { return .block(why) }
        if let last = lastAnyRemark, now.timeIntervalSince(last) < Self.afterRemarkGap { return .block("just spoke") }
        if let last = spokenAt.last, now.timeIntervalSince(last) < currentGap {
            return .block("chat gap \(Int(currentGap / 60))m")
        }
        let today = spokenAt.filter { calendar.isDate($0, inSameDayAs: now) }.count
        if today >= config.maxPerDay { return .block("daily chat budget \(config.maxPerDay) used") }
        return .allow
    }

    mutating func recordSpoken(at now: Date = Date()) {
        spokenAt.append(now)
        spokenAt.removeAll { now.timeIntervalSince($0) > 86400 * 2 }
    }

    mutating func record(_ reaction: Reaction, at now: Date = Date(), calendar: Calendar = .current) {
        switch reaction {
        case .accepted: streak = 0
        case .ignored: streak += 1
        case .dismissed: streak += 2
        case .muted:
            streak += 2
            mutedDay = DailyGoal.dayKey(now, calendar: calendar)
        }
    }

    /// Rebuild state from the log after a restart (records in any order).
    mutating func restore(_ records: [InterventionLog.Record], calendar: Calendar = .current) {
        for r in records.sorted(by: { $0.ts < $1.ts }) where WatchTrigger.isChatName(r.trigger) && r.speak && r.gate == "allowed" {
            recordSpoken(at: r.ts)
            if let reaction = r.reaction.flatMap(Reaction.init(rawValue:)) { record(reaction, at: r.ts, calendar: calendar) }
        }
    }

    /// "HH:mm" window, may wrap midnight (23:00–09:00). Malformed / missing → never quiet.
    static func inQuietHours(_ now: Date, start: String?, end: String?, calendar: Calendar = .current) -> Bool {
        guard let s = start.flatMap(minutes), let e = end.flatMap(minutes), s != e else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return s < e ? (m >= s && m < e) : (m >= s || m < e)
    }

    private static func minutes(_ hhmm: String) -> Int? {
        let p = hhmm.split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }
}

/// Detects "back after being away" and "break after a long focus" from sparse activity samples.
/// Fed on events only (context changes, keyframes, screen wake) — no polling.
struct FocusTracker {
    private(set) var lastInputAt: Date?
    private(set) var workSince: Date?
    private(set) var workApp = ""
    private var wasLeisure = false

    /// How long the current stretch of work has lasted (0 on leisure content, or before any activity was seen).
    func workedFor(now: Date) -> TimeInterval {
        guard !wasLeisure, let since = workSince else { return 0 }
        return max(0, now.timeIntervalSince(since))
    }

    /// `inputAt` = time of the latest user input (now − system idle time).
    mutating func note(inputAt: Date, app: String, isLeisure: Bool, awayMinutes: Double, focusMinutes: Double) -> ChatReason? {
        defer { lastInputAt = max(lastInputAt ?? inputAt, inputAt) }
        if let last = lastInputAt, inputAt.timeIntervalSince(last) >= awayMinutes * 60 {
            let away = Int(inputAt.timeIntervalSince(last) / 60)
            workSince = isLeisure ? nil : inputAt
            if !isLeisure { workApp = app }
            wasLeisure = isLeisure
            return .back(minutes: away)
        }
        defer { wasLeisure = isLeisure }
        if isLeisure {
            guard !wasLeisure, let since = workSince else { return nil }
            workSince = nil
            let worked = inputAt.timeIntervalSince(since)
            return worked >= focusMinutes * 60 ? .breakAfterFocus(app: workApp, minutes: Int(worked / 60)) : nil
        }
        if workSince == nil { workSince = inputAt }
        if !app.isEmpty { workApp = app }
        return nil
    }
}

/// Rough "this is downtime" classification (video, music, social feeds, games).
enum LeisureClassifier {
    static let bundles: Set<String> = [
        "com.apple.Music", "com.apple.TV", "com.apple.podcasts", "com.spotify.client",
        "com.netease.163music", "com.tencent.QQMusicMac", "com.kugou.mac", "com.valvesoftware.steam",
        "com.bilibili.bilibili", "tv.danmaku.bili", "com.colliderli.iina", "org.videolan.vlc", "com.netflix.Netflix",
    ]
    static let hosts = [
        "bilibili.com", "youtube.com", "youku.com", "iqiyi.com", "v.qq.com", "douyin.com", "tiktok.com",
        "weibo.com", "xiaohongshu.com", "x.com", "twitter.com", "reddit.com", "netflix.com", "twitch.tv",
        "douban.com", "instagram.com", "hupu.com", "music.163.com", "y.qq.com", "huya.com", "douyu.com",
    ]

    static func isLeisure(bundleID: String, url: String?) -> Bool {
        if bundles.contains(bundleID) { return true }
        guard let host = url.flatMap({ URL(string: $0)?.host?.lowercased() }) else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Random wait for the ambient moment: exponential with the given mean, clamped to 15–120 min.
    static func ambientDelay(meanMinutes: Double, roll: Double = .random(in: 0.0001..<1)) -> TimeInterval {
        let m = -log(roll) * meanMinutes
        return min(max(m, 15), 120) * 60
    }
}
