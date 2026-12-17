import Foundation

enum WatchTrigger: Equatable, Sendable {
    case appSettled
    case keyframe
    case errorText(String)
    case preSend(String)
    case heartbeat
    /// Friend mode: a natural moment for small talk (separate prompt, gate and budget).
    case chat(ChatReason)

    var name: String {
        switch self {
        case .appSettled: "app_settled"
        case .keyframe: "keyframe"
        case .errorText: "error_text"
        case .preSend: "pre_send"
        case .heartbeat: "heartbeat"
        case .chat(let r): "chat_" + r.name
        }
    }

    var isChat: Bool { if case .chat = self { true } else { false } }
    static func isChatName(_ name: String) -> Bool { name.hasPrefix("chat_") }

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
    /// Should a trigger result in a model call right now?
    static func shouldCall(_ t: WatchTrigger, enabled: Bool, paused: Bool, privacyBlocked: Bool,
                           idleSeconds: Double, idleStop: Double, inFlight: Bool,
                           sinceLastCall: Double, minInterval: Double, gateCouldAllow: Bool) -> String? {
        if !enabled { return "disabled" }
        if paused { return "paused" }
        if privacyBlocked { return "privacy" }
        if idleSeconds > idleStop && !t.isPriority { return "user idle" }
        if !gateCouldAllow { return "gate closed" }
        if inFlight { return "in flight" }
        if !t.isPriority && sinceLastCall < minInterval { return "min interval" }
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
    }

