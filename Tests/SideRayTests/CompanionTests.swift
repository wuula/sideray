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

    @Test func onByDefaultAndCanBeTurnedOff() {
        #expect(CompanionConfig().enabled)
        #expect(eval(CompanionGate(config: CompanionConfig()), at(14)) == .allow)
        #expect(eval(gate { $0.enabled = false }, at(14)) == .block("companion off"))
    }

    @Test func lateNightHalvesThePaceInsteadOfSilence() {
        var g = gate()                                                      // 30-min starting gap
        g.recordSpoken(at: at(23))
        #expect(g.evaluate(situation: S(), lastAnyRemark: nil, night: false, now: at(23, 31), calendar: cal) == .allow)
        #expect(g.evaluate(situation: S(), lastAnyRemark: nil, night: true, now: at(23, 31), calendar: cal) == .block("chat gap 60m"))
        #expect(g.evaluate(situation: S(), lastAnyRemark: nil, night: true, now: at(0, 1, day: 14), calendar: cal) == .allow)
    }

    @Test func neverInterruptsFocusedOrBusyUser() {
        let g = gate()
        #expect(eval(g, at(14), S(userBusy: true)) == .block("user busy"))
        #expect(eval(g, at(14), S(inMeeting: true)) == .block("in meeting"))
        #expect(eval(g, at(14), S(isFullscreen: true)) == .block("fullscreen"))
        #expect(eval(g, at(14), S(isTyping: true)) == .block("typing"))
        #expect(eval(g, at(14), last: at(13, 59)) == .block("just spoke"))
        #expect(eval(g, at(14), last: at(13, 57)) == .allow)
        #expect(CompanionGate.afterRemarkGap < CompanionGate.patienceSeconds)   // a moment right after a remark can wait it out
    }

    @Test func gapDoesNotBackOffOnEscAndOnlySlowsOnExplicitPace() {
        var g = gate()   // 30 min
        g.recordSpoken(at: at(10))
        #expect(eval(g, at(10, 29)) == .block("chat gap 30m"))
        #expect(eval(g, at(10, 31)) == .allow)
        g.record(.ignored, calendar: cal)
        g.record(.dismissed, calendar: cal)
        g.record(.dismissed, calendar: cal)
        #expect(g.currentGap(now: at(10, 31)) == 1800)              // Esc / ignore never stretches gap
        #expect(eval(g, at(10, 31)) == .allow)
        g.paceOffset = 1                                            // explicit "少说点" slows it down
        #expect(g.currentGap(now: at(10, 31)) == 1800 * 1.6)
        g.paceOffset = 0
        g.record(.accepted, at: at(10, 30), calendar: cal)
        #expect(g.currentGap(now: at(10, 31)) == 900)               // reply still warms it up
    }

    @Test func repliesWarmUpThePaceAndEscDoesNotCoolItDown() {
        var g = gate()   // 30 min, 6/day
        g.recordSpoken(at: at(10))
        g.record(.accepted, at: at(10, 1), calendar: cal)
        #expect(g.currentGap(now: at(10, 2)) == 900)                    // one reply: 30 / 2
        #expect(eval(g, at(10, 16)) == .allow)
        g.record(.accepted, at: at(10, 20), calendar: cal)
        #expect(g.currentGap(now: at(10, 21)) == 600)                   // two: 30 / 3 = 10 min
        g.record(.accepted, at: at(10, 40), calendar: cal)
        #expect(g.currentGap(now: at(10, 41)) == 450)                   // three: 30 / 4 = 7.5 min
        g.record(.accepted, at: at(10, 42), calendar: cal)
        g.record(.accepted, at: at(10, 44), calendar: cal)
        #expect(g.currentGap(now: at(10, 45)) == 360)                   // four (maxWarmth): 30 / 5 = 6 min (floor 5 min)
        #expect(g.currentGap(now: at(14)) == 1800)                      // warmth fades after a few hours
        #expect(g.dailyBudget(now: at(14), calendar: cal) == 16)        // 6 + 5×2, capped at 3× (18)
        #expect(g.dailyBudget(now: at(10, day: 14), calendar: cal) == 6)
        g.record(.dismissed, at: at(10, 50), calendar: cal)              // Esc does not wipe warmth or slow pace
        #expect(g.currentGap(now: at(10, 51)) == 360)
        #expect(g.dailyBudget(now: at(11), calendar: cal) == 16)
    }

    @Test func floorNeverRaisesASmallBase() {
        var g = gate { $0.minGapMinutes = 5 }
        g.record(.accepted, at: at(10), calendar: cal)
        #expect(g.currentGap(now: at(10, 1)) == 300)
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
        #expect(g.streak == 0)
        g.restore([rec(at(12), "chat_back", reaction: .dismissed)], calendar: cal)
        #expect(g.streak == 0)                                              // Esc does not cause implicit backoff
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
        var off = c
        off.quietWhenFocused = false
        #expect(CompanionGate(config: off).evaluate(situation: .init(), lastAnyRemark: nil, workedFor: 50 * 60,
                                                    now: at(14), calendar: cal) == .allow)
        #expect(CompanionGate(config: off).evaluate(situation: .init(isTyping: true), lastAnyRemark: nil, workedFor: 50 * 60,
                                                    now: at(14), calendar: cal) == .block("typing"))
    }

    @Test func replyingWhileWorkingRelaxesTheFocusRule() {
        var c = CompanionConfig()
        c.enabled = true
        c.minGapMinutes = 0
        var g = CompanionGate(config: c)
        func ev(_ t: Date) -> InterruptGate.Verdict {
            g.evaluate(situation: .init(), lastAnyRemark: nil, workedFor: 40 * 60, now: t, calendar: cal)
        }
        g.record(.accepted, duringWork: true, at: at(10), calendar: cal)
        #expect(ev(at(14)) == .block("deep work 40m"))                     // one reply isn't a pattern yet
        g.record(.accepted, duringWork: false, at: at(11), calendar: cal)
        #expect(ev(at(14)) == .block("deep work 40m"))                     // replies outside work don't count
        g.record(.accepted, duringWork: true, at: at(12), calendar: cal)
        #expect(g.focusWelcome(now: at(14)) && ev(at(14)) == .allow)       // she can chat mid-work now
        g.record(.dismissed, duringWork: true, at: at(15), calendar: cal)
        #expect(g.focusWelcome(now: at(16)))                               // Esc does not re-lock work chat; explicit command does
        g.chatDuringWorkOverride = false
        #expect(ev(at(16)) == .block("deep work 40m"))
        g.chatDuringWorkOverride = nil
        #expect(!g.focusWelcome(now: at(10, day: 21)))                     // and it's forgotten after a week anyway
        #expect(CompanionGate.isDuringWork(5 * 60) && !CompanionGate.isDuringWork(4 * 60))
    }

    @Test func focusLearningSurvivesARestart() {
        func rec(_ t: Date, work: Bool, reaction: Reaction) -> InterventionLog.Record {
            .init(ts: t, trigger: "chat_ambient", app: "x", context: "", speak: true, line: "l", topic: "t",
                  reason: work ? "r | [work] 12m" : "r", gate: "allowed", reaction: reaction.rawValue, latencyMs: 1, model: "m")
        }
        var c = CompanionConfig()
        c.enabled = true
        var g = CompanionGate(config: c)
        g.restore([rec(at(10, day: 9), work: true, reaction: .accepted), rec(at(10, day: 12), work: true, reaction: .accepted),
                   rec(at(11, day: 12), work: false, reaction: .accepted)], now: at(14), calendar: cal)
        #expect(g.focusRepliedAt.count == 2 && g.focusWelcome(now: at(14)))
        #expect(g.spokenAt.count == 2)                                      // the pace only looks at the last two days
    }

    @Test func leisureStretchIsTracked() {
        var f = FocusTracker()
        _ = f.note(inputAt: at(18), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        #expect(f.leisureFor(now: at(18, 30)) == 0)
        _ = f.note(inputAt: at(18, 30), app: "哔哩哔哩", isLeisure: true, awayMinutes: 10, focusMinutes: 45)
        _ = f.note(inputAt: at(18, 35), app: "哔哩哔哩", isLeisure: true, awayMinutes: 10, focusMinutes: 45)
        #expect(f.leisureFor(now: at(18, 45)) == 15 * 60)
        _ = f.note(inputAt: at(18, 50), app: "Xcode", isLeisure: false, awayMinutes: 10, focusMinutes: 45)
        #expect(f.leisureFor(now: at(19)) == 0)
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
        let json = #"{"watcher": {"companion": {"enabled": false, "quietStart": "23:00", "maxPerDay": 3}}}"#   // old quiet-hour keys are ignored
        let c = try ConfigCodec.decode(Data(json.utf8)).watcher.companion
        #expect(!c.enabled && c.maxPerDay == 3 && c.minGapMinutes == 30)
        var cfg = SideRayConfig.default
        cfg.watcher.companion.maxPerDay = 4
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

@Suite struct LeisureLearnerTests {
    @Test func learnKeys() {
        #expect(LeisureClassifier.learnKey(bundleID: "com.google.Chrome", url: "https://www.linux.do/t/123") == "site:linux.do")
        #expect(LeisureClassifier.learnKey(bundleID: "com.apple.Safari", url: "https://news.ycombinator.com/") == "site:news.ycombinator.com")
        #expect(LeisureClassifier.learnKey(bundleID: "com.google.Chrome", url: nil) == nil)
        #expect(LeisureClassifier.learnKey(bundleID: "com.google.Chrome", url: "http://localhost:3000/") == nil)
        #expect(LeisureClassifier.learnKey(bundleID: "com.google.Chrome", url: "http://192.168.1.2/") == nil)
        #expect(LeisureClassifier.learnKey(bundleID: "com.microsoft.VSCode", url: nil) == "app:com.microsoft.VSCode")
        #expect(LeisureClassifier.learnKey(bundleID: "", url: nil) == nil)
    }

    @Test func parseLabel() {
        #expect(LeisureClassifier.parseLabel(#"{"leisure": true}"#) == true)
        #expect(LeisureClassifier.parseLabel("```json\n{\"leisure\": false}\n```") == false)
        #expect(LeisureClassifier.parseLabel("不确定") == nil)
        #expect(LeisureClassifier.parseLabel(#"{"leisure": "yes"}"#) == nil)
    }

    @Test func promptCarriesNoWindowTitleAndAsksSitesIfPrivate() {
        let site = LeisureClassifier.learnPrompt(key: "site:linux.do", appName: "Chrome")
        #expect(site.contains("linux.do") && site.contains("sensitive") && !site.contains("窗口标题"))
        let app = LeisureClassifier.learnPrompt(key: "app:com.foo.Notes", appName: "Notes")
        #expect(app.contains("com.foo.Notes") && !app.contains("sensitive"))
        #expect(LeisureClassifier.parse(#"{"leisure": false, "sensitive": true}"#) == .init(leisure: false, sensitive: true))
        #expect(LeisureClassifier.parse(#"{"leisure": true}"#) == .init(leisure: true, sensitive: nil))
    }

    @MainActor @Test func learnedLabelsAreLoaded() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("leisure-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"site:linux.do": true, "app:com.microsoft.VSCode": false}"#.utf8).write(to: url)
        let l = LeisureLearner(url: url)
        #expect(l.isLeisure(bundleID: "com.google.Chrome", url: "https://linux.do/latest"))
        #expect(!l.isLeisure(bundleID: "com.microsoft.VSCode", url: nil))
        #expect(!l.isLeisure(bundleID: "com.google.Chrome", url: "https://unknown.example.com/"))
        #expect(l.isLeisure(bundleID: "com.google.Chrome", url: "https://www.youtube.com/"))   // built-in still wins
    }
}

@Suite struct CompanionTimingTests {
    @Test func passingObstaclesAreWaitedOut() {
        for why in ["typing", "user busy", "just spoke", "in flight", "min interval", "user idle", "fullscreen", "in meeting"] {
            #expect(CompanionGate.isPassing(why), "\(why)")
        }
        for why in ["quiet hours", "chat gap 30m", "daily chat budget 6 used", "small talk muted today", "companion off",
                    "deep work 25m", "disabled", "paused"] {
            #expect(!CompanionGate.isPassing(why), "\(why)")
        }
    }

    @Test func shortAmbientMeanIsHonored() {
        #expect(LeisureClassifier.ambientDelay(meanMinutes: 10, roll: 0.999) == 5 * 60)     // floor = mean / 2
        #expect(LeisureClassifier.ambientDelay(meanMinutes: 45, roll: 0.999) == 15 * 60)    // unchanged for the default
    }

    @Test func switchMoment() {
        let t = WatchTrigger.chat(.switched(from: "Code", to: "linux.do"))
        #expect(t.name == "chat_switch" && t.isChat)
        #expect(t.describe.contains("linux.do"))
        #expect(WatchTrigger.parseCLI("chat:switch").name == "chat_switch")
    }

    @Test func todayContext() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func e(_ m: Double, _ app: String, _ title: String, priv: Bool = false) -> Journal.Entry {
            .init(id: 0, ts: base.addingTimeInterval(m * 60), app: app, bundleID: "b", title: title, url: nil, focus: nil,
                  summary: nil, isPrivate: priv)
        }
        #expect(CompanionContext.today([e(0, "Code", "a")], now: base) == nil)
        let s = CompanionContext.today([e(0, "Code", "Watcher.swift"), e(50, "Chrome", "LINUX DO"),
                                        e(60, "Chrome", "秘密", priv: true), e(70, "Code", "Companion.swift")],
                                       now: base.addingTimeInterval(90 * 60))
        #expect(s?.contains("Watcher.swift") == true && s?.contains("LINUX DO") == true)
        #expect(s?.contains("秘密") == false)
        // A long day: repeats collapse and the excerpt spans the whole day, not just the last rows.
        var day = [e(0, "Code", "早上的文件")]
        for i in 1...200 { day.append(e(Double(i * 3), "Chrome", "页面 \(i)")); day.append(e(Double(i * 3) + 1, "Chrome", "页面 \(i)")) }
        let long = CompanionContext.today(day, now: base.addingTimeInterval(700 * 60))!
        #expect(long.contains("早上的文件") && long.contains("页面 200"))
        #expect(long.components(separatedBy: "页面 200").count == 2)
    }
}
