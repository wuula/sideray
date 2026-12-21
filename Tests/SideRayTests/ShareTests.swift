import Foundation
import Testing
@testable import SideRay

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC

private func cal() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}

@Suite struct ShareSourceTests {
    @Test func wikipediaSearch() {
        let json = #"{"query":{"search":[{"title":"死活题","snippet":"<span class=\"searchmatch\">围棋</span>中的&quot;死活&quot;问题"},{"title":"Go (game)","snippet":""}]}}"#
        let c = ShareSources.parseWikipediaSearch(Data(json.utf8), lang: "zh")
        #expect(c.count == 2)
        #expect(c[0].title == "死活题" && c[0].snippet == "围棋中的\"死活\"问题" && c[0].source == "wikipedia-zh")
        #expect(c[0].url == "https://zh.wikipedia.org/wiki/%E6%AD%BB%E6%B4%BB%E9%A2%98")
        #expect(c[1].url == "https://zh.wikipedia.org/wiki/Go_(game)")
        #expect(ShareSources.parseWikipediaSearch(Data("oops".utf8), lang: "zh").isEmpty)
    }

    @Test func hackerNews() {
        let json = #"{"hits":[{"title":"Show HN: A Go AI","url":"https://example.com/go","objectID":"1","points":120},{"title":"Ask HN: Go books?","url":"","objectID":"2","points":40},{"objectID":"3"}]}"#
        let c = ShareSources.parseHackerNews(Data(json.utf8))
        #expect(c.map(\.url) == ["https://example.com/go", "https://news.ycombinator.com/item?id=2"])
        #expect(c[0].snippet == "Hacker News 120 points" && c[0].source == "hackernews")
    }

    @Test func requestURLsCarryOnlyTheQuery() {
        let w = ShareSources.wikipediaSearchURL("围棋 死活", lang: "zh").absoluteString
        #expect(w.hasPrefix("https://zh.wikipedia.org/w/api.php?") && w.contains("srsearch=%E5%9B%B4%E6%A3%8B%20%E6%AD%BB%E6%B4%BB"))
        let h = ShareSources.hackerNewsURL("go engine", since: t0).absoluteString
        #expect(h.contains("query=go%20engine") && h.contains("created_at_i%3E1800000000"))
    }
}

@Suite struct LinkPreviewTests {
    @Test func videoEmbeds() {
        func e(_ s: String) -> String? { LinkPreviewer.embedURL(URL(string: s)!)?.absoluteString }
        #expect(e("https://www.youtube.com/watch?v=abc_DEF-123&t=4") == "https://www.youtube.com/embed/abc_DEF-123")
        #expect(e("https://youtu.be/abc123") == "https://www.youtube.com/embed/abc123")
        #expect(e("https://m.youtube.com/shorts/xyz") == "https://www.youtube.com/embed/xyz")
        #expect(e("https://www.bilibili.com/video/BV1xx411c7mD/?p=2") == "https://player.bilibili.com/player.html?bvid=BV1xx411c7mD&autoplay=0")
        #expect(e("https://www.youtube.com/watch?v=a%22b") == nil)       // odd id → not embedded
        #expect(e("https://example.com/watch?v=abc") == nil)
        #expect(e("https://notyoutube.com/watch?v=abc") == nil)
    }