    static let maxListedRemarks = 6
    /// How long after a remark the watcher still asks whether the user acted on it.
    static let handledWindow: TimeInterval = 600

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
                            pending: RecentRemark? = nil, pastChats: [RecentRemark] = [], now: Date = Date()) -> String {
        var s = context + "\n\n" + L10n.s("[触发原因] ", "[Trigger] ") + trigger.describe
        if !pastChats.isEmpty {
            s += L10n.s("\n\n[前几天的闲聊]（多久前 · 用户反应；可以接着聊，但别重复）\n",
                        "\n\n[Past small talk] (how long ago · user reaction; ok to follow up, don't repeat)\n")
            s += pastChats.map {
                let react = $0.reaction ?? L10n.s("未知", "unknown")
                return L10n.s("\(ago($0.at, now: now)) · \(react)：\($0.line)", "\(ago($0.at, now: now)) · \(react): \($0.line)")
            }.joined(separator: "\n")
        }
        if !recentRemarks.isEmpty {
            s += L10n.s("\n\n[你最近主动说过的话]（编号 · 多久前 · 用户反应；同一件事不要再说，sameAs 填编号）\n",
                        "\n\n[Your recent remarks] (# · how long ago · user reaction; don't repeat the same thing — set sameAs to its #)\n")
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

    /// Only screenshot-based, non-urgent remarks get a second opinion: misreads happen on screenshots, while
    /// error/pre-send remarks are text-evidenced, and `high` means "say it now or it's too late" (a 5–8 s
    /// verification would arrive after the Enter key). Repeated high remarks are handled by `sameAs`.
    /// Small talk isn't verified: the verifier's bar ("useful, user unaware") is the wrong question for it.
    static func shouldVerify(_ t: WatchTrigger, hasImage: Bool, urgency: Urgency) -> Bool {
        t.wantsImage && hasImage && urgency < .high && !t.isChat
    }

    static func verifyMessage(user: String, candidate d: WatcherDecision) -> String {
        let tail = L10n.s("\n\n按要求只输出 JSON。", "\n\nOutput JSON only as instructed.")
        let base = user.replacingOccurrences(of: tail, with: "")
        if L10n.isEnglish {
            return base + """


            [Needs verification] A faster model looked at this screen and wants to tell the user: "\(d.line)"
            (urgency \(d.urgency.rawValue); it saw: \(d.seen.isEmpty ? "unspecified" : d.seen); reason: \(d.reason.isEmpty ? "unspecified" : d.reason))
            You are the verifier — inspect the screenshot independently. Keep (speak=true) only if ALL hold: the issue is actually on screen; it is genuinely useful right now and the user is likely unaware; it is NOT something the user is doing intentionally (e.g. their own automation or a confirmed deletion).
            If keeping it, you may tighten `line` to be more accurate and concise, and set `urgency` as you see fit. If any check fails, set speak=false.

            Output JSON only as instructed.
            """
        }
        return base + """


        [待复核] 一个较快的模型看了同一画面，想主动对用户说：「\(d.line)」
        （紧急度 \(d.urgency.rawValue)；它看到：\(d.seen.isEmpty ? "未说明" : d.seen)；理由：\(d.reason.isEmpty ? "未说明" : d.reason)）
        你是复核者，自己看截图独立判断。只有同时满足才保留（speak=true）：屏幕上确实有这件事；对用户此刻真的有用、用户自己可能没意识到；不是用户自己有意在做的事（例如用户自己在跑的自动化、自己确认过的删除）。
        保留时可以改写 line，让它更准、更短；urgency 按你的判断填。任何一条不满足就 speak=false。

        按要求只输出 JSON。
        """
    }

    enum VerifyOutcome: Equatable {
        case kept(WatcherDecision)        // verifier agreed (possibly rewording / re-rating)
        case vetoed(reason: String)       // verifier said don't speak
        case unverified(WatcherDecision)  // timeout / error → first verdict stands (fail-open)

        var label: String {
            switch self { case .kept: "kept"; case .vetoed: "vetoed"; case .unverified: "unverified" }
        }

        var logReason: String {
            switch self {
            case .kept(let d): d.logReason
            case .vetoed(let r): r
            case .unverified(let d): d.logReason + L10n.s("｜[复核] 超时或失败", " | [verify] timed out or failed")
            }
        }
    }

    static func applyVerification(first: WatcherDecision, second: WatcherDecision?) -> VerifyOutcome {
        guard let v = second else { return .unverified(first) }
        let prefix = L10n.s("[初判] \(first.logReason)｜[复核] ", "[first] \(first.logReason) | [verify] ")
        guard v.speak else {
            return .vetoed(reason: prefix + (v.seen.isEmpty
                                             ? L10n.s("否决", "vetoed")
                                             : L10n.s("否决，看到：" + v.seen, "vetoed, saw: " + v.seen)))
        }
        var d = first
        d.line = v.line
        d.urgency = v.urgency
        if !v.topic.isEmpty && v.topic != "其他" && v.topic.lowercased() != "other" { d.topic = v.topic }
        d.reason = L10n.s("[初判] \(first.line)｜[复核] ", "[first] \(first.line) | [verify] ")
            + (v.reason.isEmpty ? L10n.s("保留", "kept") : v.reason)
        return .kept(d)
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
        /// Small talk can come with a picture (already fetched and stored locally).
        var image: ChatImage? = nil
    }

    var onRemark: ((Remark) -> Void)?
    var situation: () -> InterruptGate.Situation = { .init() }
    /// Extra read-only context (MCP resources such as today's calendar).
    var externalContext: () async -> String? = { nil }
    /// Long-term memory: facts relevant to a query (small talk only; nil = none / memory off).
    var memoryContext: (String) -> String? = { _ in nil }

    private let configStore: ConfigStore
    private let perception: PerceptionHub
    private let activity: ActivityMonitor
    let log: InterventionLog?
    private(set) var gate: InterruptGate
    private(set) var companion: CompanionGate
    private var focus = FocusTracker()
    private var chatWork: DispatchWorkItem?
    private var ambientTask: Task<Void, Never>?
    private var ambientConfig: CompanionConfig?
    private var imageBudget = ChatImageBudget()

    private var paused = false
    private var inFlight = false
    private var pendingPriority: WatchTrigger?
    private var lastCallAt: Date = .distantPast
    private var settleWork: DispatchWorkItem?
    private var preSendWork: DispatchWorkItem?
    private var heartbeatTask: Task<Void, Never>?
    private var lastBundle = ""
    private var lastTail: [String: String] = [:]
    private var lastPreSendChecked = ""
    private var recentRemarks: [WatcherPolicy.RecentRemark] = []

    init(configStore: ConfigStore, perception: PerceptionHub, activity: ActivityMonitor) {
        self.configStore = configStore
        self.perception = perception
        self.activity = activity
        gate = InterruptGate(config: configStore.config.interrupt)
        companion = CompanionGate(config: configStore.config.watcher.companion)
        log = try? InterventionLog(url: Paths.home.appendingPathComponent("interventions.sqlite"))
        Task { await self.restoreFeedback() }
        configureLive(configStore.config)
    }

    func apply(config: SideRayConfig) {
        gate.config = config.interrupt
        companion.config = config.watcher.companion
        restartHeartbeat()
        restartAmbient()
        configureLive(config)
    }

    func setPaused(_ p: Bool) {
        paused = p
        if p {
            settleWork?.cancel(); preSendWork?.cancel(); chatWork?.cancel()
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
        if ctx.bundleID != lastBundle {
            lastBundle = ctx.bundleID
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
            lastTail[key] = tail
            let snippet = ErrorRadar.detect(added, before: old)
            if Self.debugRadar {
                Metrics.log("radar", ["title": ctx.windowTitle ?? "", "old": old.count, "new": tail.count,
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
        // Live on: push the frame into the session first, so the decision turn sees it.
        if let live, !paused, configStore.config.watcher.enabled, !perception.privacy.isBlocked,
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

    func recordReaction(logID: Int64?, topic: String, _ reaction: Reaction, implicit: Bool = false, chat: Bool = false) {
        gate.record(reaction, topic: topic)
        if chat { companion.record(reaction) }
        if let i = recentRemarks.lastIndex(where: { $0.id == logID && $0.topic == topic }),
           reaction.outranks(recentRemarks[i].reaction.flatMap(Reaction.init(rawValue:))) {
            recentRemarks[i].reaction = reaction.rawValue
        }
        if let logID, let log { Task { await log.setReaction(logID, reaction) } }
        Metrics.log("reaction", ["reaction": reaction.rawValue, "topic": topic, "implicit": implicit, "chat": chat])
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
        let sit = situation()
        let skip = WatcherPolicy.shouldCall(
            trigger, enabled: cfg.watcher.enabled, paused: paused, privacyBlocked: perception.privacy.isBlocked,
            idleSeconds: ActivityMonitor.idleSeconds(), idleStop: cfg.watcher.idleStopSeconds, inFlight: inFlight,
            sinceLastCall: Date().timeIntervalSince(lastCallAt), minInterval: cfg.watcher.minCallIntervalSeconds,
            gateCouldAllow: trigger.isChat
                ? companion.evaluate(situation: sit, lastAnyRemark: gate.spokenAt.last, workedFor: focus.workedFor(now: Date())).allowed
                : gate.couldAllow(maxUrgency: .high, situation: sit))
        if let skip {
            if skip == "in flight" && trigger.isPriority { pendingPriority = trigger }
            if trigger.isPriority { Metrics.log("watcher_skip", ["trigger": trigger.name, "reason": skip]) }
            return
        }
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
        if trigger.isChat {
            let query = ([ctx.appName, ctx.windowTitle ?? "", ctx.url ?? ""] + journal.suffix(10).compactMap(\.title))
                .joined(separator: " ")
            if let memory = memoryContext(query) { context += "\n\n" + memory }
        }
        let isChat = trigger.isChat
        let listed = WatcherPolicy.listed(recentRemarks, window: cfg.interrupt.sameThingSeconds)
        let pending = isChat ? nil : WatcherPolicy.pending(recentRemarks)
        let pastChats = isChat ? await pastChats(excluding: listed) : []
        let user = WatcherPolicy.userMessage(trigger: trigger, context: context, recentRemarks: listed, pending: pending,
                                             pastChats: pastChats)
        let images = ChatImages.ability(cfg)
        let system = Persona.system() + "\n\n"
            + (isChat ? Persona.companionInstructions(images: (images.web && imageBudget.allows(perDay: cfg.watcher.companion.imagesPerDay),
                                                               images.generate && imageBudget.allows(perDay: cfg.watcher.companion.imagesPerDay)))
                      : Persona.watcherInstructions())
        let schema = isChat ? WatcherDecision.companionSchemaJSON : WatcherDecision.schemaJSON

        var decision: WatcherDecision?
        var model = ""
        var escalated = false
        // The stronger model: the verifier if configured, else the chat model (when it differs from the watcher).
        let verifier = try? ProviderFactory.resolve(.verifier, config: cfg)
        // Live session first (already holds the recent frames); any problem → the normal HTTP call.
        if let live, !isChat, !perception.privacy.isBlocked {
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
            if decision == nil {
                let r = try ProviderFactory.resolve(.watcher, config: cfg)
                model = r.model
                decision = try await Self.ask(r, system: system, user: user, image: image, maxTokens: cfg.watcher.maxTokens,
                                              schema: schema)
            }
            if !isChat, let d = decision, d.needsDeepLook,
               let deep = Self.deepLookModel(cfg, verifier: verifier) {
                model += " → " + deep.model
                escalated = true
                decision = await Self.ask(within: cfg.watcher.verifyTimeoutSeconds, deep, system: system, user: user,
                                          image: image, maxTokens: 4096) ?? d
            }
        } catch {
            Log.app.error("watcher call failed: \(String(describing: error), privacy: .public)")
            Metrics.log("watcher_error", ["trigger": trigger.name, "error": String(describing: error).prefix(200).description])
            return
        }
        let latency = Int(Date().timeIntervalSince(start) * 1000)
        guard var d = decision else {
            Metrics.log("watcher_unparsable", ["trigger": trigger.name, "ms": latency])
            return
        }

        // Implicit feedback: the screen shows the user acted on the previous remark → count it as accepted.
        if d.prevHandled == .yes, let p = pending {
            recordReaction(logID: p.id, topic: p.topic, .accepted, implicit: true)
        }

        var gateResult = "allowed"
        if d.speak {
            let verdict: InterruptGate.Verdict = WatcherPolicy.repeatBlock(
                d, listed: listed, all: recentRemarks, sameThingWindow: cfg.interrupt.sameThingSeconds,
                topicWindow: cfg.interrupt.repeatTopicSeconds).map { .block($0) }
                ?? (isChat ? companion.evaluate(situation: situation(), lastAnyRemark: gate.spokenAt.last, workedFor: focus.workedFor(now: Date()))
                           : gate.evaluate(urgency: d.urgency, topic: d.topic, situation: situation()))
            if case .block(let why) = verdict { gateResult = "blocked: " + why }
        } else {
            gateResult = "silent"
        }

        // Second opinion: a cheap model's screenshot-based remark is double-checked by the stronger one
        // before it interrupts the user (only when it would actually be shown).
        var logReason = d.logReason
        var verify = "-"
        if d.speak, gateResult == "allowed", !escalated, let v = verifier,
           WatcherPolicy.shouldVerify(trigger, hasImage: image != nil, urgency: d.urgency) {
            model += " ✓ " + v.model
            let t0 = Date()
            let second = await Self.ask(within: cfg.watcher.verifyTimeoutSeconds, v, system: system,
                                        user: WatcherPolicy.verifyMessage(user: user, candidate: d),
                                        image: image, maxTokens: 4096)
            let outcome = WatcherPolicy.applyVerification(first: d, second: second)
            verify = outcome.label + " \(Int(Date().timeIntervalSince(t0) * 1000))ms"
            logReason = outcome.logReason
            switch outcome {
            case .vetoed:
                gateResult = "vetoed by verifier"
            case .kept(let final), .unverified(let final):
                d = final
                if case .block(let why) = gate.evaluate(urgency: d.urgency, topic: d.topic, situation: situation()) {
                    gateResult = "blocked: " + why
                }
            }
            // The user moved on while we were double-checking → the remark no longer fits the screen.
            if gateResult == "allowed", perception.context.current.bundleID != ctx.bundleID {
                gateResult = "stale: app changed during verify"
            }
        }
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
                if case .block(let why) = companion.evaluate(situation: situation(), lastAnyRemark: gate.spokenAt.last, workedFor: focus.workedFor(now: Date())) {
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
                                "gate": gateResult, "ms": latency, "total_ms": totalMs, "verify": verify,
                                "topic": d.topic, "sameAs": d.sameAs, "image": picture?.kind.rawValue ?? "-",
                                "prevHandled": pending == nil ? "-" : d.prevHandled.rawValue])

        guard d.speak, gateResult == "allowed", !paused, !perception.privacy.isBlocked else { return }
        if isChat { companion.recordSpoken() } else { gate.recordSpoken() }
        if picture != nil { imageBudget.record() }
        recentRemarks.append(.init(id: id, line: d.line, topic: d.topic, urgency: d.urgency, reaction: nil, at: Date(),
                                   isChat: isChat))
        if recentRemarks.count > 20 { recentRemarks.removeFirst() }
        onRemark?(Remark(decision: d, logID: id, isChat: isChat, image: picture))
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
        for try await ev in r.provider.stream(req) {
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

    /// `ask` with a deadline; nil on timeout, error, or an unparsable answer.
    /// Who takes a `needsDeepLook` decision: the verifier if configured, else the chat model — only when it differs
    /// from the watcher (asking the same model again adds latency, not insight). Shared with `--eval`.
    static func deepLookModel(_ cfg: SideRayConfig, verifier: ProviderFactory.Resolved?) -> ProviderFactory.Resolved? {
        let r = try? ProviderFactory.resolve(.watcher, config: cfg)
        guard let deep = verifier ?? (try? ProviderFactory.resolve(.chat, config: cfg)),
              deep.model != r?.model || deep.provider.name != r?.provider.name else { return nil }
        return deep
    }

    static func ask(within seconds: Double, _ r: ProviderFactory.Resolved, system: String, user: String,
                    image: Data?, maxTokens: Int) async -> WatcherDecision? {
        await withTaskGroup(of: WatcherDecision?.self) { group in
            group.addTask { try? await ask(r, system: system, user: user, image: image, maxTokens: maxTokens) }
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

    // MARK: Friend mode (small talk)

    /// Screen woke / session unlocked: the user is (probably) back.
    func noteWake() { noteActivity(perception.context.current) }

    /// Feed the focus tracker on every event (cheap); schedule small talk when a natural moment shows up.
    private func noteActivity(_ ctx: ScreenContext) {
        let cc = configStore.config.watcher.companion
        let inputAt = Date().addingTimeInterval(-ActivityMonitor.idleSeconds())
        let leisure = LeisureClassifier.isLeisure(bundleID: ctx.bundleID, url: ctx.url)
        guard let reason = focus.note(inputAt: inputAt, app: ctx.appName, isLeisure: leisure,
                                      awayMinutes: cc.awayMinutes, focusMinutes: cc.focusMinutes),
              cc.enabled, configStore.config.watcher.enabled, !paused else { return }
        // Let them settle first (unlocking, picking a video…); still active then → ask.
        if case .back = reason { scheduleChat(reason, after: 30) } else { scheduleChat(reason, after: 15) }
    }

    private func scheduleChat(_ reason: ChatReason, after seconds: Double) {
        chatWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, ActivityMonitor.idleSeconds() < 60 else { return }
                self.fire(.chat(reason))
            }
        }
        chatWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// The randomized "just chat" moment: one sleep per ~45 min, no polling. Restarted only when its config changes.
    private func restartAmbient() {
        let cc = configStore.config.watcher.companion
        if ambientTask != nil, ambientConfig == cc { return }
        ambientConfig = cc
        ambientTask?.cancel()
        ambientTask = nil
        guard cc.enabled, cc.ambientMeanMinutes > 0 else { return }
        ambientTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(LeisureClassifier.ambientDelay(meanMinutes: cc.ambientMeanMinutes)))
                guard !Task.isCancelled, let self else { return }
                if ActivityMonitor.idleSeconds() < 60 { self.fire(.chat(.ambient)) }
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
        for r in records {
            guard let reaction = r.reaction.flatMap(Reaction.init(rawValue:)), let topic = r.topic else { continue }
            gate.record(reaction, topic: topic, at: r.ts)
        }
        companion.restore(records.filter { Date().timeIntervalSince($0.ts) < 2 * 86400 })
        for r in records.sorted(by: { $0.ts < $1.ts })
        where WatchTrigger.isChatName(r.trigger) && r.gate == "allowed"
            && ((r.reason ?? "").contains("[配图]") || (r.reason ?? "").contains("[image]"))
            && ((r.reason ?? "").hasSuffix("web: ok") || (r.reason ?? "").hasSuffix("generate: ok")) {
            imageBudget.record(r.ts)
        }
        // Remember what was said recently, so a restart doesn't reset the repeat guard.
        let window = max(configStore.config.interrupt.sameThingSeconds, configStore.config.interrupt.repeatTopicSeconds)
        let restored = records.filter { $0.speak && $0.gate == "allowed" && Date().timeIntervalSince($0.ts) < window }
            .sorted { $0.ts < $1.ts }
            .map { WatcherPolicy.RecentRemark(id: $0.id, line: $0.line ?? "", topic: $0.topic ?? L10n.s("其他", "other"),
                                              urgency: $0.urgency.flatMap(Urgency.init(rawValue:)) ?? .low,
                                              reaction: $0.reaction, at: $0.ts,
                                              isChat: WatchTrigger.isChatName($0.trigger)) }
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
