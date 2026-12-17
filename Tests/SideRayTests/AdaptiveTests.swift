import Foundation
import Testing
@testable import SideRay

// Things that used to be settings and now adapt on their own: reminder pace per channel, the user's daily rhythm,
// the morning question, the picture budget, the thinking switch, date hooks.

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()

private func at(_ day: Int, _ h: Int, _ m: Int = 0, month: Int = 12, year: Int = 2026) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day, hour: h, minute: m))!
}

@Suite struct ChannelPaceTests {
    typealias S = InterruptGate.Situation
    let t0 = at(15, 14)

    @Test func escOnErrorsQuietsErrorsOnly() {
        var g = InterruptGate(config: InterruptConfig())          // starts at medium
        g.record(.dismissed, topic: "a", channel: .error, at: t0)
        #expect(g.channelShift(.error, now: t0) == 0)             // one Esc only touches its topic
        g.record(.dismissed, topic: "a2", channel: .error, at: t0)
        #expect(g.effectiveMinUrgency(topic: "z", channel: .error, now: t0) == .high)
        #expect(g.effectiveMinUrgency(topic: "z", channel: .screen, now: t0) == .medium)
        #expect(g.evaluate(urgency: .medium, topic: "z", channel: .error, situation: S(), now: t0) == .block("urgency medium < high"))
        #expect(g.evaluate(urgency: .medium, topic: "z", channel: .screen, situation: S(), now: t0) == .allow)
        g.record(.accepted, topic: "b", channel: .error, at: t0.addingTimeInterval(60))    // earns the level back
        #expect(g.channelShift(.error, now: t0.addingTimeInterval(120)) == 0)
    }

    @Test func repliesMakeHerMoreForthcoming() {
        var g = InterruptGate(config: InterruptConfig())
        g.record(.accepted, topic: "a", at: t0)
        #expect(g.channelShift(.screen, now: t0) == 0)
        g.record(.accepted, topic: "b", at: t0)
        #expect(g.channelShift(.screen, now: t0) == -1)
        #expect(g.effectiveMinUrgency(topic: "c", now: t0) == .low)
        #expect(g.cooldownSeconds(now: t0) == 150 && g.hourlyCap(now: t0) == 8)
        #expect(g.channelShift(.screen, now: t0.addingTimeInterval(3 * 86400)) == 0)        // forgotten after two days
    }

    @Test func pushedAwayRaisesCooldownAndCap() {
        var g = InterruptGate(config: InterruptConfig())
        g.record(.dismissed, topic: "a", at: t0)
        g.record(.muted, topic: "b", at: t0)
        #expect(g.channelShift(.screen, now: t0) == 1)
        g.record(.dismissed, topic: "c", at: t0)
        g.record(.dismissed, topic: "d", at: t0)
        g.record(.dismissed, topic: "e", at: t0)
        #expect(g.channelShift(.screen, now: t0) == 2)            // capped
        #expect(g.cooldownSeconds(now: t0) == 1200 && g.hourlyCap(now: t0) == 1)
        var fixed = InterruptConfig()
        fixed.adaptiveThreshold = false
        var f = InterruptGate(config: fixed)
        f.record(.dismissed, topic: "a", at: t0)
        #expect(f.channelShift(.screen, now: t0) == 0 && f.effectiveMinUrgency(topic: "a", now: t0) == .medium)
    }

    @Test func smallTalkReactionsDontMoveReminders() {
        var g = InterruptGate(config: InterruptConfig())
        g.record(.dismissed, topic: "闲聊", channel: nil, at: t0)
        #expect(g.channelShift(.screen, now: t0) == 0)
        #expect(InterruptGate.Channel.of(trigger: "error_text") == .error && InterruptGate.Channel.of(trigger: "pre_send") == .preSend
                && InterruptGate.Channel.of(trigger: "keyframe") == .screen)
    }
}

