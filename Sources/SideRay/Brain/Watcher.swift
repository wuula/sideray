import Foundation

enum WatchTrigger: Equatable, Sendable {
    case appSettled
    case keyframe
    case errorText(String)
    case preSend(String)
    case heartbeat
    /// Friend mode: a natural moment for small talk (separate prompt, gate and budget).
    case chat(ChatReason)
    /// Tips: a moment for a technical suggestion (separate prompt and adaptive gate).
    case tip(TipReason)

    var name: String {
        switch self {
        case .appSettled: "app_settled"
        case .keyframe: "keyframe"
        case .errorText: "error_text"
        case .preSend: "pre_send"
        case .heartbeat: "heartbeat"
        case .chat(let r): "chat_" + r.name
        case .tip(let r): "tip_" + r.name
        }
    }

    var isChat: Bool { if case .chat = self { true } else { false } }
    static func isChatName(_ name: String) -> Bool { name.hasPrefix("chat_") }
    var isTip: Bool { if case .tip = self { true } else { false } }
    static func isTipName(_ name: String) -> Bool { name.hasPrefix("tip_") }

    /// Error / pre-send triggers carry their evidence as text; skipping the screenshot saves the upload.
    var wantsImage: Bool {
        switch self { case .errorText, .preSend: false; default: true }
    }

    /// Bypass the cost guard (min call interval) and run even if a normal call is in flight.
    var isPriority: Bool {
        switch self { case .errorText, .preSend: true; default: false }
    }

    var describe: String {
        switch self {
        case .appSettled:
            L10n.s("用户刚切换到这个窗口并停留下来。", "User just switched to this window and settled on it.")
        case .keyframe:
            L10n.s("屏幕内容发生了明显变化。", "Screen content changed noticeably.")
        case .heartbeat:
            L10n.s("定期检查（用户一直在当前活动中）。重点看是否偏离今天的目标。",
                   "Periodic check (user has been active here). Focus on whether they're drifting from today's goal.")
        case .chat(let r): r.describe
        case .tip(let r): r.describe
        case .errorText(let s):
            L10n.s(
                "终端/IDE 里刚出现了疑似报错：\n```\n\(s)\n```\n判断这是否是真正需要用户注意的错误；是的话用一句话指出原因或下一步。",
                "Possible error output just appeared in the terminal/IDE:\n```\n\(s)\n```\nDecide whether this actually needs the user's attention; if so, state the cause or next step in one sentence."
            )
        case .preSend(let s):
            L10n.s(
                "用户在消息/邮件/提交信息输入框里写完一段话并停顿了，可能马上要发送：\n「\(s)」\n只在有明确的错别字、语气不妥、事实/数字错误或发错对象风险时开口。",
                "The user finished typing in a message/email/commit box and paused, about to send:\n\"\(s)\"\nSpeak only if there is a clear typo, tone issue, factual/number mistake, or wrong-recipient risk."
            )
        }
    }
}

/// Pure decision helpers (unit-tested).
enum WatcherPolicy {
    /// Routine screen triggers back off gradually across consecutive silent checks (up to 60 s by default),
    /// preventing idle keyframe churn while keeping priority, tip, chat, and heartbeat triggers responsive.
    static func effectiveMinInterval(for t: WatchTrigger, base: Double, consecutiveSilents: Int) -> Double {
        guard base > 0, consecutiveSilents >= 2 else { return base }
        switch t {
        case .keyframe, .appSettled:
            let cap = max(base, 60)
            return min(base * Double(min(consecutiveSilents, 6)), cap)
        default:
            return base
        }
    }

    /// Should a trigger result in a model call right now?
    static func shouldCall(_ t: WatchTrigger, enabled: Bool, paused: Bool, privacyBlocked: Bool,
                           idleSeconds: Double, idleStop: Double, inFlight: Bool,
                           sinceLastCall: Double, minInterval: Double, gateCouldAllow: Bool,
                           consecutiveSilents: Int = 0) -> String? {
        if !enabled { return "disabled" }
        if paused { return "paused" }
        if privacyBlocked { return "privacy" }
        if idleSeconds > idleStop && !t.isPriority { return "user idle" }
        if !gateCouldAllow { return "gate closed" }
        if inFlight { return "in flight" }
        // Tips are rare (a pause or a stuck pattern) and already paced by TipGate; the cost guard is for the
        // routine keyframe stream, which would otherwise swallow most tip moments.
        let requiredGap = effectiveMinInterval(for: t, base: minInterval, consecutiveSilents: consecutiveSilents)
        if !t.isPriority && !t.isTip && sinceLastCall < requiredGap { return "min interval" }
        return nil
    }

    /// A remark that was actually shown to the user.
    struct RecentRemark: Sendable, Equatable {
        var id: Int64?
        var line: String
        var topic: String
        var urgency: Urgency
        var reaction: String?
        var at: Date
        var isChat = false
        var isTip = false
        /// Which reminder channel it came from (for the channel-wide bar; unused for small talk and tips).
        var channel: InterruptGate.Channel = .screen
        /// Small talk said while the user was working (for the focus learning).
        var duringWork = false
        /// Came with a picture (for the picture budget).
        var hasImage = false
    }

    /// One recent on-screen observation (`seen`), giving the watcher short-term continuity across frames.
    struct RecentSight: Sendable, Equatable {
        var at: Date
        var app: String
        var seen: String
    }

    static let maxRecentSights = 6
    static let sightWindow: TimeInterval = 900

    static func recordSight(_ list: inout [RecentSight], app: String, seen: String, now: Date = Date()) {
        let text = seen.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        list.removeAll { now.timeIntervalSince($0.at) >= sightWindow }
        if let last = list.last, last.app == app, last.seen == text {
            list[list.count - 1].at = now
            return
        }
        list.append(RecentSight(at: now, app: app, seen: text))
        if list.count > maxRecentSights { list.removeFirst(list.count - maxRecentSights) }
    }

    static func activeSights(_ list: [RecentSight], now: Date = Date()) -> [RecentSight] {
        list.filter { now.timeIntervalSince($0.at) < sightWindow }
    }

    static let maxListedRemarks = 10
    /// How long after a remark the watcher still asks whether the user acted on it.
    static let handledWindow: TimeInterval = 600
    /// What she said in the last half day is listed and, once the model flags something as the same thing, stays
    /// blocked that long (unless it escalates to high). A 30-minute memory had her telling the same person the same
    /// thing four times in an afternoon — they saw it the first time.
    static let memoryWindow: TimeInterval = 12 * 3600

    /// The configured same-thing window, stretched to `memoryWindow` (0 = off stays off).
    static func sameThingWindow(_ configured: TimeInterval) -> TimeInterval {
        configured > 0 ? max(configured, memoryWindow) : 0
    }

    /// Remarks listed in the prompt (oldest first; `sameAs` numbers index into this list, 1-based).
    static func listed(_ all: [RecentRemark], window: TimeInterval, now: Date = Date()) -> [RecentRemark] {
        let w = max(window, 600)   // always show the last few minutes, even with same-thing blocking off
        return Array(all.filter { now.timeIntervalSince($0.at) < w }.suffix(maxListedRemarks))
    }

