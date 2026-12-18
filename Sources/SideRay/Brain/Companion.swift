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
    /// Just moved from one thing to another and stayed — a task boundary, the least disruptive moment to speak.
    case switched(from: String, to: String)
    /// Randomized moment with no particular event.
    case ambient

    var name: String {
        switch self {
        case .back: "back"
        case .breakAfterFocus: "break"
        case .switched: "switch"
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
        case .switched(let from, let to):
            L10n.s(
                "闲聊时机：用户刚从「\(from)」换到「\(to)」，停留了一会儿，正好在两件事之间。",
                "Small-talk moment: the user just moved from \"\(from)\" to \"\(to)\" and settled in — between two tasks."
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
    /// Explicit user pace preference (-2 = much more active … +2 = much quieter).
    var paceOffset = 0
    /// Explicit override for small talk during focused work: nil = adaptive, true = allow, false = block.
    var chatDuringWorkOverride: Bool? = nil
    private(set) var spokenAt: [Date] = []
    /// "Not welcome" signals (Esc = 2); engagement resets it. Not replying isn't one: a friend who didn't answer
    /// was usually just busy, and backing off on silence made her drift away from people who like the company.
    private(set) var streak = 0
    /// When the user replied to small talk. Replies warm the pace up (shorter gap, bigger daily budget); an Esc
    /// cools it back down. There's no user-facing frequency setting: `minGapMinutes` / `maxPerDay` are only the
    /// starting point, the pace follows how the user actually reacts.
    private(set) var repliedAt: [Date] = []
    /// "闭嘴" on a small-talk remark → no more small talk that day.
    private(set) var mutedDay: String?
    /// Reactions to small talk said while the user was working (`duringWork`): replies there mean they don't mind
    /// a word mid-work, so the deep-work rule relaxes (`focusWelcome`); an Esc there puts it back.
    private(set) var focusRepliedAt: [Date] = []
    private(set) var focusDismissedAt: [Date] = []

    static let maxBackoffDoublings = 3
    /// Replies this recent shorten the gap (each one: base / (1 + n), up to 4 counted, never below the floor).
    static let warmWindow: TimeInterval = 3 * 3600
    static let maxWarmth = 4
    static let gapFloorMinutes: Double = 5
    /// Each reply today adds this many remarks to the day's budget, up to `maxPerDay × budgetCeiling`.
    static let budgetPerReply = 2
    static let budgetCeiling = 3
    /// Don't chat right after any other remark. Kept well below `patienceSeconds`, or a moment that arrives just
    /// after a reminder runs out of patience before the gap even ends.
    static let afterRemarkGap: TimeInterval = 120
    /// This long in work without a break or leisure content = in flow; small talk would be an interruption
    /// (Clippy's lesson). "Back" and "break" moments come right after such a stretch ends, so they're unaffected.
    static let deepWorkMinutes: Double = 20

    /// Shared with `--eval` (the one context rule that needs no runtime state).
    static func deepWorkBlock(workedFor: TimeInterval) -> String? {
        workedFor >= deepWorkMinutes * 60 ? "deep work \(Int(workedFor / 60))m" : nil
    }

    /// A remark made this far into a work stretch counts as "said while working".
    static let duringWorkMinutes: Double = 5
    static func isDuringWork(_ workedFor: TimeInterval) -> Bool { workedFor >= duringWorkMinutes * 60 }
    /// Marker in the intervention log's reason, so the focus learning survives a restart.
    static let workMarker = "[work]"
    static let focusMemory: TimeInterval = 7 * 86400
    /// Replies to work-time small talk (since the last Esc there) that make her stop holding back for focus.
    static let focusWelcomeReplies = 2

    /// The user has been answering small talk mid-work lately (and hasn't Esc'd it since) → don't hold back.
    func focusWelcome(now: Date = Date()) -> Bool {
        let lastNo = focusDismissedAt.filter { now.timeIntervalSince($0) < Self.focusMemory }.max()
        let yes = focusRepliedAt.filter { t in now.timeIntervalSince(t) < Self.focusMemory && (lastNo.map { t > $0 } ?? true) }
        return yes.count >= Self.focusWelcomeReplies
    }

    init(config: CompanionConfig) { self.config = config }

    /// A blocked moment is retried this often, for at most this long.
    static let retryEverySeconds: Double = 20
    static let patienceSeconds: Double = 600
    /// Stay this long on the new site/app before it counts as a task switch.
    static let switchSettleSeconds: Double = 20

    /// Obstacles that pass on their own (worth waiting out) vs. rules that hold for a long time (quiet hours,
    /// budget, gap, "shut up"…). Matches skip reasons from `WatcherPolicy.shouldCall` and `evaluate`.
    static func isPassing(_ why: String) -> Bool {
        ["typing", "user busy", "just spoke", "in flight", "min interval", "user idle", "fullscreen", "in meeting", "privacy"]
            .contains(why)
    }

    /// Replies to small talk in the last few hours (0…maxWarmth).
    func warmth(now: Date = Date()) -> Int {
        min(Self.maxWarmth, repliedAt.filter { (0..<Self.warmWindow).contains(now.timeIntervalSince($0)) }.count)
    }

    /// Current minimum gap since the last small-talk remark: after a dismissal, base × 2^streak (capped); otherwise
    /// base / (1 + recent replies), scaled by explicit `paceOffset`, not below the floor (or the base itself, if lower).
    /// Late at night (by the user's own rhythm) twice that: she still talks if they're up, just less.
    func currentGap(now: Date = Date(), night: Bool = false) -> TimeInterval {
        let base = config.minGapMinutes * 60
        var gap: TimeInterval
        if streak > 0 {
            gap = base * pow(2, Double(min(streak, Self.maxBackoffDoublings)))
        } else {
            let warm = base / Double(1 + warmth(now: now))
            gap = min(base, max(Self.gapFloorMinutes * 60, warm))
        }
        if paceOffset < 0 {
            let floor = min(base, 3 * 60)
            gap = max(floor, gap * pow(0.6, Double(-paceOffset)))
        } else if paceOffset > 0 {
            gap = gap * pow(1.6, Double(paceOffset))
        }
        return night ? gap * 2 : gap
    }

    /// Effective mean interval (minutes) for ambient small talk: tracks warmth and explicit pace instead of staying fixed.
    func ambientMean(now: Date = Date(), night: Bool = false) -> Double {
        guard config.ambientMeanMinutes > 0 else { return 0 }
        let base = config.ambientMeanMinutes
        let gapMin = currentGap(now: now, night: night) / 60
        let ratio = config.minGapMinutes > 0 ? base / config.minGapMinutes : 1.5
        let floor = min(base, paceOffset < 0 ? 6.0 : 12.0)
        return min(180, max(floor, gapMin * ratio))
    }

    /// Today's small-talk budget: base + `budgetPerReply` per reply today, scaled by `paceOffset`.
    func dailyBudget(now: Date = Date(), calendar: Calendar = .current) -> Int {
        let replies = repliedAt.filter { calendar.isDate($0, inSameDayAs: now) }.count
        if paceOffset > 0 {
            let reduced = max(1, config.maxPerDay / (1 + paceOffset))
            return min(config.maxPerDay, reduced + replies)
        }
        let bonus = max(0, -paceOffset) * max(1, config.maxPerDay / 2)
        let ceiling = Self.budgetCeiling + max(0, -paceOffset)
        return min(config.maxPerDay * ceiling, config.maxPerDay + bonus + Self.budgetPerReply * replies)
    }

    /// Clear recent backoff / daily mute when the user explicitly asks her to be more active.
    mutating func clearBackoff() {
        streak = 0
        mutedDay = nil
    }

    /// `workedFor`: length of the current work stretch (`FocusTracker.workedFor`); `night`: late by the user's own
    /// rhythm (`UsageProfile.isNight`).
    func evaluate(situation s: InterruptGate.Situation, lastAnyRemark: Date?, workedFor: TimeInterval = 0, night: Bool = false,
                  now: Date = Date(), calendar: Calendar = .current) -> InterruptGate.Verdict {
        if !config.enabled { return .block("companion off") }
        if mutedDay == DailyGoal.dayKey(now, calendar: calendar) { return .block("small talk muted today") }
        if s.userBusy { return .block("user busy") }
        if s.inMeeting { return .block("in meeting") }
        if s.isFullscreen { return .block("fullscreen") }
        if s.isTyping { return .block("typing") }
        let enforceFocus: Bool = switch chatDuringWorkOverride {
        case .some(true): false
        case .some(false): true
        case .none: config.quietWhenFocused && !focusWelcome(now: now) && paceOffset >= 0
        }
        if enforceFocus, let why = Self.deepWorkBlock(workedFor: workedFor) {
            return .block(why)
        }
        if let last = lastAnyRemark, now.timeIntervalSince(last) < Self.afterRemarkGap { return .block("just spoke") }
        let gap = currentGap(now: now, night: night)
        if let last = spokenAt.last, now.timeIntervalSince(last) < gap {
            return .block("chat gap \(Int(gap / 60))m")
        }
        let today = spokenAt.filter { calendar.isDate($0, inSameDayAs: now) }.count
        let budget = dailyBudget(now: now, calendar: calendar)
        if today >= budget { return .block("daily chat budget \(budget) used") }
        return .allow
    }

    mutating func recordSpoken(at now: Date = Date()) {
        spokenAt.append(now)
        spokenAt.removeAll { now.timeIntervalSince($0) > 86400 * 2 }
    }

    /// `duringWork`: the remark was made while the user was working (`isDuringWork`).
    mutating func record(_ reaction: Reaction, duringWork: Bool = false, at now: Date = Date(), calendar: Calendar = .current) {
        if duringWork {
            switch reaction {
            case .accepted: focusRepliedAt.append(now)
            case .dismissed, .muted: focusDismissedAt.append(now)
            case .ignored: break
            }
            focusRepliedAt.removeAll { now.timeIntervalSince($0) > Self.focusMemory }
            focusDismissedAt.removeAll { now.timeIntervalSince($0) > Self.focusMemory }
        }
        switch reaction {
        case .accepted:
            streak = 0
            repliedAt.append(now)
            repliedAt.removeAll { now.timeIntervalSince($0) > 86400 * 2 }
        case .ignored: break
        case .dismissed:
            streak += 2
            repliedAt.removeAll()
        case .muted:
            streak += 2
            repliedAt.removeAll()
            mutedDay = DailyGoal.dayKey(now, calendar: calendar)
        }
    }

    /// Rebuild state from the log after a restart (records in any order). Pass up to a week: the pace only looks at
    /// the last two days, the focus learning at the week.
    mutating func restore(_ records: [InterventionLog.Record], now: Date = Date(), calendar: Calendar = .current) {
        for r in records.sorted(by: { $0.ts < $1.ts }) where WatchTrigger.isChatName(r.trigger) && r.speak && r.gate == "allowed" {
            let recent = now.timeIntervalSince(r.ts) < 2 * 86400
            if recent { recordSpoken(at: r.ts) }
            guard let reaction = r.reaction.flatMap(Reaction.init(rawValue:)) else { continue }
            let work = (r.reason ?? "").contains(Self.workMarker)
            if recent {
                record(reaction, duringWork: work, at: r.ts, calendar: calendar)
            } else if work {
                if reaction == .accepted { focusRepliedAt.append(r.ts) }
                if reaction == .dismissed || reaction == .muted { focusDismissedAt.append(r.ts) }
            }
        }
    }
}

/// Detects "back after being away" and "break after a long focus" from sparse activity samples.
/// Fed on events only (context changes, keyframes, screen wake) — no polling.
struct FocusTracker {
    private(set) var lastInputAt: Date?
    private(set) var workSince: Date?
    private(set) var workApp = ""
    private var wasLeisure = false
    /// Since when the user has been on leisure content (nil while working).
    private(set) var leisureSince: Date?

    /// How long the current stretch of work has lasted (0 on leisure content, or before any activity was seen).
    func workedFor(now: Date) -> TimeInterval {
        guard !wasLeisure, let since = workSince else { return 0 }
        return max(0, now.timeIntervalSince(since))
    }

    /// `inputAt` = time of the latest user input (now − system idle time).
    /// How long the user has been on leisure content (0 while working).
    func leisureFor(now: Date) -> TimeInterval {
        leisureSince.map { max(0, now.timeIntervalSince($0)) } ?? 0
    }

    mutating func note(inputAt: Date, app: String, isLeisure: Bool, awayMinutes: Double, focusMinutes: Double) -> ChatReason? {
        defer { lastInputAt = max(lastInputAt ?? inputAt, inputAt) }
        if isLeisure { leisureSince = leisureSince ?? inputAt } else { leisureSince = nil }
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

    /// Random wait for the ambient moment: exponential with the given mean, clamped to [min(15, mean/2), 120] min
    /// (a short mean is honored instead of being pinned at 15).
    static func ambientDelay(meanMinutes: Double, roll: Double = .random(in: 0.0001..<1)) -> TimeInterval {
        let m = -log(roll) * meanMinutes
        return min(max(m, min(15, meanMinutes / 2)), 120) * 60
    }
}

/// What small talk sees beyond the screen (shared by the app and `--watch-once`): a friend remembers what you
/// talked about and what your day looked like, not just the last half hour.
enum CompanionContext {
    /// Memory for small talk isn't narrowed to what's on screen (that pulled every chat back to work).
    static let memoryFacts = 60
    static let threadAge: TimeInterval = 3 * 86400
    static let threadLimit = 20
    static let todayTitles = 25

    static func memoryQuery(_ ctx: ScreenContext, journal: [Journal.Entry]) -> String {
        ([ctx.appName, ctx.windowTitle ?? "", ctx.url ?? ""] + journal.suffix(10).compactMap(\.title)).joined(separator: " ")
    }

    /// Today so far: time per app, plus a timeline spread over the whole day (repeats collapsed, private
    /// entries dropped) — the last 25 raw rows only covered the last few minutes. nil when there's too little.
    static func today(_ entries: [Journal.Entry], now: Date = Date()) -> String? {
        guard entries.count >= 3 else { return nil }
        let apps = Debrief.timeByApp(entries, until: now).filter { $0.seconds >= 60 }.prefix(8).map {
            L10n.s("\($0.app) \(Int($0.seconds / 60)) 分钟", "\($0.app) \(Int($0.seconds / 60)) min")
        }
        var distinct: [Journal.Entry] = []
        for e in entries where !e.isPrivate && !(e.title ?? "").isEmpty {
            if let last = distinct.last, last.app == e.app, last.title == e.title { continue }
            distinct.append(e)
        }
        let picked: [Journal.Entry]
        if distinct.count <= todayTitles {
            picked = distinct
        } else {   // evenly spaced, always ending with the latest
            let step = Double(distinct.count - 1) / Double(todayTitles - 1)
            picked = (0..<todayTitles).map { distinct[Int((Double($0) * step).rounded())] }
        }
        let timeline = picked.map { "\($0.ts.formatted(date: .omitted, time: .shortened)) \($0.app) — \($0.title ?? "")" }
        return L10n.s("[今天在电脑上做的事]（从早上到现在）\n按 App：", "[Today on the computer] (since this morning)\nBy app: ")
            + apps.joined(separator: L10n.s("，", ", "))
            + L10n.s("\n时间线（全天节选）：\n", "\nTimeline (spread over the day):\n") + timeline.joined(separator: "\n")
    }

    /// Festivals / solar terms / lunar date coming up this week — hooks that aren't about work. nil = nothing soon.
    static func calendar(_ now: Date) -> String? { DayHooks.block(now) }

    /// Slow, cheap: whatever happened today; called once per small-talk decision.
    static func todayEntries(_ journal: Journal?, now: Date = Date(), calendar: Calendar = .current) async -> [Journal.Entry] {
        let minutes = now.timeIntervalSince(calendar.startOfDay(for: now)) / 60
        guard minutes > 1 else { return [] }
        return await journal?.recent(minutes: minutes, now: now, limit: 2000) ?? []
    }
}
