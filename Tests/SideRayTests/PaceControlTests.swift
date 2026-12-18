import Foundation
import Testing
@testable import SideRay

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct PaceCommandTests {
    @Test func parsesChineseAndEnglishCommands() {
        #expect(PaceCommand.parse("多说点") == .moreActive)
        #expect(PaceCommand.parse("今天多陪我聊会儿！") == .moreActive)
        #expect(PaceCommand.parse("talk more please") == .moreActive)

        #expect(PaceCommand.parse("安静一点") == .quieter)
        #expect(PaceCommand.parse("少说点") == .quieter)
        #expect(PaceCommand.parse("be quieter") == .quieter)

        #expect(PaceCommand.parse("写代码时别闲聊") == .noChatDuringWork)
        #expect(PaceCommand.parse("don't chat while coding") == .noChatDuringWork)

        #expect(PaceCommand.parse("工作时也可以聊两句") == .allowChatDuringWork)
        #expect(PaceCommand.parse("you can chat while working") == .allowChatDuringWork)

        #expect(PaceCommand.parse("恢复默认频率") == .reset)
        #expect(PaceCommand.parse("reset pace") == .reset)
    }

    @Test func ignoresQuestionsAndLongSentences() {
        #expect(PaceCommand.parse("为什么你现在少说点了？") == nil)
        #expect(PaceCommand.parse("Can you talk more about Swift concurrency?") == nil)
        #expect(PaceCommand.parse("我今天下午要写一段很长很长的架构设计文档，顺便问下你平时是不是应该多说点关于性能分析的内容") == nil)
        // Bare mute words belong to Review.isMuteCommand, not PaceCommand.
        #expect(PaceCommand.parse("闭嘴") == nil)
        #expect(PaceCommand.parse("安静") == nil)
    }

    @Test func appliesAndPersistsPreference() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pace-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        var pref = PacePreference()
        _ = PaceCommand.moreActive.apply(to: &pref, now: t0)
        #expect(pref.offset == -1 && pref.promptHint != nil)
        _ = PaceCommand.moreActive.apply(to: &pref, now: t0)
        _ = PaceCommand.moreActive.apply(to: &pref, now: t0)
        #expect(pref.offset == -2)   // clamped
        _ = PaceCommand.noChatDuringWork.apply(to: &pref, now: t0)
        #expect(pref.chatDuringWork == false)

        pref.save(to: url)
        let loaded = PacePreference.load(from: url)
        #expect(loaded.offset == -2 && loaded.chatDuringWork == false)

        _ = PaceCommand.reset.apply(to: &pref, now: t0)
        #expect(pref.offset == 0 && pref.chatDuringWork == nil && pref.promptHint == nil)
    }
}

@Suite struct GateFallbackTests {
    @Test func typingDefersRemindersAndTipsButNotChat() {
        #expect(GateFallback.decide(blockReason: "typing", isChat: false, isTip: false, urgency: .medium,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: nil, now: t0) == .deferUntilPause)
        #expect(GateFallback.decide(blockReason: "typing", isChat: false, isTip: true, urgency: .low,
                                    tipValue: 3, tipRequired: 3, lastInboxAt: nil, now: t0) == .deferUntilPause)
        #expect(GateFallback.decide(blockReason: "typing", isChat: false, isTip: true, urgency: .low,
                                    tipValue: 2, tipRequired: 3, lastInboxAt: nil, now: t0) == .drop)
        #expect(GateFallback.decide(blockReason: "typing", isChat: true, isTip: false, urgency: .low,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: nil, now: t0) == .drop)
    }

    @Test func cooldownAndJustSpokeDowngradeWorthwhileRemarksToInboxWithThrottle() {
        #expect(GateFallback.decide(blockReason: "cooldown", isChat: false, isTip: false, urgency: .medium,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: nil, now: t0) == .quietInbox)
        #expect(GateFallback.decide(blockReason: "cooldown", isChat: false, isTip: false, urgency: .low,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: nil, now: t0) == .drop)
        #expect(GateFallback.decide(blockReason: "tip gap", isChat: false, isTip: true, urgency: .low,
                                    tipValue: 4, tipRequired: 3, lastInboxAt: nil, now: t0) == .quietInbox)
        // Throttled if an inbox note was just left.
        #expect(GateFallback.decide(blockReason: "cooldown", isChat: false, isTip: false, urgency: .medium,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: t0.addingTimeInterval(-30), now: t0) == .drop)
        #expect(GateFallback.decide(blockReason: "cooldown", isChat: false, isTip: false, urgency: .medium,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: t0.addingTimeInterval(-65), now: t0) == .quietInbox)
        // Never downgrade duplicates or meetings.
        #expect(GateFallback.decide(blockReason: "same as #1 (60s ago)", isChat: false, isTip: false, urgency: .high,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: nil, now: t0) == .drop)
        #expect(GateFallback.decide(blockReason: "in meeting", isChat: false, isTip: false, urgency: .medium,
                                    tipValue: 0, tipRequired: 3, lastInboxAt: nil, now: t0) == .drop)
    }
}