    @Test func wikipediaSummary() {
        let json = #"{"type":"standard","title":"死活题","extract":"死活题是围棋术语……","thumbnail":{"source":"https://upload.wikimedia.org/x.png"},"content_urls":{"desktop":{"page":"https://zh.wikipedia.org/wiki/%E6%AD%BB"}}}"#
        let p = LinkPreviewer.parseWikipediaSummary(Data(json.utf8))
        #expect(p == LinkPreview(title: "死活题", summary: "死活题是围棋术语……", url: "https://zh.wikipedia.org/zh-cn/%E6%AD%BB",
                                 imageURL: "https://upload.wikimedia.org/x.png"))
        // displaytitle (variant-converted) wins over the stored title; English pages keep /wiki/.
        let trad = #"{"title":"飛刀定式","displaytitle":"<span lang=\"zh-Hans-CN\"><span class=\"mw-page-title-main\">飞刀定式</span></span>","content_urls":{"desktop":{"page":"https://en.wikipedia.org/wiki/X"}}}"#
        let t = LinkPreviewer.parseWikipediaSummary(Data(trad.utf8))
        #expect(t?.title == "飞刀定式" && t?.url == "https://en.wikipedia.org/wiki/X")
        #expect(p?.kind == .link)
        #expect(LinkPreviewer.parseWikipediaSummary(Data(#"{"type":"disambiguation","title":"x","content_urls":{"desktop":{"page":"u"}}}"#.utf8)) == nil)
    }

    @Test func openGraph() {
        let html = """
        <html><head><title>Fallback</title>
        <meta property="og:title" content="Ten Go proverbs &amp; why">
        <meta content="A tour of the proverbs" name="description">
        <meta property="og:image" content="/img/cover.jpg">
        </head></html>
        """
        let og = LinkPreviewer.parseOpenGraph(html, base: URL(string: "https://example.com/post/1")!)
        #expect(og.title == "Ten Go proverbs & why")
        #expect(og.description == "A tour of the proverbs")
        #expect(og.image == "https://example.com/img/cover.jpg")
        let bare = LinkPreviewer.parseOpenGraph("<title> Only title </title>", base: URL(string: "https://e.com")!)
        #expect(bare.title == "Only title" && bare.image == nil && bare.description == nil)
    }
}

@Suite struct ShareCuratorTests {
    func fact(_ id: String, _ kind: MemoryFact.Kind, _ text: String) -> MemoryFact {
        MemoryFact(id: id, kind: kind, text: text, source: .chat, createdAt: t0, updatedAt: t0, expiresAt: nil)
    }

    @Test func topicsPreferInterestsAndRotate() {
        let facts = [fact("l", .life, "用户在做 PhotoSorter 项目"), fact("m", .mood, "用户说这周很累"),
                     fact("g", .interest, "用户在学围棋，看死活题"), fact("c", .interest, "用户喜欢手冲咖啡")]
        let t = ShareCurator.topics(facts, avoid: [], limit: 3, shuffle: { $0 })
        #expect(t.map(\.id) == ["g", "c", "l"])                       // mood never seeds a share
        let rotated = ShareCurator.topics(facts, avoid: ["围棋：死活题入门"], limit: 3, shuffle: { $0 })
        #expect(rotated.map(\.id) == ["c", "l"])
        let byFact = ShareCurator.topics(facts, avoid: [], avoidFacts: ["g", "c"], limit: 3, shuffle: { $0 })
        #expect(byFact.map(\.id) == ["l"])
    }

    @Test func querySanitizing() {
        #expect(ShareCurator.sanitize(" 围棋 死活题 ") == "围棋 死活题")
        #expect(ShareCurator.sanitize("me@example.com") == "")
        #expect(ShareCurator.sanitize("https://x.com") == "")
        #expect(ShareCurator.sanitize("订单 1234567") == "")
        #expect(ShareCurator.sanitize(String(repeating: "长", count: 41)) == "")
        let qs = ShareCurator.parseQueries(#"{"queries":[{"fact":"g","zh":"死活题 技巧","en":"tsumego"},{"fact":"x","zh":"a@b.c","en":""}]}"#)
        #expect(qs == [.init(fact: "g", zh: "死活题 技巧", en: "tsumego")])
    }

    @Test func picks() {
        let raw = #"{"pick":[{"n":2,"why":"你在看死活题","line":"这个解题思路挺妙","topic":"围棋"},{"n":1,"why":"x","line":"y"}]}"#
        #expect(ShareCurator.parsePicks(raw, count: 3) == [.init(index: 1, why: "你在看死活题", line: "这个解题思路挺妙", topic: "围棋")])
        #expect(ShareCurator.parsePicks(#"{"pick":[{"n":9,"why":"a","line":"b"}]}"#, count: 3).isEmpty)
        #expect(ShareCurator.parsePicks(#"{"pick":[]}"#, count: 3).isEmpty)
        #expect(ShareCurator.parsePicks(#"{"pick":[{"n":1,"why":"","line":"b"}]}"#, count: 3).isEmpty)
    }

    @Test func promptsCarryTheCommunityRules() {
        let q = ShareCurator.queriesPrompt([fact("g", .interest, "用户在学围棋")])
        #expect(q.contains("g：用户在学围棋") && q.contains("绝对不要包含用户的名字"))
        let p = ShareCurator.pickPrompt([ShareCandidate(title: "死活题", url: "u", snippet: "s", source: "wikipedia-zh")],
                                        topics: [fact("g", .interest, "用户在学围棋")], recent: ["围棋：定式"], disliked: ["咖啡：拉花"])
        #expect(p.contains("1. [wikipedia-zh] 死活题") && p.contains("宁缺毋滥") && p.contains("不要“为你精选”"))
        #expect(p.contains("- 围棋：定式") && p.contains("- 咖啡：拉花") && p.contains("不挑政治"))
        #expect(p.contains("不要添加候选里没有的事实、数字"))
    }
}

@Suite struct ShareGateTests {
    func gate(_ m: (inout CompanionConfig) -> Void = { _ in }) -> ShareGate {
        var c = CompanionConfig()
        c.enabled = true
        c.sharesEnabled = true
        m(&c)
        return ShareGate(config: c)
    }

