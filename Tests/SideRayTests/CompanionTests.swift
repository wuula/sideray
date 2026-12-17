import Foundation
import Testing
@testable import SideRay

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()

/// 2027-01-13 (Wednesday) at the given local time.
private func at(_ h: Int, _ m: Int = 0, day: Int = 13) -> Date {
    cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: h, minute: m))!
}

@Suite struct CompanionGateTests {
    typealias S = InterruptGate.Situation

    func gate(_ mutate: (inout CompanionConfig) -> Void = { _ in }) -> CompanionGate {
        var c = CompanionConfig()
        c.enabled = true
        mutate(&c)
        return CompanionGate(config: c)
    }

    func eval(_ g: CompanionGate, _ now: Date, _ s: S = S(), last: Date? = nil) -> InterruptGate.Verdict {
        g.evaluate(situation: s, lastAnyRemark: last, now: now, calendar: cal)
    }

    @Test func offByDefault() {
        #expect(CompanionConfig().enabled == false)
        #expect(eval(CompanionGate(config: CompanionConfig()), at(14)) == .block("companion off"))
        #expect(eval(gate(), at(14)) == .allow)
    }

    @Test func quietHoursWrapMidnight() {
        #expect(CompanionGate.inQuietHours(at(23, 30), start: "23:00", end: "09:00", calendar: cal))
        #expect(CompanionGate.inQuietHours(at(8, 59), start: "23:00", end: "09:00", calendar: cal))
        #expect(!CompanionGate.inQuietHours(at(9), start: "23:00", end: "09:00", calendar: cal))
        #expect(!CompanionGate.inQuietHours(at(12), start: "23:00", end: "09:00", calendar: cal))
        #expect(CompanionGate.inQuietHours(at(13, 30), start: "13:00", end: "14:00", calendar: cal))
        #expect(!CompanionGate.inQuietHours(at(14), start: "13:00", end: "14:00", calendar: cal))
        #expect(!CompanionGate.inQuietHours(at(3), start: nil, end: "09:00", calendar: cal))
        #expect(!CompanionGate.inQuietHours(at(3), start: "25:00", end: "09:00", calendar: cal))
        #expect(!CompanionGate.inQuietHours(at(3), start: "09:00", end: "09:00", calendar: cal))
        #expect(eval(gate(), at(23, 30)) == .block("quiet hours"))
    }

    @Test func neverInterruptsFocusedOrBusyUser() {
        let g = gate()
        #expect(eval(g, at(14), S(userBusy: true)) == .block("user busy"))
        #expect(eval(g, at(14), S(inMeeting: true)) == .block("in meeting"))
        #expect(eval(g, at(14), S(isFullscreen: true)) == .block("fullscreen"))
        #expect(eval(g, at(14), S(isTyping: true)) == .block("typing"))
        #expect(eval(g, at(14), last: at(13, 57)) == .block("just spoke"))
        #expect(eval(g, at(14), last: at(13, 50)) == .allow)
    }

    @Test func gapDoublesWhenIgnoredAndResetsOnEngagement() {
        var g = gate()   // 30 min
        g.recordSpoken(at: at(10))
        #expect(eval(g, at(10, 29)) == .block("chat gap 30m"))
        #expect(eval(g, at(10, 31)) == .allow)
        g.record(.ignored, calendar: cal)
        #expect(g.currentGap == 3600)
        #expect(eval(g, at(10, 59)) == .block("chat gap 60m"))
        g.record(.dismissed, calendar: cal)          // +2 → 3 doublings = 4 h
        #expect(g.currentGap == 4 * 3600)
        g.record(.ignored, calendar: cal)
        #expect(g.currentGap == 4 * 3600)            // capped
        g.record(.accepted, calendar: cal)
        #expect(g.currentGap == 1800)
    }

    @Test func dailyBudget() {
        var g = gate { $0.maxPerDay = 2; $0.minGapMinutes = 0 }
        g.recordSpoken(at: at(10))
        g.recordSpoken(at: at(11))
        #expect(eval(g, at(15)) == .block("daily chat budget 2 used"))
        #expect(eval(g, at(10, day: 14)) == .allow)
    }

    @Test func shutUpMutesSmallTalkForTheDay() {
        var g = gate { $0.minGapMinutes = 0 }
        g.record(.muted, at: at(15), calendar: cal)
        #expect(eval(g, at(20)) == .block("small talk muted today"))
        #expect(eval(g, at(10, day: 14)) == .allow)
    }

