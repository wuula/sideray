import Foundation
import Testing
@testable import SideRay

/// Semantic repeat guard (`sameAs`) and implicit acceptance (`prevHandled`).
@Suite struct RepeatGuardTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func remark(_ id: Int64, _ line: String, topic: String, urgency: Urgency = .medium,
                minutesAgo: Double, reaction: String? = nil) -> WatcherPolicy.RecentRemark {
        .init(id: id, line: line, topic: topic, urgency: urgency, reaction: reaction,
              at: now.addingTimeInterval(-minutesAgo * 60))
    }

    func decision(sameAs: Int, urgency: Urgency = .medium, topic: String = "新话题") -> WatcherDecision {
        WatcherDecision(speak: true, urgency: urgency, line: "x", topic: topic, reason: "", needsDeepLook: false, sameAs: sameAs)
    }

    func block(_ d: WatcherDecision, _ all: [WatcherPolicy.RecentRemark], same: Double = 1800, topic: Double = 180) -> String? {
        let listed = WatcherPolicy.listed(all, window: same, now: now)
        return WatcherPolicy.repeatBlock(d, listed: listed, all: all, sameThingWindow: same, topicWindow: topic, now: now)
    }

    /// The real case from the log: four rephrasings of "you're deleting a repo" in 7 minutes, all different topics.
    @Test func sameThingWithDifferentTopicIsBlocked() {
        let all = [remark(1, "删 wuula/pi-purge 不可恢复", topic: "删除仓库", urgency: .high, minutesAgo: 7)]
        #expect(block(decision(sameAs: 1, urgency: .high, topic: "仓库消失"), all)?.hasPrefix("same as #1") == true)
    }

    @Test func escalationToHighIsAllowedOnce() {
        let all = [remark(1, "编辑器和终端不是同一个项目", topic: "分支不一致", urgency: .low, minutesAgo: 1)]
        #expect(block(decision(sameAs: 1, urgency: .medium), all) != nil)     // medium isn't an escalation worth repeating
        #expect(block(decision(sameAs: 1, urgency: .high), all) == nil)
    }

    @Test func sameThingExpiresAndCanBeDisabled() {
        let old = [remark(1, "a", topic: "t1", minutesAgo: 31)]
        #expect(block(decision(sameAs: 1), old) == nil)                       // not even listed any more
        let recent = [remark(1, "a", topic: "t1", minutesAgo: 5)]
        #expect(block(decision(sameAs: 1), recent, same: 0) == nil)
    }

    @Test func outOfRangeSameAsIsIgnoredAndTopicGuardStillWorks() {
        let all = [remark(1, "a", topic: "报错", minutesAgo: 2)]
        #expect(block(decision(sameAs: 7), all) == nil)
        #expect(block(decision(sameAs: 0, topic: " 报错 "), all) == "repeat topic within 180s")
    }

    @Test func numbersInPromptMatchListedOrder() {
        let all = (1...13).map { remark(Int64($0), "第\($0)条", topic: "t\($0)", minutesAgo: Double(24 - $0)) }
        let listed = WatcherPolicy.listed(all, window: 1800, now: now)
        #expect(listed.count == WatcherPolicy.maxListedRemarks && listed.first?.id == 4)
        let m = WatcherPolicy.userMessage(trigger: .heartbeat, context: "", recentRemarks: listed, now: now)
        #expect(m.contains("#1 · 20 分钟前 · 未知：第4条") && m.contains("#10 · 11 分钟前 · 未知：第13条"))
        // sameAs 2 → the second listed remark (id 5), which is 19 minutes old.
        #expect(block(decision(sameAs: 2), all) == "same as #2 (1140s ago)")
    }

    /// The real case: "two renders share one GPU" said at 2:07, Esc'd at 3:43, said again at 5:34.
    @Test func sameThingStaysBlockedForHalfADay() {
        let window = WatcherPolicy.sameThingWindow(1800)
        #expect(window == 12 * 3600 && WatcherPolicy.sameThingWindow(0) == 0)
        let all = [remark(1, "两条 colab_render 共用一张卡", topic: "渲染卡并发", minutesAgo: 110, reaction: "dismissed")]
        let listed = WatcherPolicy.listed(all, window: window, now: now)
        #expect(listed.count == 1)
        #expect(WatcherPolicy.repeatBlock(decision(sameAs: 1, topic: "GPU 共用"), listed: listed, all: all,
                                          sameThingWindow: window, topicWindow: 180, now: now) != nil)
        #expect(WatcherPolicy.listed([remark(1, "a", topic: "t", minutesAgo: 13 * 60)], window: window, now: now).isEmpty)
    }

    @Test func pendingIsNewestUnresolvedRemarkWithinTenMinutes() {
        let faded = remark(2, "Chrome 正被自动化控制", topic: "自动化", minutesAgo: 3, reaction: "ignored")
        #expect(WatcherPolicy.pending([remark(1, "a", topic: "x", minutesAgo: 5), faded], now: now) == faded)
        #expect(WatcherPolicy.pending([remark(1, "a", topic: "x", minutesAgo: 11)], now: now) == nil)
        #expect(WatcherPolicy.pending([remark(1, "a", topic: "x", minutesAgo: 1, reaction: "accepted")], now: now) == nil)
        #expect(WatcherPolicy.pending([remark(1, "a", topic: "x", minutesAgo: 1, reaction: "dismissed")], now: now) == nil)
        let m = WatcherPolicy.userMessage(trigger: .keyframe, context: "", recentRemarks: [faded], pending: faded, now: now)
        #expect(m.contains("[上一条提醒] #1 3 分钟前：Chrome 正被自动化控制"))
    }

    @Test func reactionPrecedence() {
        #expect(Reaction.accepted.outranks(.ignored) && Reaction.muted.outranks(.accepted) && Reaction.ignored.outranks(nil))
        #expect(!Reaction.ignored.outranks(.accepted) && !Reaction.accepted.outranks(.dismissed) && !Reaction.accepted.outranks(.accepted))
    }

    @Test func logUpgradesFadedRemarkToAccepted() async throws {
        let log = try InterventionLog(url: FileManager.default.temporaryDirectory.appendingPathComponent("iv-\(UUID().uuidString).sqlite"))
        let rec = InterventionLog.Record(ts: Date(), trigger: "keyframe", app: "Chrome", context: "", speak: true, urgency: "medium",
                                         line: "l", topic: "t", reason: "", gate: "allowed", latencyMs: 1, model: "m")
        let id = try #require(await log.record(rec, silentRate: 0))
        await log.setReaction(id, .ignored)
        await log.setReaction(id, .accepted)          // implicit: the screen shows it was acted on
        await log.setReaction(id, .ignored)           // late fade must not downgrade
        #expect(await log.recent().first?.reaction == "accepted")
        await log.setReaction(id, .muted)
        #expect(await log.recent().first?.reaction == "muted")
    }
}

