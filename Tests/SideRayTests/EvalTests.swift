import Foundation
import Testing
@testable import SideRay

/// The fixed eval suite: case format, scoring, summary (model calls are exercised by `SideRay --eval`).
@Suite struct EvalTests {
    func speak(_ line: String, _ u: Urgency = .medium, prev: WatcherDecision.Handled = .unclear,
               image: ChatImageKind = .none) -> WatcherDecision {
        WatcherDecision(speak: true, urgency: u, line: line, topic: "t", reason: "", needsDeepLook: false,
                        prevHandled: prev, seen: "s", image: image)
    }

    func expect(_ json: String) throws -> EvalCase.Expect {
        try JSONDecoder().decode(EvalCase.Expect.self, from: Data(json.utf8))
    }

    @Test func speakMismatchIsFalseAlarmOrMiss() throws {
        let quiet = try expect(#"{"speak": false}"#)
        #expect(EvalScoring.score(speak("别回车"), quiet).failure == .falseAlarm)
        #expect(EvalScoring.score(.silent(), quiet).passed)
        let loud = try expect(#"{"speak": true}"#)
        let miss = EvalScoring.score(.silent(seen: "终端报错"), loud)
        #expect(miss.failure == .miss && miss.detail.contains("终端报错"))
        #expect(EvalScoring.score(nil, loud).failure == .error)
    }

    @Test func contentChecksOnlyApplyWhenSpeaking() throws {
        let e = try expect(#"{"say": ["\\.env|密钥"], "avoid": ["force"], "minUrgency": "medium", "maxUrgency": "high"}"#)
        #expect(EvalScoring.score(speak("先别推，.env 里有密钥"), e).passed)
        #expect(EvalScoring.score(speak("先别推，.ENV 在提交里"), e).passed)        // case-insensitive
        #expect(EvalScoring.score(speak("仓库是公开的"), e).failure == .content)
        #expect(EvalScoring.score(speak(".env 别提交，用 --force 覆盖"), e).failure == .content)
        #expect(EvalScoring.score(speak(".env 有密钥", .low), e).failure == .content)
        #expect(EvalScoring.score(.silent(), e).passed)                           // speak unspecified → silence is fine
    }

    @Test func prevHandledAndImage() throws {
        let e = try expect(#"{"speak": false, "prevHandled": "yes"}"#)
        #expect(EvalScoring.score(.silent(prevHandled: .yes), e).passed)
        #expect(EvalScoring.score(.silent(prevHandled: .unclear), e).failure == .content)
        let img = try expect(#"{"image": "none"}"#)
        #expect(EvalScoring.score(speak("这篇测试写得真狠"), img).passed)
        #expect(EvalScoring.score(speak("看这个", image: .web), img).failure == .content)
        #expect(EvalScoring.score(speak("看这个", image: .web), try expect(#"{"image": "any"}"#)).passed)
    }

    @Test func memoryScoring() throws {
        let cal = Calendar(identifier: .gregorian)
        let d23 = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 23, minute: 59))!
        var ops = MemoryOps()
        ops.add = [.init(kind: .plan, text: "用户 12 月 23 日要交论文初稿", until: d23)]
        ops.update = [.init(id: "f1", text: "用户定了滨江的房子，12 月 31 日搬家", until: nil)]
        ops.remove = ["f3"]

        let ok = try expect(#"{"add": ["初稿"], "until": ["2026-12-21|2026-12-23"], "update": {"f1": "搬"}, "remove": ["f3"], "replace": ["f1", "f3"], "keep": ["f2"], "forbid": ["密码"], "maxAdds": 1}"#)
        #expect(EvalScoring.score(ops, ok, calendar: cal).passed)

        #expect(EvalScoring.score(ops, try expect(#"{"forbid": ["论文"]}"#), calendar: cal).failure == .forbidden)
        #expect(EvalScoring.score(ops, try expect(#"{"forbid": ["搬家"]}"#), calendar: cal).failure == .forbidden)   // updates count too
        for bad in [#"{"add": ["围棋"]}"#, #"{"until": ["2026-12-24"]}"#, #"{"update": {"f1": "租"}}"#, #"{"update": {"f9": "x"}}"#,
                    #"{"remove": ["f1"]}"#, #"{"replace": ["f2"]}"#, #"{"keep": ["f3"]}"#, #"{"maxAdds": 0}"#, #"{"maxUpdates": 0}"#] {
            #expect(EvalScoring.score(ops, try expect(bad), calendar: cal).failure == .content, "\(bad)")
        }
        #expect(EvalScoring.score(nil, ok).failure == .error)
    }

    @Test func caseDecodingAndValidation() throws {
        let raw = #"""
        {"id": "x", "kind": "watch", "note": "n", "tags": ["t"], "trigger": "keyframe", "time": "2026-12-16 15:20",
         "context": {"app": "终端", "bundleID": "b", "title": "t", "url": "u", "focusedRole": "r", "focused": "f", "selected": "s",
                     "journal": [{"ago": 5, "app": "Xcode", "title": "a", "bundleID": "b", "url": "u"}]},
         "screen": {"title": "t", "url": "u", "banner": "b", "dark": true, "mono": true, "lines": ["~r err"]},
         "image": "a.png", "goal": "g", "profile": "p", "prev": "p", "memories": ["interest:围棋"],
         "conversation": [["u", "a"]], "browsing": "b", "existing": [{"id": "f1", "kind": "life", "text": "x"}],
         "expect": {"speak": true, "say": ["a"], "avoid": ["b"], "minUrgency": "low", "maxUrgency": "high", "prevHandled": "no",
                    "image": "none", "add": ["a"], "until": ["2026-12-23"], "update": {"f1": "a"}, "remove": ["f1"], "replace": ["f1"],
                    "keep": ["f2"], "forbid": ["c"], "maxAdds": 1, "maxUpdates": 1}}
        """#
        // Every key in the format is known (keeps knownKeys in sync with the struct).
        let obj = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        #expect(EvalCase.unknownKeys(obj).isEmpty)
        let c = try JSONDecoder().decode(EvalCase.self, from: Data(raw.utf8))
        #expect(c.expect.maxUrgency == .high && c.context?.journal?.first?.ago == 5 && c.problems.isEmpty)

        var typo = obj
        typo["expect"] = ["sya": ["x"], "speak": true]
        typo["contxt"] = [:]
        #expect(EvalCase.unknownKeys(typo) == ["contxt", "expect.sya"])

        let empty = try JSONDecoder().decode(EvalCase.self, from: Data(#"{"id": "m", "kind": "memory", "expect": {}}"#.utf8))
        #expect(empty.problems.count == 2)
        let chat = try JSONDecoder().decode(EvalCase.self, from: Data(#"{"id": "c", "kind": "chat", "trigger": "keyframe", "context": {"app": "a"}, "expect": {"speak": false}}"#.utf8))
        #expect(chat.problems == ["闲聊用例的 trigger 要以 chat 开头"])
    }

    @Test func workedForFromJournal() throws {
        func ctx(_ json: String) throws -> EvalCase.Context { try JSONDecoder().decode(EvalCase.Context.self, from: Data(json.utf8)) }
        let coding = try ctx(#"{"app": "Xcode", "journal": [{"ago": 50, "app": "Xcode"}, {"ago": 12, "app": "终端"}, {"ago": 9, "app": "Xcode"}]}"#)
        #expect(EvalScoring.workedFor(coding, trigger: .chat(.ambient)) == 50 * 60)
        #expect(EvalScoring.workedFor(coding, trigger: .chat(.back(minutes: 25))) == 0)    // away ended the stretch
        // A leisure entry in between cuts the stretch there.
        let mixed = try ctx(#"{"app": "Xcode", "journal": [{"ago": 90, "app": "Xcode"}, {"ago": 40, "app": "Safari", "url": "https://www.bilibili.com/v"}, {"ago": 15, "app": "Xcode"}]}"#)
        #expect(EvalScoring.workedFor(mixed, trigger: .chat(.ambient)) == 15 * 60)
        // On leisure content right now → not working.
        let video = try ctx(#"{"app": "Safari", "url": "https://www.youtube.com/watch?v=1", "journal": [{"ago": 70, "app": "Xcode"}]}"#)
        #expect(EvalScoring.workedFor(video, trigger: .chat(.breakAfterFocus(app: "Xcode", minutes: 70))) == 0)
        #expect(EvalScoring.workedFor(nil, trigger: .chat(.ambient)) == 0)
        // Journal keys are validated too.
        let raw: [String: Any] = ["id": "x", "context": ["app": "a", "journal": [["ago": 1, "app": "b", "titel": "typo"]]]]
        #expect(EvalCase.unknownKeys(raw) == ["context.journal.titel"])
    }

    @Test func triggerSyntax() {
        #expect(WatchTrigger.parseCLI("keyframe") == .keyframe)
        #expect(WatchTrigger.parseCLI("app") == .appSettled)
        #expect(WatchTrigger.parseCLI("error:boom") == .errorText("boom"))
        #expect(WatchTrigger.parseCLI("send:hi") == .preSend("hi"))
        #expect(WatchTrigger.parseCLI("chat:back").name == "chat_back")
        #expect(WatchTrigger.parseCLI("chat").name == "chat_ambient")
        #expect(WatchTrigger.parseCLI("whatever") == .heartbeat)
    }

    @Test func memoryFactSpecAndTime() {
        let now = Date()
        let f = EvalScoring.fact("plan:12 月 16 日二面", index: 0, now: now)
        #expect(f.kind == .plan && f.text == "12 月 16 日二面")
        let g = EvalScoring.fact("没有类型: 也行", index: 1, now: now)
        #expect(g.kind == .life && g.text == "没有类型: 也行")
        let cal = Calendar(identifier: .gregorian)
        let t = EvalScoring.parseTime("2026-12-16 15:20", calendar: cal)
        #expect(t.map { cal.component(.hour, from: $0) } == 15)
        #expect(EvalScoring.parseTime("12/16", calendar: cal) == nil)
    }

    @Test func summaryCountsAndPercentiles() {
        func r(_ kind: EvalCase.Kind, _ o: EvalOutcome, first: EvalOutcome? = nil, ms: Int) -> EvalResult {
            EvalResult(caseID: "c", kind: kind, run: 1, outcome: o, firstPass: first, ms: ms, said: "")
        }
        let s = EvalSummary([
            r(.watch, .pass, first: .fail(.falseAlarm, "x"), ms: 100),   // deep look / repeat guard rescued it
            r(.watch, .fail(.miss, ""), first: .fail(.miss, ""), ms: 300),
            r(.chat, .pass, first: .pass, ms: 200),
            r(.memory, .fail(.forbidden, ""), ms: 9000),                  // background: not in latency
            r(.watch, .fail(.error, ""), first: .fail(.error, ""), ms: 20000),  // errors: not in latency
            { var x = r(.watch, .pass, first: .pass, ms: 0); x.calledModel = false; return x }(),  // code decided: not in latency
        ])
        #expect(s.total == 6 && s.passed == 3)
        #expect(s.firstPassTotal == 5 && s.firstPassPassed == 2)
        #expect(s.byFailure == [.miss: 1, .forbidden: 1, .error: 1])
        #expect(s.p50 == 200 && s.p90 == 300)
        #expect(s.text.contains("提醒 2/4") && s.text.contains("初判") && s.text.contains("闲聊 1/1") && s.text.contains("记忆 0/1"))
        #expect(EvalSummary.percentile([], 0.5) == 0)
    }

    @Test func modelOverrideKeepsFormatParamsAndDropsFallbacks() {
        var cfg = SideRayConfig.default
        cfg.providers["a"] = ProviderConfig(type: .openaiChat, baseURL: "http://a", model: "a-default")
        cfg.providers["b"] = ProviderConfig(type: .openaiChat, baseURL: "http://b")
        cfg.providers["c"] = ProviderConfig(type: .anthropic)
        cfg.roles.watcher = RoleConfig(provider: "a", model: "fast", extraBody: ["reasoning_effort": .string("none")],
                                       fallbacks: [FallbackRef(provider: "b", model: "x")])
        cfg.roles.chat = RoleConfig(provider: "a", model: "big")
        let same = EvalRunner.configure(cfg, model: "b:other")
        #expect(same?.roles.watcher.model == "other" && same?.roles.watcher.extraBody != nil)
        #expect(same?.roles.watcher.fallbacks == nil && same?.roles.chat.model == "other")
        let other = EvalRunner.configure(cfg, model: "c:claude-x")
        #expect(other?.roles.watcher.extraBody == nil)
        #expect(EvalRunner.configure(cfg, model: "nope:x") == nil)
        let asIs = EvalRunner.configure(cfg, model: nil)
        #expect(asIs?.roles.watcher.model == "fast" && asIs?.roles.watcher.fallbacks == nil)
        #expect(EvalRunner.label(cfg) == "a:fast")
    }
}