    /// The newest reminder (small talk excluded) whose effect is still unknown (no reaction yet, or it just faded) → ask "handled?".
    static func pending(_ all: [RecentRemark], now: Date = Date()) -> RecentRemark? {
        guard let last = all.last(where: { !$0.isChat }), now.timeIntervalSince(last.at) < handledWindow,
              last.reaction == nil || last.reaction == Reaction.ignored.rawValue else { return nil }
        return last
    }

    /// Code-level repeat guard (the model is asked not to repeat, but doesn't always comply).
    /// `sameAs` (model-judged, catches rephrasings) blocks for `sameThingWindow` unless escalated to high;
    /// identical topic labels block for `topicWindow`.
    static func repeatBlock(_ d: WatcherDecision, listed: [RecentRemark], all: [RecentRemark],
                            sameThingWindow: TimeInterval, topicWindow: TimeInterval, now: Date = Date()) -> String? {
        if sameThingWindow > 0, d.sameAs >= 1, d.sameAs <= listed.count {
            let prev = listed[d.sameAs - 1]
            let age = now.timeIntervalSince(prev.at)
            let escalated = d.urgency == .high && prev.urgency < .high
            if age < sameThingWindow && !escalated { return "same as #\(d.sameAs) (\(Int(age))s ago)" }
        }
        if topicWindow > 0, all.contains(where: { GateTopic.same($0.topic, d.topic) && now.timeIntervalSince($0.at) < topicWindow }) {
            return "repeat topic within \(Int(topicWindow))s"
        }
        return nil
    }

    static func userMessage(trigger: WatchTrigger, context: String, recentRemarks: [RecentRemark] = [],
                            pending: RecentRemark? = nil, pastChats: [RecentRemark] = [],
                            recentSights: [RecentSight] = [], now: Date = Date()) -> String {
        var s = context + "\n\n" + L10n.s("[触发原因] ", "[Trigger] ") + trigger.describe
        if !recentSights.isEmpty {
            s += L10n.s("\n\n[刚才的观察轨迹]（帮助你把握用户这十几分钟在做连贯的什么，注意状态变化和反复卡住）\n",
                        "\n\n[Recent observation trail] (continuity over the last ~15 min — watch for state changes or repeated loops)\n")
            s += recentSights.map {
                let appPart = $0.app.isEmpty ? "" : "\($0.app) · "
                return "\(ago($0.at, now: now)) · \(appPart)\($0.seen)"
            }.joined(separator: "\n")
        }
        if !pastChats.isEmpty {
            s += L10n.s("\n\n[前几天的闲聊]（多久前 · 用户反应；可以接着聊，但别重复）\n",
                        "\n\n[Past small talk] (how long ago · user reaction; ok to follow up, don't repeat)\n")
            s += pastChats.map {
                let react = $0.reaction ?? L10n.s("未知", "unknown")
                return L10n.s("\(ago($0.at, now: now)) · \(react)：\($0.line)", "\(ago($0.at, now: now)) · \(react): \($0.line)")
            }.joined(separator: "\n")
        }
        if !recentRemarks.isEmpty {
            s += L10n.s("\n\n[你最近主动说过的话]（编号 · 多久前 · 用户反应；这些用户都看到了，没照做多半是有意的或者已经知道。同一件事换个说法、换个角度、隔几个小时都不要再说，sameAs 填编号）\n",
                        "\n\n[Your recent remarks] (# · how long ago · user reaction; the user saw all of these — not acting on one usually means it was deliberate or already known. Don't raise the same thing again, reworded, from another angle, or hours later — set sameAs to its #)\n")
            s += recentRemarks.enumerated().map { i, r in
                let react = r.reaction ?? L10n.s("未知", "unknown")
                return L10n.s("#\(i + 1) · \(ago(r.at, now: now)) · \(react)：\(r.line)",
                              "#\(i + 1) · \(ago(r.at, now: now)) · \(react): \(r.line)")
            }.joined(separator: "\n")
        }
        if let p = pending {
            let n = (recentRemarks.firstIndex(of: p)).map { "#\($0 + 1) " } ?? ""
            s += L10n.s(
                "\n\n[上一条提醒] \(n)\(ago(p.at, now: now))：\(p.line)\n根据当前屏幕判断用户是否已经照做，填 prevHandled。",
                "\n\n[Previous reminder] \(n)\(ago(p.at, now: now)): \(p.line)\nCheck the current screen to judge whether the user acted on it and set prevHandled."
            )
        }
        s += L10n.s("\n\n按要求只输出 JSON。", "\n\nOutput JSON only as instructed.")
        return s
    }

    static func ago(_ t: Date, now: Date) -> String {
        let s = Int(now.timeIntervalSince(t))
        if s < 60 { return L10n.s("刚刚", "just now") }
        if s < 3 * 3600 { return L10n.s("\(s / 60) 分钟前", "\(s / 60)m ago") }
        if s < 86400 { return L10n.s("\(s / 3600) 小时前", "\(s / 3600)h ago") }
        return L10n.s("\(s / 86400) 天前", "\(s / 86400)d ago")
    }
}

/// The proactive loop: turns triggers into (rare) remarks. Cheap watcher model first,
/// optional escalation to the chat model, then the InterruptGate has the final say.
@MainActor
final class Watcher {
    struct Remark: Sendable {
        let decision: WatcherDecision
        let logID: Int64?
        var isChat = false
        /// Tips are shown as captions only (never spoken) and linger longer.
        var isTip = false
        /// Small talk can come with a picture (already fetched and stored locally).
        var image: ChatImage? = nil
        /// Tiered delivery: normal (bubble + speech), captionOnly, or silent inbox note (unread dot).
        var delivery: RemarkDelivery = .normal
    }

    /// Lightweight in-memory trace of recent proactive observations (both calls and pre-call skips),
    /// powering the Settings observation inspector so users always know why she spoke or stayed quiet.
    struct Observation: Identifiable, Sendable, Equatable {
        enum Outcome: String, Sendable, Equatable { case spoke, silent, blocked, skipped, error }
        let id: UUID
        let ts: Date
        let trigger: String
        let app: String
        let outcome: Outcome
        let summary: String
        let detail: String?
        let latencyMs: Int?
    }

    private(set) var recentObservations: [Observation] = []
    private static let maxObservations = 30
    /// Non-nil when proactive watching is currently paused by the daily call/token cap.
    var budgetPausedReason: String? {
        let cfg = configStore.config.watcher
        return UsageTracker.shared.budgetBlock(maxDailyCalls: cfg.maxDailyCalls,
                                               maxDailyTokens: cfg.maxDailyTokens)
    }

    private func recordObservation(trigger: String, app: String, outcome: Observation.Outcome,
                                   summary: String, detail: String? = nil, latencyMs: Int? = nil) {
        recentObservations.insert(
            Observation(id: UUID(), ts: Date(), trigger: trigger, app: app,
                        outcome: outcome, summary: summary, detail: detail, latencyMs: latencyMs),
            at: 0
        )
        if recentObservations.count > Self.maxObservations { recentObservations.removeLast() }
    }