@Suite struct UsageProfileTests {
    func entry(_ t: Date, _ bundle: String = "com.apple.Notes", url: String? = nil) -> Journal.Entry {
        Journal.Entry(id: 0, ts: t, app: "x", bundleID: bundle, title: "t", url: url, focus: nil, summary: nil, isPrivate: false)
    }

    @Test func learnsNightAndEndOfWork() {
        var rows: [Journal.Entry] = []
        for d in 10...14 {
            rows.append(entry(at(d, 9)))                                                   // starts ~9:00
            rows.append(entry(at(d, 19, 30)))                                              // last work ~19:30
            rows.append(entry(at(d, 22), "com.apple.TV"))                                  // leisure
            rows.append(entry(at(d + 1, 0, 40), "com.apple.TV"))                           // up until 00:40
        }
        let p = UsageProfile.compute(rows, now: at(16, 12), calendar: cal) { $0.bundleID == "com.apple.TV" }
        #expect(p.days >= 5 && p.nightStart == 0 * 60 + 10 && p.morning == 9 * 60 && p.workEnd == 19 * 60 + 30)
        #expect(p.isNight(at(16, 0, 30), calendar: cal) && p.isNight(at(16, 3), calendar: cal))
        #expect(!p.isNight(at(16, 23, 50), calendar: cal) && !p.isNight(at(16, 9, 30), calendar: cal))
    }

    @Test func tooLittleHistoryFallsBack() {
        let p = UsageProfile.compute([entry(at(14, 10)), entry(at(15, 10))], now: at(16, 12), calendar: cal) { _ in false }
        #expect(p.nightStart == UsageProfile.fallback.nightStart && p.workEnd == nil)
        #expect(p.isNight(at(16, 23, 30), calendar: cal) && !p.isNight(at(16, 22), calendar: cal))
    }

    @Test func nightIsClampedToSaneHours() {
        // Someone whose last activity is always 17:00 still gets nights starting at 21:00, not 16:30.
        let rows = (10...14).flatMap { [entry(at($0, 8)), entry(at($0, 17))] }
        let p = UsageProfile.compute(rows, now: at(16, 12), calendar: cal) { _ in false }
        #expect(p.nightStart == 21 * 60)
    }

    @Test func spotsDevelopers() {
        var rows: [Journal.Entry] = []
        for d in 12...14 {
            for m in stride(from: 0, through: 60, by: 10) { rows.append(entry(at(d, 10, m), "com.microsoft.VSCode")) }
            rows.append(entry(at(d, 11, 5)))
        }
        #expect(UsageProfile.compute(rows, now: at(16, 12), calendar: cal) { _ in false }.isDeveloper)
        let once = (0...6).map { entry(at(14, 10, $0 * 10), "com.microsoft.VSCode") } + [entry(at(14, 11, 5))]
        #expect(!UsageProfile.compute(once, now: at(16, 12), calendar: cal) { _ in false }.isDeveloper)    // one day isn't a habit
    }

    @Test func tipsFollowUsageUnlessChosen() {
        var w = WatcherConfig()
        var dev = UsageProfile.fallback
        dev.isDeveloper = true
        #expect(w.tips == nil && Watcher.tipsEnabled(w, usage: dev) && !Watcher.tipsEnabled(w, usage: .fallback))
        w.tips = false
        #expect(!Watcher.tipsEnabled(w, usage: dev))
    }
}

@Suite struct MorningQuestionTests {
    @Test func stopsAskingSomeoneWhoNeverAnswers() {
        #expect(DailyGoal.shouldAsk(now: at(15, 9), lastAskedDay: "2026-12-14", goalWrittenToday: false, unanswered: 2, calendar: cal))
        #expect(!DailyGoal.shouldAsk(now: at(15, 9), lastAskedDay: "2026-12-14", goalWrittenToday: false, unanswered: 3, calendar: cal))
        #expect(DailyGoal.shouldAsk(now: at(21, 9), lastAskedDay: "2026-12-14", goalWrittenToday: false, unanswered: 5, calendar: cal))  // a week later
    }