    @Test func restoreFromLog() {
        func rec(_ t: Date, _ trigger: String, reaction: Reaction?, gate: String = "allowed") -> InterventionLog.Record {
            .init(ts: t, trigger: trigger, app: "x", context: "", speak: true, line: "l", topic: "t",
                  gate: gate, reaction: reaction?.rawValue, latencyMs: 1, model: "m")
        }
        var g = gate()
        g.restore([rec(at(11), "chat_ambient", reaction: .ignored),
                   rec(at(9), "chat_back", reaction: .ignored),
                   rec(at(10), "keyframe", reaction: .dismissed),               // reminders don't count
                   rec(at(10, 30), "chat_break", reaction: .muted, gate: "blocked: x")], calendar: cal)
        #expect(g.spokenAt == [at(9), at(11)])
        #expect(g.streak == 2)
    }
}

@Suite struct FocusTrackerTests {
    @Test func deepWorkBlocksSmallTalk() {
        var c = CompanionConfig()
        c.enabled = true
        let g = CompanionGate(config: c)
        func ev(_ worked: Double) -> InterruptGate.Verdict {
            g.evaluate(situation: .init(), lastAnyRemark: nil, workedFor: worked * 60, now: at(14), calendar: cal)
        }
        #expect(ev(0) == .allow && ev(19) == .allow)
        #expect(ev(20) == .block("deep work 20m") && ev(50) == .block("deep work 50m"))
    }