    var onRemark: ((Remark) -> Void)?
    var onPaceChange: ((PacePreference) -> Void)?
    var situation: () -> InterruptGate.Situation = { .init() }
    /// Extra read-only context (MCP resources such as today's calendar).
    var externalContext: () async -> String? = { nil }
    /// Long-term memory: facts for a query, at least `limit` of them (small talk only; nil = none / memory off).
    var memoryContext: (String, Int) -> String? = { _, _ in nil }
    /// Recent chat thread with the user (what was actually said, both sides).
    var threadContext: () -> String? = { nil }

    private let configStore: ConfigStore
    private let perception: PerceptionHub
    private let activity: ActivityMonitor
    let log: InterventionLog?
    private(set) var gate: InterruptGate
    private(set) var companion: CompanionGate
    private(set) var tips = TipGate()
    private(set) var pace = PacePreference.load()
    private var stuck = StuckDetector()
    private var pauseWork: DispatchWorkItem?
    private var lastPauseCheck: Date = .distantPast
    private struct DeferredRemark {
        let remark: Remark
        let channel: InterruptGate.Channel
        let duringWork: Bool
        let bundleID: String
        let expiresAt: Date
    }
    private var deferredRemark: DeferredRemark?
    private var deferredWork: DispatchWorkItem?
    private var lastInboxAt: Date?
    private var focus = FocusTracker()
    /// Work vs. leisure per site/app (owned by perception, which also learns which sites are private).
    private var leisure: LeisureLearner { perception.sites }
    /// A chat moment that hit a passing obstacle (typing, another call…) keeps retrying until this time.
    private var chatDeadline: Date?
    /// Where the user is now (site for browsers, else app) — for the "switched tasks" moment.
    private var place = ""
    private var placeName = ""
    private var switchWork: DispatchWorkItem?
    private var lastSwitchMoment: Date = .distantPast
    private var chatWork: DispatchWorkItem?
    private var ambientTask: Task<Void, Never>?
    private var ambientConfig: CompanionConfig?
    private var imageBudget = ChatImageBudget()

    private var paused = false
    private var inFlight = false
    private var pendingPriority: WatchTrigger?
    private var lastCallAt: Date = .distantPast
    private var consecutiveSilents = 0
    private var settleWork: DispatchWorkItem?
    private var preSendWork: DispatchWorkItem?
    private var heartbeatTask: Task<Void, Never>?
    private var lastBundle = ""
    private var lastTail: [String: String] = [:]
    private var lastPreSendChecked = ""
    private var recentRemarks: [WatcherPolicy.RecentRemark] = []
    private var recentSights: [WatcherPolicy.RecentSight] = []

    init(configStore: ConfigStore, perception: PerceptionHub, activity: ActivityMonitor) {
        self.configStore = configStore
        self.perception = perception
        self.activity = activity
        gate = InterruptGate(config: configStore.config.interrupt)
        companion = CompanionGate(config: configStore.config.watcher.companion)
        log = try? InterventionLog(url: Paths.home.appendingPathComponent("interventions.sqlite"))
        applyPace()
        Task { await self.restoreFeedback() }
        configureLive(configStore.config)
        // A site/app just turned out to be leisure while the user is on it → re-check for a "break" moment.
        perception.onSiteLearned = { [weak self] key, isLeisure in
            guard let self, isLeisure else { return }
            let ctx = self.perception.context.current
            if LeisureClassifier.learnKey(bundleID: ctx.bundleID, url: ctx.url) == key { self.noteActivity(ctx) }
        }
    }

    func apply(config: SideRayConfig) {
        gate.config = config.interrupt
        companion.config = config.watcher.companion
        applyPace()
        restartHeartbeat()
        restartAmbient()
        configureLive(config)
    }

    private func applyPace() {
        gate.paceOffset = pace.offset
        companion.paceOffset = pace.offset
        companion.chatDuringWorkOverride = pace.chatDuringWork
        tips.paceOffset = pace.offset
    }

    /// Apply a natural-language pace command ("多说点" / "写代码时别闲聊" …), persist it, and reschedule ambient chat.
    @discardableResult
    func applyPaceCommand(_ cmd: PaceCommand) -> String {
        let reply = cmd.apply(to: &pace)
        pace.save()
        if cmd == .moreActive || cmd == .reset || cmd == .allowChatDuringWork {
            companion.clearBackoff()
        }
        applyPace()
        onPaceChange?(pace)
        restartAmbient(force: true)
        Metrics.log("pace_command", ["offset": pace.offset, "chatDuringWork": pace.chatDuringWork.map { $0 ? "allow" : "block" } ?? "auto"])
        return reply
    }

    func setPaused(_ p: Bool) {
        paused = p
        if p {
            settleWork?.cancel(); preSendWork?.cancel(); chatWork?.cancel(); switchWork?.cancel(); pauseWork?.cancel()
            deferredWork?.cancel(); deferredWork = nil; deferredRemark = nil
            chatDeadline = nil
            consecutiveSilents = 0
            recentSights.removeAll()
            if let live { Task { await live.close() } }   // paused = nothing leaves the machine
        }
    }

    // MARK: Live session (optional)

    private var live: LiveWatchSession?
    private var liveConfig: (role: RoleConfig?, base: String?)?

    /// (Re)build the Gemini Live session when its settings change; nil when off or unusable.
    private func configureLive(_ config: SideRayConfig) {
        let role = config.roles.live
        let now = (role, role.flatMap { config.providers[$0.provider]?.baseURL })
        if let old = liveConfig, old.role == now.0, old.base == now.1 { return }
        liveConfig = now
        if let old = live { Task { await old.close() } }
        do { live = try LiveFactory.make(config: config) } catch {
            live = nil
            Log.app.error("live disabled: \(String(describing: error), privacy: .public)")
            Metrics.log("live_error", ["error": String(describing: error).prefix(200).description])
        }
    }

    func start() { restartHeartbeat(); restartAmbient() }

    // MARK: Inputs

    /// env SIDERAY_DEBUG_RADAR=1: log every error-radar read to metrics.jsonl (sizes only, no text).
    private static let debugRadar = ProcessInfo.processInfo.environment["SIDERAY_DEBUG_RADAR"] == "1"

