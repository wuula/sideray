import Foundation
import Testing
@testable import SideRay

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func fact(_ id: String, _ kind: MemoryFact.Kind, _ text: String, updated: Date = t0, expires: Date? = nil) -> MemoryFact {
    MemoryFact(id: id, kind: kind, text: text, source: .chat, createdAt: updated, updatedAt: updated, expiresAt: expires)
}

private func ids() -> () -> String {
    var n = 0
    return { n += 1; return "n\(n)" }
}

@Suite struct MemoryLogicTests {
    @Test func tokensMixCJKBigramsAndWords() {
        let t = MemoryLogic.tokens("用户在做 SideRay 的记忆功能，下周三交")
        #expect(t.contains("sideray") && t.contains("记忆") && t.contains("功能") && t.contains("周三"))
        #expect(!t.contains("用户"))                      // stop token
        #expect(MemoryLogic.tokens("猫").contains("猫"))   // single CJK char run
    }

    @Test func similarity() {
        #expect(MemoryLogic.similarity("用户在学日语", "用户在学日语") == 1)
        #expect(MemoryLogic.similarity("用户在学日语，准备 N2 考试", "用户在学日语准备N2考试") >= MemoryLogic.duplicateSimilarity)
        #expect(MemoryLogic.similarity("用户喜欢跑步", "用户计划周末去跑步") < MemoryLogic.duplicateSimilarity)
    }

    @Test func applyAddsDedupesUpdatesRemoves() {
        var facts = [fact("a", .life, "用户在做 SideRay 的记忆功能"), fact("b", .plan, "用户周五要交周报")]
        let ops = MemoryOps(
            add: [.init(kind: .life, text: "用户在做 SideRay 的记忆功能模块", until: nil),   // near-duplicate → updates "a"
                  .init(kind: .person, text: "同事小王和用户一起做 SideRay", until: nil),
                  .init(kind: .plan, text: "  ", until: nil)],                              // empty → skipped
            update: [.init(id: "zzz", text: "nope", until: nil)],                            // unknown id → ignored
            remove: ["b"])
        facts = MemoryLogic.apply(ops, to: facts, source: .chat, now: t0.addingTimeInterval(60), newID: ids())
        #expect(facts.map(\.id) == ["a", "n1"])
        #expect(facts[0].text == "用户在做 SideRay 的记忆功能模块" && facts[0].updatedAt == t0.addingTimeInterval(60))
        #expect(facts[0].createdAt == t0)
        #expect(facts[1].kind == .person && facts[1].source == .chat)
        // A browsing-derived fact confirmed in a conversation is now attributed to the conversation.
        let fromWeb = [MemoryFact(id: "w", kind: .life, text: "用户在看杭州的租房", source: .browsing,
                                  createdAt: t0, updatedAt: t0, expiresAt: nil)]
        let confirmed = MemoryLogic.apply(MemoryOps(update: [.init(id: "w", text: "用户定了杭州滨江的房子", until: nil)]),
                                          to: fromWeb, source: .chat, now: t0)
        #expect(confirmed[0].source == .chat && confirmed[0].createdAt == t0)
    }

    @Test func addCapAndDefaultLifetimes() {
        let adds = (1...8).map { MemoryOps.Add(kind: .interest, text: "兴趣\($0)号：\(["围棋", "摄影", "徒步", "咖啡", "编程", "钢琴", "滑雪", "园艺"][$0 - 1])", until: nil) }
        let many = MemoryLogic.apply(MemoryOps(add: adds), to: [], source: .browsing, now: t0, newID: ids())
        #expect(many.count == MemoryLogic.maxAddsPerRun)
        let timed = MemoryLogic.apply(MemoryOps(add: [.init(kind: .plan, text: "用户打算学游泳", until: nil),
                                                       .init(kind: .mood, text: "用户说这周很累", until: nil),
                                                       .init(kind: .preference, text: "用户不喜欢长回答", until: nil)]),
                                      to: [], source: .chat, now: t0, newID: ids())
        #expect(timed[0].expiresAt == t0.addingTimeInterval(30 * 86400))
        #expect(timed[1].expiresAt == t0.addingTimeInterval(3 * 86400))
        #expect(timed[2].expiresAt == nil)
        #expect(String(repeating: "长", count: 100).count > MemoryLogic.maxTextLength)
        let long = MemoryLogic.apply(MemoryOps(add: [.init(kind: .life, text: String(repeating: "长", count: 100), until: nil)]),
                                     to: [], source: .chat, now: t0, newID: ids())
        #expect(long[0].text.count == MemoryLogic.maxTextLength)
    }

    @Test func pruneExpiredAndCap() {
        let facts = [fact("old", .life, "a", updated: t0),
                     fact("gone", .plan, "b", updated: t0, expires: t0.addingTimeInterval(10)),
                     fact("new", .life, "c", updated: t0.addingTimeInterval(100))]
        #expect(MemoryLogic.pruned(facts, now: t0.addingTimeInterval(20)).map(\.id) == ["old", "new"])
        #expect(MemoryLogic.pruned(facts, now: t0.addingTimeInterval(20), maxFacts: 1).map(\.id) == ["new"])
    }