    @Test func streakCountsEachQuestionOnce() {
        var r = DailyGoal.unanswered(current: 0, lastAskedDay: "2026-12-14", checkedDay: nil, goalDay: nil)
        #expect(r.count == 1 && r.checked == "2026-12-14")
        r = DailyGoal.unanswered(current: r.count, lastAskedDay: "2026-12-14", checkedDay: r.checked, goalDay: nil)
        #expect(r.count == 1)                                                              // same question, not counted again
        r = DailyGoal.unanswered(current: 2, lastAskedDay: "2026-12-15", checkedDay: "2026-12-14", goalDay: "2026-12-15")
        #expect(r.count == 0)                                                              // answered
        r = DailyGoal.unanswered(current: 4, lastAskedDay: "2026-12-10", checkedDay: "2026-12-10", goalDay: "2026-12-13")
        #expect(r.count == 0)                                                              // a goal turned up later (from a chat)
    }

    @Test func goalFromConversationIsParsed() {
        let ops = MemoryExtractor.parse(#"{"add": [], "update": [], "remove": [], "todayGoal": "把发布说明写完"}"#)
        #expect(ops?.todayGoal == "把发布说明写完" && ops?.isEmpty == true)
        #expect(MemoryExtractor.parse(#"{"add": [], "todayGoal": null}"#)?.todayGoal == nil)
        #expect(MemoryExtractor.parse(#"{"add": [], "todayGoal": "null"}"#)?.todayGoal == nil)
        let conv = MemoryExtractor.prompt(.conversation([(user: "今天得把发布说明弄完", assistant: "好")]), existing: [])
        #expect(conv.contains("todayGoal"))
    }
}

@Suite struct PictureBudgetTests {
    @Test func followsReactions() {
        var b = ChatImageBudget()
        let now = at(15, 14)
        #expect(b.limit(perDay: 3, now: now) == 3)
        b.record(.accepted, at: now); b.record(.accepted, at: now); b.record(.accepted, at: now); b.record(.accepted, at: now)
        #expect(b.limit(perDay: 3, now: now) == 6)                                         // capped at twice the start
        b.record(.dismissed, at: now); b.record(.dismissed, at: now); b.record(.dismissed, at: now)
        #expect(b.limit(perDay: 3, now: now) == 1)
        b.record(.ignored, at: now)
        #expect(b.limit(perDay: 3, now: now) == 1)                                         // silence isn't a no
        #expect(b.limit(perDay: 3, now: now.addingTimeInterval(4 * 86400)) == 3)           // forgotten after three days
    }
}

@Suite struct ThinkingProbeTests {
    typealias O = ThinkingProbe.Observation

    @Test func decidesFromWhatCameBack() {
        #expect(ThinkingProbe.decide(baseline: O(ok: true, reasoningTokens: 0), variants: []) == .notThinking)
        #expect(ThinkingProbe.decide(baseline: O(ok: true), variants: []) == .unknown("no reasoning info"))
        #expect(ThinkingProbe.decide(baseline: O(ok: false, error: "401"), variants: []) == .unknown("401"))
        let thinks = O(ok: true, sawReasoning: true)
        // First variant rejected by the node, second works.
        #expect(ThinkingProbe.decide(baseline: thinks, variants: [O(ok: false, error: "400"), O(ok: true, reasoningTokens: 0)])
                == .off(ThinkingProbe.effortNone))
        #expect(ThinkingProbe.decide(baseline: thinks, variants: [O(ok: true, reasoningTokens: 120)]) == .cannotTurnOff)
    }