    func noteContext(_ ctx: ScreenContext) {
        let cfg = configStore.config.watcher
        noteActivity(ctx)
        noteStuck(ctx)
        if ctx.bundleID != lastBundle {
            lastBundle = ctx.bundleID
            consecutiveSilents = min(consecutiveSilents, 1)
            settleWork?.cancel()
            let bundle = ctx.bundleID
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.perception.context.current.bundleID == bundle else { return }
                    self.fire(.appSettled)
                }
            }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + cfg.appSettleSeconds, execute: work)
        }

        if cfg.errorRadar, ErrorRadar.appliesTo(ctx.bundleID), let tail = ctx.focusedValue {
            let key = ctx.bundleID + "|" + (ctx.windowTitle ?? "")
            let old = lastTail[key] ?? ""
            let added = ErrorRadar.appended(old: old, new: tail)
            if lastTail.count >= 64 && lastTail[key] == nil { lastTail.removeAll(keepingCapacity: true) }
            lastTail[key] = tail
            let snippet = ErrorRadar.detect(added, before: old)
            if Self.debugRadar {
                Metrics.log("radar", ["app": ctx.bundleID, "old": old.count, "new": tail.count,
                                      "added": added.count, "hit": snippet != nil])
            }
            if let snippet { fire(.errorText(snippet)) }
        }

        if cfg.preSendCheck, SendGuard.isCompose(ctx), let text = ctx.focusedValue, text != lastPreSendChecked {
            preSendWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = self.perception.context.current
                    guard now.focusedValue == text,
                          self.activity.secondsSinceKey() >= cfg.preSendPauseSeconds else { return }
                    self.lastPreSendChecked = text
                    self.fire(.preSend(String(text.suffix(1500))))
                }
            }
            preSendWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + cfg.preSendPauseSeconds + 0.1, execute: work)
        }
    }

    func noteKeyframe() {
        noteActivity(perception.context.current)
        notePause(perception.context.current)
        // Live on: push the frame into the session first, so the decision turn sees it (respecting daily budget cap).
        let cfg = configStore.config.watcher
        if let live, !paused, cfg.enabled, !perception.privacy.isBlocked,
           UsageTracker.shared.budgetBlock(maxDailyCalls: cfg.maxDailyCalls, maxDailyTokens: cfg.maxDailyTokens) == nil,
           let kf = perception.latestKeyframe {
            let system = Persona.system() + "\n\n" + Persona.watcherInstructions()
            Task {
                await live.pushFrame(kf.jpeg, system: system)
                self.fire(.keyframe)
            }
            return
        }
        fire(.keyframe)
    }

    func recordReaction(logID: Int64?, topic: String, _ reaction: Reaction, implicit: Bool = false, chat: Bool = false,
                        tip: Bool = false) {
        let remark = recentRemarks.last(where: { $0.id == logID && $0.topic == topic })
        if tip {
            tips.record(reaction, topic: topic)
        } else {
            gate.record(reaction, topic: topic, channel: chat ? nil : remark?.channel ?? .screen)
        }
        if chat { companion.record(reaction, duringWork: remark?.duringWork ?? false) }
        if remark?.hasImage == true { imageBudget.record(reaction) }
        if let i = recentRemarks.lastIndex(where: { $0.id == logID && $0.topic == topic }),
           reaction.outranks(recentRemarks[i].reaction.flatMap(Reaction.init(rawValue:))) {
            recentRemarks[i].reaction = reaction.rawValue
        }
        if let logID, let log { Task { await log.setReaction(logID, reaction) } }
        Metrics.log("reaction", ["reaction": reaction.rawValue, "topic": topic, "implicit": implicit, "chat": chat, "tip": tip])
        if reaction == .dismissed || reaction == .muted {
            let line = recentRemarks.last(where: { $0.id == logID })?.line ?? ""
            FeedbackMemory.append(reaction == .muted
                                  ? L10n.s("不要再提：\(topic)（\(line)）", "Do not mention again: \(topic) (\(line))")
                                  : L10n.s("不想听：\(topic)（\(line)）", "Dismissed: \(topic) (\(line))"))
        }
    }

    // MARK: Core

    private func fire(_ trigger: WatchTrigger) {
        let cfg = configStore.config
        let ctx = perception.context.current
        let sit = situation()
        let isPrivate = perception.privacy.isBlocked
        let safeApp = isPrivate ? "[private]" : ctx.appName
        let skip = WatcherPolicy.shouldCall(
            trigger, enabled: cfg.watcher.enabled, paused: paused, privacyBlocked: isPrivate,
            idleSeconds: ActivityMonitor.idleSeconds(), idleStop: cfg.watcher.idleStopSeconds, inFlight: inFlight,
            sinceLastCall: Date().timeIntervalSince(lastCallAt),
            minInterval: cfg.watcher.minCallIntervalSeconds,
            gateCouldAllow: trigger.isChat
                ? companionVerdict(sit).allowed
                : trigger.isTip ? tips.couldAllow(situation: sit, lastAnyRemark: lastRemarkAt)
                : gate.couldAllow(maxUrgency: .high, channel: .of(trigger: trigger.name), situation: sit),
            consecutiveSilents: consecutiveSilents)
        if let skip {
            if skip == "in flight" {
                // Run right after the current call. Priority triggers win over a waiting tip.
                if trigger.isPriority || (trigger.isTip && !(pendingPriority?.isPriority ?? false)) {
                    pendingPriority = trigger
                }
            }
            var why = skip
            if case .chat(let reason) = trigger {
                if skip == "gate closed", case .block(let b) = companionVerdict(sit) {
                    why = b
                }
                if retryChat(reason, because: why) { why += " (waiting)" }
            }
            if trigger.isTip, skip == "gate closed",
               case .block(let b) = tips.evaluate(value: 5, topic: "", situation: sit, lastAnyRemark: lastRemarkAt) {
                why = b
            }
            if trigger.isPriority || trigger.isChat || trigger.isTip {
                Metrics.log("watcher_skip", ["trigger": trigger.name, "reason": why])
            }
            if skip != "min interval" && skip != "in flight" && skip != "disabled" {
                recordObservation(trigger: trigger.name, app: safeApp, outcome: .skipped, summary: why)
            }
            return
        }
        if let budgetWhy = UsageTracker.shared.budgetBlock(maxDailyCalls: cfg.watcher.maxDailyCalls,
                                                           maxDailyTokens: cfg.watcher.maxDailyTokens) {
            Metrics.log("watcher_skip", ["trigger": trigger.name, "reason": "budget: \(budgetWhy)"])
            recordObservation(trigger: trigger.name, app: safeApp, outcome: .skipped, summary: budgetWhy)
            return
        }
        if trigger.isChat { chatDeadline = nil }
        inFlight = true
        lastCallAt = Date()
        Task {
            await self.evaluate(trigger)
            self.inFlight = false
            if let next = self.pendingPriority { self.pendingPriority = nil; self.fire(next) }
        }
    }

    private func evaluate(_ trigger: WatchTrigger) async {
        let cfg = configStore.config
        let ctx = perception.context.current
        let start = Date()
        let journal = await perception.journal?.recent(minutes: 30) ?? []
        var image: Data?
        if trigger.wantsImage, let kf = perception.latestKeyframe, Date().timeIntervalSince(kf.capturedAt) < 90 { image = kf.jpeg }
        var context = Prompting.contextBlock(ctx, journal: journal, privacy: perception.privacy, hasImage: image != nil)
        if let ext = await externalContext() {
            context += L10n.s("\n\n<外部信息（只读）>\n\(ext)\n</外部信息>", "\n\n<external_context read_only=\"true\">\n\(ext)\n</external_context>")
        }
        // All channels get user memory + recent chat thread so routine watching isn't amnesic.
        // Small talk and tips get the broader memory slice + today's arc.
        let memoryLimit = (trigger.isChat || trigger.isTip) ? CompanionContext.memoryFacts : cfg.memory.factsInPrompt
        if memoryLimit > 0,
           let memory = memoryContext(CompanionContext.memoryQuery(ctx, journal: journal), memoryLimit) {
            context += "\n\n" + memory
        }
        if let thread = threadContext() { context += "\n\n" + thread }
        if trigger.isChat || trigger.isTip {
            if !perception.privacy.isBlocked,
               let today = CompanionContext.today(await CompanionContext.todayEntries(perception.journal)) {
                context += "\n\n" + today
            }
            if trigger.isChat, let days = CompanionContext.calendar(Date()) { context += "\n\n" + days }
        }
        let isChat = trigger.isChat
        let isTip = trigger.isTip
        let channel = InterruptGate.Channel.of(trigger: trigger.name)
        let sameThing = WatcherPolicy.sameThingWindow(cfg.interrupt.sameThingSeconds)
        let listed = WatcherPolicy.listed(recentRemarks, window: sameThing)
        let pending = isChat || isTip ? nil : WatcherPolicy.pending(recentRemarks)
        let pastChats = isChat ? await pastChats(excluding: listed) : []
        let sights = perception.privacy.isBlocked ? [] : WatcherPolicy.activeSights(recentSights)
        let user = WatcherPolicy.userMessage(trigger: trigger, context: context, recentRemarks: listed, pending: pending,
                                             pastChats: pastChats, recentSights: sights)
        let images = ChatImages.ability(cfg)
        let picturesLeft = imageBudget.allows(perDay: cfg.watcher.companion.imagesPerDay)
        var system = Persona.system() + "\n\n"
            + (isChat ? Persona.companionInstructions(images: (images.web && picturesLeft, images.generate && picturesLeft))
                      : isTip ? Persona.tipInstructions() : Persona.watcherInstructions())
        if let hint = pace.promptHint { system += "\n\n" + hint }
        let schema = isChat ? WatcherDecision.companionSchemaJSON : isTip ? WatcherDecision.tipSchemaJSON : WatcherDecision.schemaJSON

        var decision: WatcherDecision?
        var model = ""
        // Live session first (already holds the recent frames); any problem → the normal HTTP call.
        if let live, !isChat, !isTip, !perception.privacy.isBlocked {
            let t0 = Date()
            decision = await live.ask(
                user + L10n.s("\n（画面已通过实时画面流发给你，以最新一帧为准。）", "\n(Frames were streamed via Live Vision; use the latest frame.)"),
                system: system, timeout: cfg.roles.live?.firstEventTimeoutSeconds ?? 5)
            if decision != nil {
                model = "live:" + live.model
            } else {
                Metrics.log("live_fallback", ["trigger": trigger.name, "ms": Int(Date().timeIntervalSince(t0) * 1000),
                                              "error": String((await live.lastError ?? "busy/timeout").prefix(160))])
            }
        }
        do {
            // Low-frequency, high-judgment moments (tips & small talk) prefer the stronger chat model when available
            // and vision-compatible, falling back cleanly to the fast watcher model on timeout or failure.
            if decision == nil, let smart = Self.smartModel(for: trigger, hasImage: image != nil, config: cfg) {
                if let smartDecision = await Self.ask(within: cfg.watcher.deepLookTimeoutSeconds, smart,
                                                      system: system, user: user, image: image,
                                                      maxTokens: max(cfg.watcher.maxTokens, 2048), schema: schema) {
                    model = smart.model
                    decision = smartDecision
                }
            }
            if decision == nil {
                let r = try ProviderFactory.resolve(.watcher, config: cfg)
                model = r.model
                decision = try await Self.ask(r, system: system, user: user, image: image, maxTokens: cfg.watcher.maxTokens,
                                              schema: schema)
            }
            if !isChat, !isTip, let d = decision, d.needsDeepLook,
               let deep = Self.deepLookModel(cfg) {
                model += " → " + deep.model
                decision = await Self.ask(within: cfg.watcher.deepLookTimeoutSeconds, deep, system: system, user: user,
                                          image: image, maxTokens: 4096, schema: schema) ?? d
            }
        } catch {
            Log.app.error("watcher call failed: \(String(describing: error), privacy: .public)")
            Metrics.log("watcher_error", ["trigger": trigger.name, "error": String(describing: error).prefix(200).description])
            recordObservation(trigger: trigger.name, app: ctx.appName, outcome: .error,
                              summary: String(describing: error).prefix(120).description,
                              latencyMs: Int(Date().timeIntervalSince(start) * 1000))
            return
        }
        let latency = Int(Date().timeIntervalSince(start) * 1000)
        guard let d = decision else {
            Metrics.log("watcher_unparsable", ["trigger": trigger.name, "ms": latency])
            return
        }

        if !perception.privacy.isBlocked, !d.seen.isEmpty {
            WatcherPolicy.recordSight(&recentSights, app: ctx.appName, seen: d.seen)
        }

        // Implicit feedback: the screen shows the user acted on the previous remark → count it as accepted.
        if d.prevHandled == .yes, let p = pending {
            recordReaction(logID: p.id, topic: p.topic, .accepted, implicit: true, tip: p.isTip)
        }

        if d.speak {
            consecutiveSilents = 0
        } else if trigger == .keyframe || trigger == .appSettled {
            consecutiveSilents = min(consecutiveSilents + 1, 6)
        }

        var gateResult = "allowed"
        var fallbackAction: GateFallback.Action = .drop
        if d.speak {
            let verdict: InterruptGate.Verdict = WatcherPolicy.repeatBlock(
                d, listed: listed, all: recentRemarks, sameThingWindow: sameThing,
                topicWindow: cfg.interrupt.repeatTopicSeconds).map { .block($0) }
                ?? (isChat ? companionVerdict(situation())
                    : isTip ? tips.evaluate(value: d.value, topic: d.topic, situation: situation(), lastAnyRemark: lastRemarkAt)
                    : gate.evaluate(urgency: d.urgency, topic: d.topic, channel: channel, situation: situation()))
            if case .block(let why) = verdict {
                fallbackAction = GateFallback.decide(
                    blockReason: why, isChat: isChat, isTip: isTip, urgency: d.urgency,
                    tipValue: d.value, tipRequired: tips.requiredValue(), lastInboxAt: lastInboxAt)
                switch fallbackAction {
                case .deferUntilPause: gateResult = "deferred: " + why
                case .quietInbox: gateResult = "quiet_inbox: " + why
                case .drop: gateResult = "blocked: " + why
                }
            }
        } else {
            gateResult = "silent"
        }

        var logReason = d.logReason
        if isTip, d.speak { logReason += L10n.s("｜[价值] \(d.value)", " | [value] \(d.value)") }
        let worked = focus.workedFor(now: Date())
        let duringWork = isChat && CompanionGate.isDuringWork(worked)
        if duringWork { logReason += " | \(CompanionGate.workMarker) \(Int(worked / 60))m" }
        // A picture for small talk: fetched only once the line is cleared to go out. Failure → line alone.
        var picture: ChatImage?
        if isChat, d.speak, gateResult == "allowed", d.image != .none {
            let allowedKind = d.image == .web ? images.web : images.generate
            if !allowedKind || !imageBudget.allows(perDay: cfg.watcher.companion.imagesPerDay) {
                logReason += L10n.s("｜[配图] \(d.image.rawValue): not allowed", " | [image] \(d.image.rawValue): not allowed")
            } else {
                let (img, note) = await ChatImages.fetch(kind: d.image, query: d.imageQuery, config: cfg)
                picture = img
                logReason += L10n.s("｜[配图] \(d.image.rawValue) \(d.imageQuery)：\(note)", " | [image] \(d.image.rawValue) \(d.imageQuery): \(note)")
                if case .block(let why) = companionVerdict(situation()) {
                    gateResult = "stale: \(why) after picture"
                }
            }
        }
        let totalMs = Int(Date().timeIntervalSince(start) * 1000)

        let id = await log?.record(.init(ts: start, trigger: trigger.name, app: ctx.appName, context: user,
                                         speak: d.speak, urgency: d.urgency.rawValue, line: d.line, topic: d.topic,
                                         reason: logReason, gate: gateResult, latencyMs: totalMs, model: model),
                                   silentRate: cfg.watcher.sampleSilentRate)
        Metrics.log("watcher", ["trigger": trigger.name, "speak": d.speak, "urgency": d.urgency.rawValue,
                                "gate": gateResult, "ms": latency, "total_ms": totalMs,
                                "topic": d.topic, "sameAs": d.sameAs, "image": picture?.kind.rawValue ?? "-",
                                "prevHandled": pending == nil ? "-" : d.prevHandled.rawValue,
                                "value": isTip ? d.value : 0, "need": isTip ? tips.requiredValue() : 0])
        let obsOutcome: Observation.Outcome = !d.speak ? .silent : (gateResult == "allowed" || gateResult.hasPrefix("quiet_inbox:") || gateResult.hasPrefix("deferred:") ? .spoke : .blocked)
        let obsSummary = d.speak ? d.line : (logReason.isEmpty ? L10n.s("保持沉默", "Stayed silent") : logReason)
        let obsDetail: String? = d.speak ? (gateResult == "allowed" ? logReason : "\(gateResult) · \(logReason)") : nil
        recordObservation(trigger: trigger.name, app: ctx.appName, outcome: obsOutcome,
                          summary: obsSummary, detail: obsDetail, latencyMs: totalMs)

        guard d.speak, !paused, !perception.privacy.isBlocked else {
            if let f = picture?.file { try? FileManager.default.removeItem(at: f) }
            return
        }
        if gateResult == "allowed" {
            deliver(Remark(decision: d, logID: id, isChat: isChat, isTip: isTip, image: picture, delivery: .normal),
                    channel: channel, duringWork: duringWork)
        } else if fallbackAction == .deferUntilPause {
            let remark = Remark(decision: d, logID: id, isChat: isChat, isTip: isTip, image: picture, delivery: .normal)
            deferForTypingPause(remark, channel: channel, duringWork: duringWork, bundleID: ctx.bundleID)
        } else if fallbackAction == .quietInbox {
            deliver(Remark(decision: d, logID: id, isChat: isChat, isTip: isTip, image: picture, delivery: .inbox),
                    channel: channel, duringWork: duringWork)
        } else if let f = picture?.file {
            try? FileManager.default.removeItem(at: f)
        }
    }

    private func deliver(_ remark: Remark, channel: InterruptGate.Channel, duringWork: Bool) {
        if remark.delivery == .inbox {
            lastInboxAt = Date()
        } else {
            if remark.isChat { companion.recordSpoken() }
            else if remark.isTip { tips.recordShown() }
            else { gate.recordSpoken() }
            if remark.image != nil { imageBudget.record() }
        }
        recentRemarks.append(.init(id: remark.logID, line: remark.decision.line, topic: remark.decision.topic,
                                   urgency: remark.decision.urgency, reaction: nil, at: Date(),
                                   isChat: remark.isChat, isTip: remark.isTip, channel: channel,
                                   duringWork: duringWork, hasImage: remark.image != nil))
        if recentRemarks.count > 20 { recentRemarks.removeFirst() }
        onRemark?(remark)
    }

    /// When a worthwhile remark hits `typing`, wait briefly for the user to pause in the same app instead of dropping it.
    /// If they keep typing past `typingWaitMax`, fall back to a silent inbox note (unread dot, zero interruption).
    private func deferForTypingPause(_ remark: Remark, channel: InterruptGate.Channel, duringWork: Bool, bundleID: String) {
        deferredRemark = DeferredRemark(
            remark: remark, channel: channel, duringWork: duringWork, bundleID: bundleID,
            expiresAt: Date().addingTimeInterval(GateFallback.typingWaitMax)
        )
        scheduleDeferredCheck(after: 2.0)
    }

    private func scheduleDeferredCheck(after seconds: TimeInterval) {
        deferredWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushDeferredRemark() }
        }
        deferredWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func flushDeferredRemark() {
        deferredWork = nil
        guard let d = deferredRemark else { return }
        guard !paused, !perception.privacy.isBlocked,
              perception.context.current.bundleID == d.bundleID else {
            deferredRemark = nil
            return
        }
        let sit = situation()
        if !sit.isTyping && !sit.userBusy && !sit.inMeeting && !sit.isFullscreen {
            deferredRemark = nil
            deliver(d.remark, channel: d.channel, duringWork: d.duringWork)
            return
        }
        let now = Date()
        if now < d.expiresAt {
            scheduleDeferredCheck(after: 2.0)
            return
        }
        deferredRemark = nil
        // Still typing in the same app after waiting: leave a silent note in the chat thread instead of dropping.
        if !sit.inMeeting, lastInboxAt.map({ now.timeIntervalSince($0) >= GateFallback.inboxMinGap }) ?? true {
            var quiet = d.remark
            quiet.delivery = .inbox
            deliver(quiet, channel: d.channel, duringWork: d.duringWork)
        }
    }

    static func ask(_ r: ProviderFactory.Resolved, system: String, user: String, image: Data?,
                    maxTokens: Int, schema: String = WatcherDecision.schemaJSON) async throws -> WatcherDecision? {
        var content: [LLMContent] = [.text(user)]
        if let image { content.append(.image(image, mediaType: "image/jpeg")) }
        let structured = r.config.type != .openaiChat || (r.config.supportsJSONSchema ?? false)
        let req = LLMRequest(model: r.model, system: system, messages: [LLMMessage(role: .user, content: content)],
                             maxTokens: maxTokens, effort: r.effort,
                             jsonSchema: structured ? schema : nil, extraBodyJSON: r.extraBodyJSON)
        // Stop reading the moment the outcome is known (leaving the loop cancels the HTTP stream).
        var parser = WatcherStreamParser()
        let earlyExit = ProcessInfo.processInfo.environment["SIDERAY_NO_EARLY_EXIT"] == nil   // benchmark switch
        let t0 = Date()
        var decidedAt: Date?
        defer {
            // Benchmark mode: report when the decision was available vs when the stream ended.
            if !earlyExit {
                let ms = { (d: Date?) in d.map { String(Int($0.timeIntervalSince(t0) * 1000)) } ?? "-" }
                FileHandle.standardError.write(Data("EARLY decided_ms=\(ms(decidedAt)) end_ms=\(ms(Date()))\n".utf8))
            }
        }
        // Estimate input tokens (text ~3 chars/token + ~1200 vision tokens per screenshot) so early-exit
        // still charges a realistic token count against UsageTracker & maxDailyTokens.
        let estIn = max(1, (system.count + user.count) / 3) + (image != nil ? 1200 : 0)
        let stream = UsageContext.$kind.withValue(.watcher) {
            UsageContext.$estimatedInputTokens.withValue(estIn) { r.provider.stream(req) }
        }
        for try await ev in stream {
            guard case .textDelta(let t) = ev else { continue }
            let state = parser.feed(t)
            if decidedAt == nil, state != .undecided { decidedAt = Date() }
            guard earlyExit else { continue }
            switch state {
            case .silent:
                return .silent(prevHandled: parser.prevHandled, seen: parser.seen)
            case .remark(let d):
                return d
            case .undecided:
                continue
            }
        }
        return WatcherDecision.parse(parser.text)
    }

    /// Who takes a `needsDeepLook` decision: the chat model — only when it differs from the watcher
    /// (asking the same model again adds latency, not insight). Shared with `--eval`.
    static func deepLookModel(_ cfg: SideRayConfig) -> ProviderFactory.Resolved? {
        let r = try? ProviderFactory.resolve(.watcher, config: cfg)
        guard let deep = try? ProviderFactory.resolve(.chat, config: cfg),
              deep.model != r?.model || deep.provider.name != r?.provider.name else { return nil }
        return deep
    }

    /// Stronger model for low-frequency, judgment-heavy moments (tips & small talk), when `roles.chat`
    /// differs from `roles.watcher` and supports vision whenever an image is attached.
    static func smartModel(for trigger: WatchTrigger, hasImage: Bool, config cfg: SideRayConfig) -> ProviderFactory.Resolved? {
        guard trigger.isChat || trigger.isTip, let deep = deepLookModel(cfg) else { return nil }
        let visionOK = deep.config.supportsVision ?? (deep.config.type != .openaiChat)
        if hasImage && !visionOK { return nil }
        return deep
    }

    /// `ask` with a deadline; nil on timeout, error, or an unparsable answer.
    static func ask(within seconds: Double, _ r: ProviderFactory.Resolved, system: String, user: String,
                    image: Data?, maxTokens: Int, schema: String = WatcherDecision.schemaJSON) async -> WatcherDecision? {
        await withTaskGroup(of: WatcherDecision?.self) { group in
            group.addTask { try? await ask(r, system: system, user: user, image: image, maxTokens: maxTokens, schema: schema) }
            group.addTask { try? await Task.sleep(for: .seconds(max(1, seconds))); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func restartHeartbeat() {
        heartbeatTask?.cancel()
        let minutes = configStore.config.watcher.heartbeatMinutes
        guard minutes > 0 else { return }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled, let self else { return }
                if ActivityMonitor.idleSeconds() < self.configStore.config.watcher.idleStopSeconds {
                    self.fire(.heartbeat)
                }
            }
        }
    }

    // MARK: Tips (the tech-savvy friend)

    /// Latest remark of any kind except small talk (reminder or tip) — for "don't talk right after something else".
    private var lastRemarkAt: Date? {
        [gate.spokenAt.last, tips.shownAt.last].compactMap { $0 }.max()
    }

    /// Where a tip could make sense: work in front (not leisure, not a chat/mail window, not a meeting).
    private func isTipContext(_ ctx: ScreenContext) -> Bool {
        !ctx.bundleID.isEmpty && ctx.bundleID != Bundle.main.bundleIdentifier
            && !leisure.isLeisure(bundleID: ctx.bundleID, url: ctx.url)
            && !SendGuard.appliesTo(ctx.bundleID) && !MeetingDetector.inMeeting(ctx)
    }

    private var tipsOn: Bool {
        let cfg = configStore.config.watcher
        return cfg.enabled && Self.tipsEnabled(cfg, usage: perception.usage, paceOffset: pace.offset)
            && !paused && !perception.privacy.isBlocked
    }

    /// The user's explicit choice, else on for people who write code (seen in the last week's timeline)
    /// or when the user is in active proactive pace (`paceOffset < 0`).
    nonisolated static func tipsEnabled(_ cfg: WatcherConfig, usage: UsageProfile, paceOffset: Int = 0) -> Bool {
        cfg.tips ?? (usage.isDeveloper || paceOffset < 0)
    }

    /// Small talk's gate with what only the app knows: the current work stretch and whether it's late for this user.
    private func companionVerdict(_ sit: InterruptGate.Situation) -> InterruptGate.Verdict {
        companion.evaluate(situation: sit, lastAnyRemark: lastRemarkAt, workedFor: focus.workedFor(now: Date()),
                           night: perception.usage.isNight(Date()))
    }

    /// Done with work for now: on leisure content for a while (for the end-of-day debrief).
    func windingDown(now: Date = Date()) -> Bool { focus.leisureFor(now: now) >= 10 * 60 }

    /// Typed in a work app, then stopped: once the pause has lasted `TipMoments.pauseSeconds` (and they're still
    /// there, on the same app), it's a moment to look for a tip. Armed by keyframes (the screen settles right
    /// after typing stops), so there's no polling.
    private func notePause(_ ctx: ScreenContext) {
        guard tipsOn, isTipContext(ctx) else { return }
        let sinceKey = activity.secondsSinceKey()
        guard sinceKey < TipMoments.typedWithin else { return }
        let bundle = ctx.bundleID
        let app = ctx.appName
        pauseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.tipsOn else { return }
                let now = self.perception.context.current
                guard now.bundleID == bundle, self.isTipContext(now),
                      self.activity.secondsSinceKey() >= TipMoments.pauseSeconds,
                      ActivityMonitor.idleSeconds() < 60,
                      Date().timeIntervalSince(self.lastPauseCheck) >= TipMoments.pauseRecheck else { return }
                self.lastPauseCheck = Date()
                self.fire(.tip(.pause(app: app)))
            }
        }
        pauseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, TipMoments.pauseSeconds - sinceKey) + 0.3, execute: work)
    }

    /// Bouncing between code and lookup pages → probably stuck; give the new page a few seconds to render first.
    private func noteStuck(_ ctx: ScreenContext) {
        guard tipsOn, !ctx.browserLookupPending,
              stuck.note(StuckDetector.place(bundleID: ctx.bundleID, url: ctx.url), at: Date()) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + TipMoments.stuckSettleSeconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.tipsOn else { return }
                self.fire(.tip(.stuck))
            }
        }
    }

    // MARK: Friend mode (small talk)

    /// Screen woke / session unlocked: the user is (probably) back.
    func noteWake() { noteActivity(perception.context.current) }

    /// Feed the focus tracker on every event (cheap); schedule small talk when a natural moment shows up.
    private func noteActivity(_ ctx: ScreenContext) {
        let cc = configStore.config.watcher.companion
        let inputAt = Date().addingTimeInterval(-ActivityMonitor.idleSeconds())
        let cfg = configStore.config
        let isLeisure = leisure.isLeisure(bundleID: ctx.bundleID, url: ctx.url)
        if !isLeisure, cc.enabled, cfg.watcher.enabled, !paused, !perception.privacy.isBlocked {
            leisure.learnIfNeeded(ctx, config: cfg)
        }
        let reason = focus.note(inputAt: inputAt, app: ctx.appName, isLeisure: isLeisure,
                                awayMinutes: cc.awayMinutes, focusMinutes: cc.focusMinutes)
        guard cc.enabled, cfg.watcher.enabled, !paused else { return }
        // Always track where they are; a back/break moment takes precedence over a plain switch.
        noteSwitch(ctx, cooldownMinutes: reason == nil ? cc.switchMinutes : 0)
        // Let them settle first (unlocking, picking a video…); still active then → ask.
        if let reason {
            if case .back = reason { scheduleChat(reason, after: 30) } else { scheduleChat(reason, after: 15) }
        }
    }

    /// Moved to another site/app and stayed there → a task boundary worth considering for a word.
    private func noteSwitch(_ ctx: ScreenContext, cooldownMinutes: Double) {
        guard !ctx.browserLookupPending else { return }
        let key = LeisureClassifier.learnKey(bundleID: ctx.bundleID, url: ctx.url) ?? ctx.bundleID
        guard !key.isEmpty, key != place else { return }
        let from = placeName
        let to = perception.privacy.isBlocked || !key.hasPrefix("site:") ? ctx.appName : String(key.dropFirst(5))
        place = key
        placeName = to
        switchWork?.cancel()
        guard cooldownMinutes > 0, !from.isEmpty, from != to else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.place == key, !self.chatMomentActive,
                      Date().timeIntervalSince(self.lastSwitchMoment) >= cooldownMinutes * 60 else { return }
                self.lastSwitchMoment = Date()
                self.scheduleChat(.switched(from: from, to: to), after: 0)
            }
        }
        switchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + CompanionGate.switchSettleSeconds, execute: work)
    }

    /// A chat moment is scheduled or waiting out an obstacle → don't start another one on top.
    private var chatMomentActive: Bool { chatDeadline.map { Date() < $0 } ?? false }

    /// A passing obstacle (typing, another call, just spoke…) → try the same moment again shortly, like a friend
    /// waiting for you to finish your sentence. Returns whether a retry was scheduled.
    @discardableResult
    private func retryChat(_ reason: ChatReason, because why: String) -> Bool {
        guard CompanionGate.isPassing(why), let deadline = chatDeadline, Date() < deadline else {
            chatDeadline = nil
            return false
        }
        scheduleChat(reason, after: CompanionGate.retryEverySeconds, retry: true)
        return true
    }

    private func scheduleChat(_ reason: ChatReason, after seconds: Double, retry: Bool = false) {
        if !retry { chatDeadline = Date().addingTimeInterval(seconds + CompanionGate.patienceSeconds) }
        chatWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Not at the keyboard right now → wait for them (within the patience window).
                if ActivityMonitor.idleSeconds() >= 60 {
                    if !self.retryChat(reason, because: "user idle") {
                        Metrics.log("watcher_skip", ["trigger": WatchTrigger.chat(reason).name, "reason": "user idle"])
                    }
                    return
                }
                self.fire(.chat(reason))
            }
        }
        chatWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// The randomized "just chat" moment: follows `companion.ambientMean` (adapts to warmth & explicit pace), no polling.
    private func restartAmbient(force: Bool = false) {
        let cc = configStore.config.watcher.companion
        if !force, ambientTask != nil, ambientConfig == cc { return }
        ambientConfig = cc
        ambientTask?.cancel()
        ambientTask = nil
        guard cc.enabled, cc.ambientMeanMinutes > 0 else { return }
        ambientTask = Task { [weak self] in
            while !Task.isCancelled {
                let mean = self?.companion.ambientMean(night: self?.perception.usage.isNight(Date()) ?? false) ?? cc.ambientMeanMinutes
                try? await Task.sleep(for: .seconds(LeisureClassifier.ambientDelay(meanMinutes: mean)))
                guard !Task.isCancelled, let self else { return }
                if !self.chatMomentActive { self.scheduleChat(.ambient, after: 0) }
            }
        }
    }

    /// Small talk from the last few days (older than what's already listed) → continuity across days.
    private func pastChats(excluding listed: [WatcherPolicy.RecentRemark]) async -> [WatcherPolicy.RecentRemark] {
        guard let log else { return [] }
        let ids = Set(listed.compactMap(\.id))
        let records = await log.recent(limit: 300, since: Date().addingTimeInterval(-3 * 86400))
        return records
            .filter { WatchTrigger.isChatName($0.trigger) && $0.speak && $0.gate == "allowed" && !ids.contains($0.id) }
            .sorted { $0.ts < $1.ts }
            .suffix(5)
            .map { .init(id: $0.id, line: $0.line ?? "", topic: $0.topic ?? L10n.s("闲聊", "small talk"), urgency: .low,
                         reaction: $0.reaction, at: $0.ts, isChat: true) }
    }

    /// Re-apply the last week's feedback to the gate after a restart.
    private func restoreFeedback() async {
        guard let log else { return }
        let week = Date().addingTimeInterval(-InterruptGate.dismissalMemory)
        let records = await log.recent(limit: 2000, since: week)
        for r in records.sorted(by: { $0.ts < $1.ts }) {
            guard let reaction = r.reaction.flatMap(Reaction.init(rawValue:)), let topic = r.topic else { continue }
            let chat = WatchTrigger.isChatName(r.trigger)
            if !WatchTrigger.isTipName(r.trigger) {
                gate.record(reaction, topic: topic, channel: chat ? nil : .of(trigger: r.trigger), at: r.ts)
            }
        }
        companion.restore(records)
        tips.restore(records)
        for r in records.sorted(by: { $0.ts < $1.ts })
        where WatchTrigger.isChatName(r.trigger) && r.gate == "allowed"
            && ((r.reason ?? "").contains("[配图]") || (r.reason ?? "").contains("[image]"))
            && ((r.reason ?? "").contains("web: ok") || (r.reason ?? "").contains("generate: ok")) {
            imageBudget.record(r.ts)
            if let reaction = r.reaction.flatMap(Reaction.init(rawValue:)) { imageBudget.record(reaction, at: r.ts) }
        }
        // Remember what was said recently, so a restart doesn't reset the repeat guard.
        let window = max(WatcherPolicy.sameThingWindow(configStore.config.interrupt.sameThingSeconds),
                         configStore.config.interrupt.repeatTopicSeconds)
        let restored = records.filter { $0.speak && $0.gate == "allowed" && Date().timeIntervalSince($0.ts) < window }
            .sorted { $0.ts < $1.ts }
            .map { WatcherPolicy.RecentRemark(id: $0.id, line: $0.line ?? "", topic: $0.topic ?? L10n.s("其他", "other"),
                                              urgency: $0.urgency.flatMap(Urgency.init(rawValue:)) ?? .low,
                                              reaction: $0.reaction, at: $0.ts,
                                              isChat: WatchTrigger.isChatName($0.trigger),
                                              isTip: WatchTrigger.isTipName($0.trigger),
                                              channel: .of(trigger: $0.trigger),
                                              duringWork: ($0.reason ?? "").contains(CompanionGate.workMarker)) }
        if recentRemarks.isEmpty { recentRemarks = Array(restored.suffix(20)) }
        await log.prune(olderThanDays: 30)
    }
}

enum GateTopic {
    static func same(_ a: String, _ b: String) -> Bool { InterruptGate.normalize(a) == InterruptGate.normalize(b) }
}

/// memory/feedback.md — read into the persona so the model learns what not to say.
enum FeedbackMemory {
    static func append(_ line: String, dir: URL = Paths.memoryDir) {
        let url = dir.appendingPathComponent("feedback.md")
        let entry = "- \(DailyGoal.dayKey(Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(entry.utf8))
            try? h.close()
        } else {
            try? Data(entry.utf8).write(to: url)
        }
    }
}