    @Test func relevantPrefersOverlapThenDuePlansThenRecency() {
        let now = t0.addingTimeInterval(10 * 86400)
        let facts = [fact("swim", .interest, "用户喜欢游泳", updated: t0),
                     fact("paper", .plan, "用户下周三要交论文初稿", updated: t0, expires: now.addingTimeInterval(2 * 86400)),
                     fact("cat", .life, "用户家里新养了一只猫", updated: now.addingTimeInterval(-3600)),
                     fact("go", .interest, "用户在学围棋", updated: t0)]
        let r = MemoryLogic.relevant(facts, query: "Safari — 围棋入门教程 第三课", now: now, limit: 3)
        #expect(r.map(\.id) == ["go", "paper", "cat"])
        #expect(MemoryLogic.relevant(facts, query: "", now: now, limit: 0).isEmpty)
        #expect(MemoryLogic.relevant(facts, query: "x", now: now, limit: 10).count == 4)
    }

    @Test func promptBlock() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let due = cal.date(from: DateComponents(year: 2027, month: 1, day: 20, hour: 23, minute: 59))!
        let f = fact("p", .plan, "用户要交论文初稿", expires: due)
        #expect(MemoryLogic.line(f, calendar: cal) == "- [计划] 用户要交论文初稿（到 2027-01-20）")
        #expect(MemoryLogic.promptBlock([]) == nil)
        let b = MemoryLogic.promptBlock([f, fact("i", .interest, "用户在学围棋")])!
        #expect(b.hasPrefix("[你记得的关于用户的事]") && b.contains("- [兴趣] 用户在学围棋"))
    }
}

@Suite struct MemoryExtractorTests {
    @Test func parsesOps() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let raw = """
        ```json
        {"add": [{"kind": "plan", "text": "用户 1 月 20 日交初稿", "until": "2027-01-20"},
                 {"kind": "PERSON", "text": "同事小王", "until": null},
                 {"kind": "secret", "text": "x"}, {"kind": "life", "text": ""}],
         "update": [{"id": "ab12", "text": "用户换到后端组", "until": null}, {"text": "no id"}],
         "remove": ["cd34", 5]}
        ```
        """
        let ops = try #require(MemoryExtractor.parse(raw, calendar: cal))
        #expect(ops.add.count == 2 && ops.add[1].kind == .person)
        #expect(ops.add[0].until == cal.date(from: DateComponents(year: 2027, month: 1, day: 20, hour: 23, minute: 59)))
        #expect(ops.update == [.init(id: "ab12", text: "用户换到后端组", until: nil)])
        #expect(ops.remove == ["cd34"])
        #expect(MemoryExtractor.parse("没有 JSON") == nil)
        #expect(try #require(MemoryExtractor.parse("{}")).isEmpty)
    }

    @Test func promptHasRulesExistingAndMaterial() {
        let existing = [fact("ab12", .interest, "用户在学围棋")]
        let conv = MemoryExtractor.prompt(.conversation([(user: "下周三要交论文", assistant: "好")]), existing: existing, now: t0)
        #expect(conv.contains("ab12 [interest] 用户在学围棋") && conv.contains("用户：下周三要交论文"))
        #expect(conv.contains("绝对不记") && conv.contains("健康和疾病") && conv.contains("只从用户自己说的话里提炼"))
        #expect(conv.contains("换算成具体日期") && conv.contains("今天是 \(DailyGoal.dayKey(t0))"))
        let web = MemoryExtractor.prompt(.browsing(day: "2027-01-12", summary: "[按 App 统计]\nSafari 60 分钟"), existing: [], now: t0)
        #expect(web.contains("（暂无）") && web.contains("2027-01-12") && web.contains("不能推断心情"))
        #expect(MemoryExtractor.Material.browsing(day: "d", summary: "s").source == .browsing)
        #expect(MemoryExtractor.Material.conversation([]).source == .chat)
    }
}

@Suite struct MemoryStoreTests {
    @Test @MainActor func roundTripDeleteClear() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = MemoryStore(dir: dir)
        #expect(s.facts.isEmpty)
        s.add(.interest, "用户在学围棋")
        s.apply(MemoryOps(add: [.init(kind: .plan, text: "用户周五交周报", until: nil)]), source: .chat, maxFacts: 300)
        s.markBrowsingDone("2027-01-12")
        let again = MemoryStore(dir: dir)
        #expect(again.facts.map(\.text) == ["用户在学围棋", "用户周五交周报"])
        #expect(again.facts[0].source == .manual && again.browsingDoneThrough == "2027-01-12")
        #expect(again.promptBlock(query: "围棋", limit: 1)?.contains("用户在学围棋") == true)
        again.delete(again.facts[0].id)
        #expect(MemoryStore(dir: dir).facts.count == 1)
        again.clear()
        #expect(MemoryStore(dir: dir).facts.isEmpty && MemoryStore(dir: dir).browsingDoneThrough == "2027-01-12")
    }

    @Test @MainActor func corruptFileIsKeptAside() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("facts.json")
        try Data("not json".utf8).write(to: url)
        let store = MemoryStore(dir: dir)
        #expect(store.facts.isEmpty)
        store.add(.interest, "用户在学围棋")
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("facts.corrupt-") }
        #expect(aside.count == 1)
        #expect(try String(contentsOf: dir.appendingPathComponent(aside[0]), encoding: .utf8) == "not json")
        #expect(MemoryStore(dir: dir).facts.count == 1)
    }

    @Test func configDefaults() throws {
        let m = try ConfigCodec.decode(Data("{}".utf8)).memory
        #expect(m == MemoryConfig() && m.enabled && m.learnFromBrowsing && m.factsInPrompt == 8)   // on by default
        let on = try ConfigCodec.decode(Data(#"{"memory": {"enabled": true, "learnFromBrowsing": false}}"#.utf8)).memory
        #expect(on.enabled && !on.learnFromBrowsing && on.maxFacts == 300)
    }
}