@Suite struct DecisionFieldTests {
    @Test func parsesNewFieldsLeniently() throws {
        let d = try #require(WatcherDecision.parse(#"{"prevHandled":"yes","speak":true,"needsDeepLook":false,"urgency":"high","topic":"删仓库","sameAs":"2","line":"x","reason":""}"#))
        #expect(d.sameAs == 2 && d.prevHandled == .yes)
        let old = try #require(WatcherDecision.parse(#"{"speak":false,"line":""}"#))   // older/other models omit them
        #expect(old.sameAs == 0 && old.prevHandled == .unclear)
        #expect(WatcherDecision.parse(#"{"prevHandled":true,"sameAs":-3,"speak":false}"#).map { ($0.prevHandled, $0.sameAs) }! == (.yes, 0))
    }

    @Test func streamParserCarriesNewFields() {
        var p = WatcherStreamParser()
        #expect(p.feed(#"{"prevHandled": "yes", "speak": false, "needsDeepLook": false"#) == .silent)
        #expect(p.prevHandled == .yes)

        var q = WatcherStreamParser()
        #expect(q.feed(#"{"prevHandled":"no","speak":true,"needsDeepLook":false,"urgency":"high","topic":"删仓库","sameAs":1"#) == .undecided)
        guard case .remark(let d) = q.feed(#"2,"line":"仓库没了","reason":"r"}"#) else { Issue.record("expected remark"); return }
        #expect(d.sameAs == 12 && d.prevHandled == .no && d.line == "仓库没了")
    }

    @Test func schemaListsEveryFieldAsRequired() throws {
        let obj = try #require(JSON.dict(WatcherDecision.schemaJSON))
        let req = Set(obj["required"] as? [String] ?? [])
        let props = Set((obj["properties"] as? [String: Any] ?? [:]).keys)
        #expect(req == props && req.contains("sameAs") && req.contains("prevHandled"))
    }
}