    @Test func needsBothSwitches() {
        #expect(gate { $0.sharesEnabled = false }.evaluate(now: t0, calendar: cal()) == .block("shares off"))
        #expect(gate { $0.enabled = false }.evaluate(now: t0, calendar: cal()) == .block("shares off"))
        #expect(gate().evaluate(now: t0, calendar: cal()) == .allow)   // 16:00 Shanghai
    }

    @Test func gapBackoffWarmupAndBudget() {
        var g = gate()
        g.recordDelivered(at: t0)
        // Starting gap is 1 hour.
        #expect(g.evaluate(now: t0.addingTimeInterval(40 * 60), calendar: cal()) == .block("share gap"))
        #expect(g.evaluate(now: t0.addingTimeInterval(3601), calendar: cal()) == .allow)

        // Clicking in (.opened) counts as interest → shortens the gap dynamically down to 15 min floor and expands budget.
        g.record(.opened, at: t0.addingTimeInterval(10))
        #expect(g.currentGap(now: t0.addingTimeInterval(20)) == 30 * 60)
        g.record(.opened, at: t0.addingTimeInterval(30))
        #expect(g.currentGap(now: t0.addingTimeInterval(40)) == 20 * 60)
        g.record(.liked, at: t0.addingTimeInterval(50))
        #expect(g.currentGap(now: t0.addingTimeInterval(60)) == 15 * 60)
        #expect(g.dailyBudget(now: t0.addingTimeInterval(60), calendar: cal()) == 7)

        // Ignored / disliked never stretch the cooldown or wipe warmth; only explicit paceOffset slows shares down.
        g.record(.ignored, at: t0.addingTimeInterval(70))
        #expect(g.currentGap(now: t0.addingTimeInterval(80)) == 15 * 60)
        g.record(.disliked, at: t0.addingTimeInterval(90))
        #expect(g.currentGap(now: t0.addingTimeInterval(100)) == 15 * 60)
        #expect(g.warmth(now: t0.addingTimeInterval(100)) == 3)

        // Explicit quieter paceOffset stretches gap and reduces daily budget.
        var quiet = gate()
        quiet.paceOffset = 1
        #expect(quiet.currentGap(now: t0) == 3600 * 1.6)
        #expect(quiet.dailyBudget(now: t0, calendar: cal()) == 2)
        quiet.paceOffset = -1
        #expect(quiet.currentGap(now: t0) == 3600 * 0.6)
        #expect(quiet.dailyBudget(now: t0, calendar: cal()) == 6)

        var b = gate { $0.shareGapHours = 0; $0.sharesPerDay = 1 }
        b.recordDelivered(at: t0)
        #expect(b.evaluate(now: t0.addingTimeInterval(60), calendar: cal()) == .block("daily share budget"))
        #expect(gate().evaluate(now: t0.addingTimeInterval(8 * 3600), calendar: cal()) == .allow)  // 00:00: no quiet hours
    }
}

@Suite struct ShareCenterTests {
    @MainActor func make(_ dir: URL, enabled: Bool = true) throws -> ShareCenter {
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var c = store.config
        c.memory.enabled = enabled
        c.watcher.companion.enabled = enabled
        c.watcher.companion.sharesEnabled = enabled
        try store.save(c)
        return ShareCenter(configStore: store, memory: MemoryStore(dir: dir), url: dir.appendingPathComponent("shares.json"))
    }

