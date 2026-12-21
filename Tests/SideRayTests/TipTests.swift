import Foundation
import Testing
@testable import SideRay

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

@Suite struct TipGateTests {
    @Test func freshGateNeedsAUsefulTip() {
        let g = TipGate()
        #expect(g.requiredValue(now: t0) == 3)
        #expect(g.evaluate(value: 2, topic: "x", situation: .init(), lastAnyRemark: nil, now: t0) == .block("value 2 < 3"))
        #expect(g.evaluate(value: 3, topic: "x", situation: .init(), lastAnyRemark: nil, now: t0) == .allow)
    }

    @Test func gapAppliesAfterATipWithoutRaisingBar() {
        var g = TipGate()
        g.recordShown(at: at(0))
        #expect(g.evaluate(value: 5, topic: "x", situation: .init(), lastAnyRemark: nil, now: at(1)) == .block("tip gap"))
        #expect(g.requiredValue(now: at(3)) == 3)                // no implicit penalty right after a tip
        #expect(g.requiredValue(now: at(11)) == 3)
    }

    @Test func escDoesNotRaiseBarAndOnlyMuteQuietsTopic() {
        var g = TipGate()
        g.record(.dismissed, topic: "索引", at: at(0))
        g.record(.dismissed, topic: "并发", at: at(10))
        g.record(.dismissed, topic: "缓存", at: at(11))
        #expect(g.requiredValue(now: at(12)) == 3)               // Esc never raises the bar
        #expect(g.evaluate(value: 5, topic: "索引", situation: .init(), lastAnyRemark: nil, now: at(60)) == .allow)
        g.record(.muted, topic: "索引", at: at(15))
        #expect(g.evaluate(value: 5, topic: "索引", situation: .init(), lastAnyRemark: nil, now: at(60)) == .block("tip topic dismissed"))
        #expect(g.evaluate(value: 5, topic: "并发", situation: .init(), lastAnyRemark: nil, now: at(60)) == .allow)
        g.paceOffset = 1
        #expect(g.requiredValue(now: at(12)) == 4)               // explicit quieter command raises bar
    }

    @Test func takingATipUpLowersTheBar() {
        var g = TipGate()
        g.record(.accepted, topic: "x", at: at(0))
        #expect(g.requiredValue(now: at(5)) == 2)
        g.record(.ignored, topic: "y", at: at(6))
        #expect(g.requiredValue(now: at(7)) == 2)
        g.record(.dismissed, topic: "z", at: at(8))              // Esc doesn't cancel positive engagement
        #expect(g.requiredValue(now: at(9)) == 2)
    }

    @Test func situationAndOtherRemarks() {
        let g = TipGate()
        #expect(g.evaluate(value: 5, topic: "x", situation: .init(isTyping: true), lastAnyRemark: nil, now: t0) == .block("typing"))
        #expect(g.evaluate(value: 5, topic: "x", situation: .init(inMeeting: true), lastAnyRemark: nil, now: t0) == .block("in meeting"))
        #expect(g.evaluate(value: 5, topic: "x", situation: .init(), lastAnyRemark: t0.addingTimeInterval(-30), now: t0)
                == .block("just spoke"))
        #expect(g.couldAllow(situation: .init(), lastAnyRemark: nil, now: t0))
    }

    @Test func hourlySafetyCap() {
        var g = TipGate()
        for i in 0..<TipGate.hourlyCap { g.recordShown(at: at(Double(i) * 3)) }
        #expect(g.evaluate(value: 5, topic: "x", situation: .init(), lastAnyRemark: nil, now: at(40)) == .block("hourly tip cap 12"))
    }

    @Test func restoreFromLog() {
        func rec(_ m: Double, _ trigger: String, _ reaction: Reaction?, gate: String = "allowed") -> InterventionLog.Record {
            .init(ts: at(m), trigger: trigger, app: "x", context: "", speak: true, line: "l", topic: "索引",
                  gate: gate, reaction: reaction?.rawValue, latencyMs: 1, model: "m")
        }
        var g = TipGate()
        g.restore([rec(-30, "tip_pause", .muted), rec(-20, "keyframe", .dismissed), rec(-10, "tip_stuck", nil, gate: "blocked: x")],
                  now: t0)
        #expect(g.shownAt == [at(-30)])
        #expect(g.requiredValue(now: t0) == 3)
        #expect(g.evaluate(value: 5, topic: "索引", situation: .init(), lastAnyRemark: nil, now: t0) == .block("tip topic dismissed"))
    }
}

@Suite struct StuckDetectorTests {
    @Test func bouncingBetweenCodeAndLookupIsStuck() {
        var s = StuckDetector()
        let seq: [StuckDetector.Place] = [.code, .lookup, .other, .code, .lookup, .code]
        var fired = [Bool]()
        for (i, p) in seq.enumerated() { fired.append(s.note(p, at: at(Double(i)))) }
        #expect(fired == [false, false, false, false, false, false])
        let fifth = s.note(.lookup, at: at(6))                    // 5th hop
        #expect(fifth)
        let after = s.note(.code, at: at(7))                      // reset + cooldown
        #expect(!after)
    }

    @Test func slowSwitchingIsNotStuck() {
        var s = StuckDetector()
        var any = false
        for i in 0..<12 { any = s.note(i % 2 == 0 ? .code : .lookup, at: at(Double(i) * 4)) || any }   // one hop per 4 min
        #expect(!any)
    }

    @Test func places() {
        #expect(StuckDetector.place(bundleID: "com.microsoft.VSCode", url: nil) == .code)
        #expect(StuckDetector.place(bundleID: "com.apple.Terminal", url: nil) == .code)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://stackoverflow.com/questions/1") == .lookup)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://www.google.com/search?q=x") == .lookup)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://docs.python.org/3/") == .lookup)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://github.com/a/b/issues/3") == .lookup)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://chatgpt.com/c/1") == .lookup)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://github.com/a/b") == .other)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://linux.do/latest") == .other)
        #expect(StuckDetector.place(bundleID: "com.google.Chrome", url: "https://www.google.com/") == .other)
    }
}

@Suite struct TipDecisionTests {
    @Test func valueParsesFromFullAndStreamedJSON() {
        let raw = #"{"seen":"终端 for 循环","speak":true,"needsDeepLook":false,"value":4,"topic":"并发","sameAs":0,"reason":"r","line":"用 xargs -P"}"#
        #expect(WatcherDecision.parse(raw)?.value == 4)
        var p = WatcherStreamParser()
        let state = p.feed(raw)
        guard case .remark(let d) = state else { Issue.record("not a remark"); return }
        #expect(d.value == 4)
        #expect(WatcherDecision.parse(#"{"speak":true,"value":9,"line":"x"}"#)?.value == 5)   // clamped
    }

    @Test func tipTriggers() {
        #expect(WatchTrigger.parseCLI("tip:pause").name == "tip_pause")
        #expect(WatchTrigger.parseCLI("tip:stuck").name == "tip_stuck")
        let t = WatchTrigger.tip(.pause(app: "Code"))
        #expect(t.isTip && !t.isChat && !t.isPriority && t.wantsImage)
        #expect(WatchTrigger.isTipName("tip_stuck") && !WatchTrigger.isTipName("chat_back"))
    }

    @Test func tipPromptKeepsItsGuardrails() {
        let s = Persona.tipInstructions(memoryDir: FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID())"))
        #expect(s.contains(Persona.tipRules) && s.contains(Persona.tipFormat) && s.contains(Persona.defaultTipCriteria))
    }
}