    @Test func appliesOnlyWhatsNeeded() {
        let extra: [String: JSONValue] = ["temperature": .number(0.3), "thinking": .object(["type": .string("disabled")]),
                                          "reasoning_effort": .string("none")]
        #expect(ThinkingProbe.applied(.off(ThinkingProbe.effortNone), to: extra)
                == .some(["temperature": .number(0.3), "reasoning_effort": .string("none")]))
        #expect(ThinkingProbe.applied(.notThinking, to: extra) == .some(["temperature": .number(0.3)]))
        #expect(ThinkingProbe.applied(.notThinking, to: ["thinking": .object(["type": .string("disabled")])]) == .some(nil))
        #expect(ThinkingProbe.applied(.cannotTurnOff, to: extra) == .none)
    }

    @Test func onlyProbesPassThroughProviders() {
        var cfg = SideRayConfig.default
        #expect(ThinkingProbe.signature(cfg) == nil)                                       // default watcher is Anthropic
        cfg.providers["ds"] = ProviderConfig(type: .openaiChat, baseURL: "https://api.deepseek.com/v1")
        cfg.roles.watcher = RoleConfig(provider: "ds", model: "deepseek-chat")
        #expect(ThinkingProbe.signature(cfg) == "openai_chat|https://api.deepseek.com/v1|deepseek-chat")
    }
}

@Suite struct DayHooksTests {
    @Test func festivalsAndSolarTerms() {
        #expect(DayHooks.names(on: at(22, 12), calendar: cal, zh: true).contains("冬至"))         // 2026-12-22
        #expect(DayHooks.names(on: at(21, 12, year: 2025), calendar: cal, zh: true).contains("冬至"))
        #expect(DayHooks.names(on: at(5, 12, month: 1), calendar: cal, zh: true).contains("小寒"))
        #expect(DayHooks.names(on: at(25, 12), calendar: cal, zh: false) == ["Christmas"])
        #expect(DayHooks.names(on: at(26, 12, month: 11), calendar: cal, zh: false).contains("Thanksgiving"))   // 4th Thu 2026
        // Lunar: Spring Festival 2027 is Feb 6, its eve Feb 5.
        #expect(DayHooks.names(on: at(6, 12, month: 2, year: 2027), calendar: cal, zh: true).contains("春节"))
        #expect(DayHooks.names(on: at(5, 12, month: 2, year: 2027), calendar: cal, zh: true).contains("除夕"))
        #expect(DayHooks.names(on: at(14, 12, month: 2, year: 2027), calendar: cal, zh: true).isEmpty)    // no Valentine's
    }

    @Test func weeklyBlock() {
        let zh = DayHooks.block(at(17, 10), calendar: cal, zh: true)!
        #expect(zh.hasPrefix("[日子] 今天农历") && zh.contains("冬至（12月22日，还有 5 天）") && zh.contains("平安夜"))
        let en = DayHooks.block(at(17, 10), calendar: cal, zh: false)!
        #expect(en.contains("Winter solstice") && en.contains("Christmas Eve (Dec 24, in 7 days)"))
        #expect(DayHooks.block(at(10, 10, month: 3), calendar: cal, zh: false) == nil)            // nothing that week
        #expect(DayHooks.lunarDate(at(6, 12, month: 2, year: 2027), calendar: cal) == "正月初一")
    }
}

@Suite @MainActor struct SensitiveSiteTests {
    @Test func learnedLabelsAndBuiltInsAreKnown() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sens-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"site:mybank.com": true, "site:docs.rs": false}"#.utf8).write(to: dir.appendingPathComponent("sensitive.json"))
        let l = LeisureLearner(url: dir.appendingPathComponent("leisure.json"))
        #expect(l.isSensitive(siteKey: "site:mybank.com") == true)
        #expect(l.isSensitive(siteKey: "site:docs.rs") == false)
        #expect(l.isSensitive(siteKey: "site:bilibili.com") == false)                              // built-in leisure
        #expect(l.isSensitive(siteKey: "site:unknown.example") == nil)
        #expect(l.canAsk("site:unknown.example"))
    }
}