    func item(_ id: String, created: Date, delivered: Date? = nil, reaction: ShareItem.Reaction? = nil) -> ShareItem {
        ShareItem(id: id, kind: .link, title: "T\(id)", summary: "", url: "https://e.com/\(id)", why: "w", line: "l",
                  topic: "围棋", source: "wikipedia-zh", createdAt: created, expiresAt: created.addingTimeInterval(3 * 86400),
                  deliveredAt: delivered, reaction: reaction)
    }

    func seed(_ dir: URL, _ items: [ShareItem], lastCurate: Date) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        struct F: Codable { var lastCurateAt: Date?; var items: [ShareItem] }
        try enc.encode(F(lastCurateAt: lastCurate, items: items)).write(to: dir.appendingPathComponent("shares.json"))
    }

    @Test @MainActor func deliverSweepReactPersist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        try seed(dir, [item("old", created: now.addingTimeInterval(-3 * 86400), delivered: now.addingTimeInterval(-50 * 3600)),
                       item("q", created: now.addingTimeInterval(-3600)),
                       item("stale", created: now.addingTimeInterval(-4 * 86400))], lastCurate: now)
        var changes = 0
        let c = try make(dir)
        c.onChange = { changes += 1 }
        #expect(c.items.count == 3)
        c.noteActivity(now: now)                       // curated just now → no new curation, but sweep + deliver
        #expect(c.items.first { $0.id == "old" }?.reaction == .ignored)      // unopened for > 48 h
        #expect(c.items.contains { $0.id == "stale" } == false)              // never delivered, expired
        // "old" was delivered 50 h ago; ignoring never increases backoff, and "q" goes out normally.
        #expect(c.items.first { $0.id == "q" }?.isDelivered == true && c.gate.streak == 0)
        #expect(changes > 0)
        c.react("q", .opened)
        c.react("q", .liked)
        c.react("q", .opened)                          // doesn't downgrade a like
        #expect(c.items.first { $0.id == "q" }?.reaction == .liked)
        let again = try make(dir)
        #expect(again.items.first { $0.id == "q" }?.reaction == .liked)
        again.delete("q")
        #expect(try make(dir).items.map(\.id) == ["old"])
    }

    @Test @MainActor func deliversQueuedCardWhenAllowed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        try seed(dir, [item("q", created: now.addingTimeInterval(-60))], lastCurate: now)
        let c = try make(dir)
        c.noteActivity(now: now)
        #expect(c.items[0].isDelivered && c.unread == 1 && c.inbox.count == 1)
        Paths.ensureDirectories()                      // the app does this at launch; feedback.md lives in memory/
        c.react("q", .disliked)
        #expect(c.unread == 0 && c.gate.streak == 0)
        #expect(c.avoid(now: now).facts.isEmpty)                       // seeded item has no fact id
        var withFact = item("f", created: now)
        withFact.factID = "g1"
        try seed(dir, [withFact], lastCurate: now)
        #expect(try make(dir).avoid(now: now).facts == ["g1"])
        #expect(try make(dir).avoid(now: now.addingTimeInterval(4 * 86400)).facts.isEmpty)   // rotation window is 3 days
        let fb = try String(contentsOf: Paths.memoryDir.appendingPathComponent("feedback.md"), encoding: .utf8)
        #expect(fb.contains("不想看的分享：围棋（Tq）"))
    }

    @Test @MainActor func offMeansNothingHappens() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try seed(dir, [item("q", created: Date())], lastCurate: .distantPast)
        let c = try make(dir, enabled: false)
        #expect(!c.enabled)
        c.noteActivity()
        #expect(!c.items[0].isDelivered && c.lastCurateAt == .distantPast)
    }

    @Test func configDefaults() throws {
        let c = try ConfigCodec.decode(Data("{}".utf8)).watcher.companion
        #expect(!c.sharesEnabled && c.sharesPerDay == 4 && c.shareGapHours == 1)
        var cfg = SideRayConfig.default
        cfg.watcher.companion.sharesEnabled = true
        #expect(try ConfigCodec.decode(try ConfigCodec.encode(cfg)).watcher.companion.sharesEnabled)
    }
}