    @Test func workedForTracksTheCurrentStretch() {
        var f = FocusTracker()
        #expect(f.workedFor(now: at(10)) == 0)                                   // nothing seen yet
        _ = f.note(inputAt: at(10), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        for m in stride(from: 5, through: 30, by: 5) {
            _ = f.note(inputAt: at(10, m), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        }
        #expect(f.workedFor(now: at(10, 30)) == 30 * 60)
        // Leisure ends the stretch…
        _ = f.note(inputAt: at(10, 32), app: "哔哩哔哩", isLeisure: true, awayMinutes: 10, focusMinutes: 45)
        #expect(f.workedFor(now: at(10, 35)) == 0)
        // …and so does being away: a new stretch starts on return.
        _ = f.note(inputAt: at(10, 36), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        #expect(f.workedFor(now: at(10, 40)) == 4 * 60)
        _ = f.note(inputAt: at(11, 10), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        #expect(f.workedFor(now: at(11, 15)) == 5 * 60)
    }

    @Test func backAfterAway() {
        var f = FocusTracker()
        #expect(f.note(inputAt: at(10), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45) == nil)
        #expect(f.note(inputAt: at(10, 5), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45) == nil)
        // Events while idle (video playing) carry the same old input time → nothing.
        #expect(f.note(inputAt: at(10, 5), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45) == nil)
        #expect(f.note(inputAt: at(10, 17), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45) == .back(minutes: 12))
    }

    @Test func breakAfterLongFocusOnly() {
        var f = FocusTracker()
        _ = f.note(inputAt: at(10), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        for m in stride(from: 5, through: 50, by: 5) {
            _ = f.note(inputAt: at(10, m), app: m == 25 ? "Safari" : "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        }
        #expect(f.note(inputAt: at(10, 52), app: "哔哩哔哩", isLeisure: true, awayMinutes: 10, focusMinutes: 45)
                == .breakAfterFocus(app: "Xcode", minutes: 52))
        // Staying in leisure, or bouncing back after a short stint, doesn't fire again.
        #expect(f.note(inputAt: at(10, 55), app: "哔哩哔哩", isLeisure: true, awayMinutes: 10, focusMinutes: 45) == nil)
        _ = f.note(inputAt: at(10, 58), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        #expect(f.note(inputAt: at(11, 5), app: "微博", isLeisure: true, awayMinutes: 10, focusMinutes: 45) == nil)
    }
}

@Suite struct CompanionPolicyTests {
    @Test func leisureClassifier() {
        #expect(LeisureClassifier.isLeisure(bundleID: "com.apple.Safari", url: "https://www.bilibili.com/video/BV1"))
        #expect(LeisureClassifier.isLeisure(bundleID: "com.spotify.client", url: nil))
        #expect(!LeisureClassifier.isLeisure(bundleID: "com.apple.Safari", url: "https://github.com/x"))
        #expect(!LeisureClassifier.isLeisure(bundleID: "com.apple.Safari", url: "https://notbilibili.com/"))
    }

    @Test func ambientDelayIsClamped() {
        #expect(LeisureClassifier.ambientDelay(meanMinutes: 45, roll: 0.999) == 15 * 60)
        #expect(LeisureClassifier.ambientDelay(meanMinutes: 45, roll: 0.0001) == 120 * 60)
        #expect(abs(LeisureClassifier.ambientDelay(meanMinutes: 45, roll: exp(-1)) - 45 * 60) < 1)
    }

    @Test func chatTriggerProperties() {
        let t = WatchTrigger.chat(.back(minutes: 12))
        #expect(t.name == "chat_back" && t.isChat && !t.isPriority && t.wantsImage)
        #expect(WatchTrigger.isChatName("chat_ambient") && !WatchTrigger.isChatName("heartbeat"))
        #expect(!WatchTrigger.heartbeat.isChat)
        #expect(!WatcherPolicy.shouldVerify(t, hasImage: true, urgency: .low))
        #expect(WatcherPolicy.shouldVerify(.keyframe, hasImage: true, urgency: .low))
        #expect(t.describe.contains("12 分钟"))
    }

    @Test func pendingIgnoresSmallTalk() {
        let now = Date()
        let reminder = WatcherPolicy.RecentRemark(id: 1, line: "先 pull", topic: "git", urgency: .medium,
                                                  reaction: nil, at: now.addingTimeInterval(-200))
        let chat = WatcherPolicy.RecentRemark(id: 2, line: "周末去爬山了吗？", topic: "周末计划", urgency: .low,
                                              reaction: nil, at: now.addingTimeInterval(-60), isChat: true)
        #expect(WatcherPolicy.pending([reminder, chat], now: now) == reminder)
        #expect(WatcherPolicy.pending([chat], now: now) == nil)
    }

    @Test func userMessageCarriesPastChats() {
        let now = Date()
        let past = WatcherPolicy.RecentRemark(id: 3, line: "那篇论文投出去了？", topic: "论文", urgency: .low,
                                              reaction: "accepted", at: now.addingTimeInterval(-2 * 86400 - 60), isChat: true)
        let m = WatcherPolicy.userMessage(trigger: .chat(.ambient), context: "<屏幕信息/>", pastChats: [past], now: now)
        #expect(m.contains("[前几天的闲聊]") && m.contains("2 天前 · accepted：那篇论文投出去了？"))
        #expect(m.contains("随机的搭话机会"))
        #expect(!WatcherPolicy.userMessage(trigger: .heartbeat, context: "").contains("前几天的闲聊"))
    }

    @Test func agoUnits() {
        let now = Date()
        #expect(WatcherPolicy.ago(now.addingTimeInterval(-30), now: now) == "刚刚")
        #expect(WatcherPolicy.ago(now.addingTimeInterval(-150 * 60), now: now) == "150 分钟前")
        #expect(WatcherPolicy.ago(now.addingTimeInterval(-5 * 3600), now: now) == "5 小时前")
        #expect(WatcherPolicy.ago(now.addingTimeInterval(-3 * 86400), now: now) == "3 天前")
    }

    @Test func companionPromptKeepsRulesWhenCriteriaOverridden() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sideray-companion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let builtIn = Persona.companionInstructions(memoryDir: dir)
        #expect(builtIn.contains(Persona.defaultCompanionCriteria) && builtIn.contains(Persona.companionRules))
        #expect(builtIn.contains(Persona.companionFormat))
        try Data("只聊音乐".utf8).write(to: dir.appendingPathComponent(Persona.File.companion.rawValue))
        let custom = Persona.companionInstructions(memoryDir: dir)
        #expect(custom.contains("只聊音乐") && !custom.contains(Persona.defaultCompanionCriteria))
        #expect(custom.contains(Persona.companionRules) && custom.contains(Persona.companionFormat))
        #expect(Persona.File.companion.builtIn == Persona.defaultCompanionCriteria)
    }

    @Test func replyQuote() {
        #expect(Prompting.withQuote("不用", nil) == "不用")
        let q = Prompting.withQuote("不用", .init(line: "要不要先把测试跑一遍？", secondsAgo: 20))
        #expect(q.hasPrefix("[20 秒前你主动对用户说过：「要不要先把测试跑一遍？」") && q.hasSuffix("\n不用"))
        #expect(Prompting.withQuote("", .init(line: "x", secondsAgo: 1)) == "")
    }

    @Test func configDecoding() throws {
        #expect(try ConfigCodec.decode(Data("{}".utf8)).watcher.companion == CompanionConfig())
        let json = #"{"watcher": {"companion": {"enabled": true, "quietStart": null, "maxPerDay": 3}}}"#
        let c = try ConfigCodec.decode(Data(json.utf8)).watcher.companion
        #expect(c.enabled && c.quietStart == nil && c.quietEnd == "09:00" && c.maxPerDay == 3 && c.minGapMinutes == 30)
        var cfg = SideRayConfig.default
        cfg.watcher.companion.quietEnd = nil
        cfg.watcher.companion.enabled = true
        let back = try ConfigCodec.decode(try JSONEncoder().encode(cfg))
        #expect(back.watcher.companion == cfg.watcher.companion)
    }
}

@Suite struct NullableConfigRoundTripTests {
    @Test func debriefOffSurvivesSave() throws {
        var cfg = SideRayConfig.default
        cfg.watcher.debriefTime = nil
        #expect(try ConfigCodec.decode(try ConfigCodec.encode(cfg)).watcher.debriefTime == nil)
    }
}

@Suite struct ChatAwareReviewTests {
    func rec(_ trigger: String, reaction: Reaction?, line: String = "l") -> InterventionLog.Record {
        .init(ts: Date().addingTimeInterval(-3600), trigger: trigger, app: "x", context: "", speak: true, urgency: "low",
              line: line, topic: "t", gate: "allowed", reaction: reaction?.rawValue, latencyMs: 1, model: "m")
    }

    @Test func statsSplitByKind() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("iv-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = try InterventionLog(url: url)
        for (trigger, reaction) in [("keyframe", Reaction.accepted), ("chat_ambient", .ignored), ("chat_back", .ignored)] {
            let id = try #require(await log.record(rec(trigger, reaction: nil), silentRate: 1))
            await log.setReaction(id, reaction)
        }
        let since = Date().addingTimeInterval(-86400)
        let all = await log.stats(since: since)
        let reminders = await log.stats(since: since, chat: false)
        let chats = await log.stats(since: since, chat: true)
        #expect(all.spoken == 3 && reminders.spoken == 1 && chats.spoken == 2)
        #expect(reminders.accepted == 1 && reminders.ignored == 0 && chats.ignored == 2 && chats.accepted == 0)
    }

    @Test func promptSeparatesSmallTalk() {
        let cfg = SideRayConfig.default
        let withChat = Review.prompt(records: [rec("keyframe", reaction: nil, line: "先 pull"),
                                               rec("chat_ambient", reaction: nil, line: "周末爬山了吗？")],
                                     statLine: "S", config: cfg)
        #expect(withChat.contains("| 提醒 | keyframe |") && withChat.contains("| 闲聊 | chat_ambient |"))
        #expect(withChat.contains("不要因为闲聊去改提醒的设置") && withChat.contains("chatMaxPerDay"))
        let onlyReminders = Review.prompt(records: [rec("keyframe", reaction: nil)], statLine: "S", config: cfg)
        #expect(!onlyReminders.contains("不要因为闲聊去改提醒的设置"))
        var s = InterventionLog.Stats(); s.decisions = 4; s.spoken = 2
        #expect(!Review.statLine(reminders: s, chats: .init()).contains("闲聊"))
        #expect(Review.statLine(reminders: s, chats: s).contains("闲聊（朋友模式）"))
    }

    @Test func parsesChatSuggestions() throws {
        let raw = #"{"summary":"闲聊太多","suggestions":[{"text":"少聊点","rule":"别聊工作","scope":"chat","maxPerHour":null,"cooldownSeconds":null,"minUrgency":null,"chatMinGapMinutes":60,"chatMaxPerDay":3},{"text":"x","rule":"y","scope":"weird"}]}"#
        let p = try #require(Review.parse(raw))
        #expect(p.suggestions[0].chatMinGapMinutes == 60 && p.suggestions[0].chatMaxPerDay == 3)
        #expect(p.suggestions[0].scope == .chat && p.suggestions[0].scopedRule == "闲聊时：别聊工作")
        #expect(p.suggestions[0].maxPerHour == nil && p.suggestions[0].cooldownSeconds == nil)
        #expect(p.suggestions[1].scope == .all && p.suggestions[1].scopedRule == "y")
    }

    @Test @MainActor func applyChatSuggestions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var s = Review.Suggestion(text: "a", rule: "别聊工作")
        s.scope = .chat
        s.chatMinGapMinutes = 2        // clamped to 10
        s.chatMaxPerDay = 0            // clamped to 1
        try Review.apply([s], configStore: store, memoryDir: dir)
        #expect(store.config.watcher.companion.minGapMinutes == 10 && store.config.watcher.companion.maxPerDay == 1)
        #expect(store.config.interrupt == InterruptConfig())          // reminder settings untouched
        let rules = try String(contentsOf: dir.appendingPathComponent("persona-overrides.md"), encoding: .utf8)
        #expect(rules.contains("闲聊时：别聊工作"))
    }
}