@Suite struct BidirectionalElasticityTests {
    @Test func interruptGateExpandsAtHighEngagementAndRespectsPaceOffset() {
        var g = InterruptGate(config: InterruptConfig())
        for i in 0..<5 { g.record(.accepted, topic: "t\(i)", channel: .screen, at: t0) }
        #expect(g.channelShift(.screen, now: t0) == -2)
        #expect(g.cooldownSeconds(channel: .screen, now: t0) == 75)
        #expect(g.hourlyCap(channel: .screen, now: t0) == 12)

        // Explicit quieter offset tightens immediately.
        g.paceOffset = 2
        #expect(g.channelShift(.screen, now: t0) == 0)
        #expect(g.cooldownSeconds(channel: .screen, now: t0) == 300)
    }

    @Test func tipGateRelaxesGapAndRecentPenaltyWhenWarmOrActive() {
        var g = TipGate()
        g.recordShown(at: t0)
        g.record(.accepted, topic: "a", at: t0.addingTimeInterval(10))
        g.record(.accepted, topic: "b", at: t0.addingTimeInterval(20))
        // Warm (2+ accepted): no recent +1 penalty and min gap halves to 60s.
        #expect(g.requiredValue(now: t0.addingTimeInterval(90)) == 2)
        #expect(g.effectiveMinGap(now: t0.addingTimeInterval(90)) == 60)
        #expect(g.evaluate(value: 2, topic: "c", situation: .init(), lastAnyRemark: nil, now: t0.addingTimeInterval(90)) == .allow)

        // Quieter pace tightens it back.
        g.paceOffset = 1
        #expect(g.requiredValue(now: t0.addingTimeInterval(90)) == 4)
        #expect(g.effectiveMinGap(now: t0.addingTimeInterval(90)) == 240)
    }

    @Test func companionGateAmbientMeanAndWorkOverride() {
        var g = CompanionGate(config: CompanionConfig())
        #expect(g.ambientMean(now: t0) == 45)
        g.record(.accepted, at: t0)
        g.record(.accepted, at: t0)
        // Warmed up: gap shrinks to 10m → ambient mean tracks down to 15m.
        #expect(g.ambientMean(now: t0.addingTimeInterval(60)) == 15)

        // Explicit work-chat override wins over adaptive focus rule.
        g.chatDuringWorkOverride = true
        #expect(g.evaluate(situation: .init(), lastAnyRemark: nil, workedFor: 45 * 60, now: t0) == .allow)
        g.chatDuringWorkOverride = false
        #expect(g.evaluate(situation: .init(), lastAnyRemark: nil, workedFor: 45 * 60, now: t0) == .block("deep work 45m"))

        // Explicit moreActive shrinks gap & ambient mean even before replying.
        var active = CompanionGate(config: CompanionConfig())
        active.paceOffset = -1
        #expect(active.currentGap(now: t0) == 18 * 60)
        #expect(active.ambientMean(now: t0) == 27)
        #expect(active.evaluate(situation: .init(), lastAnyRemark: nil, workedFor: 45 * 60, now: t0) == .allow)
    }
}
