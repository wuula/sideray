import Foundation

// P8 "少量分享": now and then SideRay leaves one card (article / video) about one of the user's interests in
// a quiet inbox (menu bar dot, no popup). Community lessons applied: every share says *why it's for you*;
// at most a couple a day; unopened or 👎 → fewer; never a standalone feed you have to keep up with
// (cards expire, and "聊聊" pulls one into the conversation). Links are fetched and verified by code —
// the model only picks among real search results and writes the one-liner.

struct ShareItem: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case link, video, image }
    enum Reaction: String, Codable, Sendable { case opened, liked, disliked, ignored }

    var id: String
    var kind: Kind
    var title: String
    var summary: String
    var url: String
    var embedURL: String?
    var imageURL: String?
    /// "因为……" — the reason this is for this user (shown on the card).
    var why: String
    /// What a friend would say when handing it over.
    var line: String
    var topic: String
    var source: String
    /// The memory fact this share was about (for rotation).
    var factID: String?
    var createdAt: Date
    var expiresAt: Date
    var deliveredAt: Date?
    var reaction: Reaction?

    var isDelivered: Bool { deliveredAt != nil }
    var isUnread: Bool { deliveredAt != nil && reaction == nil }
}

struct ShareCandidate: Equatable, Sendable {
    var title: String
    var url: String
    var snippet: String
    var source: String
    /// Which memory fact's query found it.
    var fact = ""
}

struct LinkPreview: Equatable, Sendable {
    var title: String
    var summary: String
    var url: String
    var imageURL: String?
    var embedURL: String?
    var kind: ShareItem.Kind { embedURL == nil ? .link : .video }
}

// MARK: - Sources (keyless public APIs)

enum ShareSources {
    /// Generic client name (no personal details in requests to outside services).
    static let userAgent = "SideRay/1.0 (macOS desktop companion)"

    static func get(_ url: URL, maxBytes: Int = 1_000_000) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(L10n.current.acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw LLMError.stream("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1) \(url.host ?? "")")
        }
        return data.prefix(maxBytes)
    }

    /// Wikimedia search sometimes answers "too busy" (cirrussearch-too-busy-error) or 429/503: retry a few times.
    static func getSearch(_ url: URL, attempts: Int = 3) async throws -> Data {
        var last: Error = LLMError.stream("search failed")
        for i in 0..<attempts {
            if i > 0 { try await Task.sleep(for: .milliseconds(800 * (1 << i))) }
            do {
                let data = try await get(url)
                if isBusy(data) { last = LLMError.stream("search busy"); continue }
                return data
            } catch {
                last = error
                if let s = (error as? LLMError).map(String.init(describing:)), !(s.contains("429") || s.contains("503")) { throw error }
            }
        }
        throw last
    }

    static func isBusy(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = (obj["error"] as? [String: Any])?["code"] as? String else { return false }
        return code.contains("busy") || code == "maxlag" || code == "ratelimited"
    }

    private static func query(_ base: String, _ items: [String: String]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c.url!
    }

    static func wikipediaSearchURL(_ q: String, lang: String) -> URL {
        query("https://\(lang).wikipedia.org/w/api.php",
              ["action": "query", "list": "search", "srsearch": q, "srlimit": "6", "format": "json", "utf8": "1"])
    }

    static func parseWikipediaSearch(_ data: Data, lang: String) -> [ShareCandidate] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = (obj["query"] as? [String: Any])?["search"] as? [[String: Any]] else { return [] }
        return hits.compactMap { h in
            guard let title = h["title"] as? String else { return nil }
            let path = title.replacingOccurrences(of: " ", with: "_")
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            return ShareCandidate(title: title, url: "https://\(lang).wikipedia.org/wiki/\(path)",
                                  snippet: stripTags(h["snippet"] as? String ?? ""), source: "wikipedia-\(lang)")
        }
    }

    static func hackerNewsURL(_ q: String, since: Date) -> URL {
        query("https://hn.algolia.com/api/v1/search",
              ["query": q, "tags": "story", "hitsPerPage": "8",
               "numericFilters": "created_at_i>\(Int(since.timeIntervalSince1970)),points>30"])
    }

    static func parseHackerNews(_ data: Data) -> [ShareCandidate] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = obj["hits"] as? [[String: Any]] else { return [] }
        return hits.compactMap { h in
            guard let title = h["title"] as? String, let id = h["objectID"] as? String else { return nil }
            let url = (h["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "https://news.ycombinator.com/item?id=\(id)"
            let points = h["points"] as? Int ?? 0
            return ShareCandidate(title: title, url: url, snippet: "Hacker News \(points) points", source: "hackernews")
        }
    }

    static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    /// All candidates for the queries (failures just contribute nothing).
    enum Feed: Sendable { case wikipedia(String), hackerNews }

    /// All candidates for the queries (failures just contribute nothing).
    static func candidates(for queries: [ShareCurator.Query], now: Date = Date()) async -> [ShareCandidate] {
        var requests: [(URL, Feed, String)] = []
        for q in queries {
            if !q.zh.isEmpty { requests.append((wikipediaSearchURL(q.zh, lang: "zh"), .wikipedia("zh"), q.fact)) }
            if !q.en.isEmpty {
                requests.append((wikipediaSearchURL(q.en, lang: "en"), .wikipedia("en"), q.fact))
                requests.append((hackerNewsURL(q.en, since: now.addingTimeInterval(-60 * 86400)), .hackerNews, q.fact))
            }
        }
        var out: [ShareCandidate] = []
        await withTaskGroup(of: [ShareCandidate].self) { group in
            for (url, feed, fact) in requests {
                group.addTask {
                    guard let data = try? await getSearch(url) else { return [] }
                    let found: [ShareCandidate]
                    switch feed {
                    case .wikipedia(let lang): found = parseWikipediaSearch(data, lang: lang)
                    case .hackerNews: found = parseHackerNews(data)
                    }
                    return found.map { var c = $0; c.fact = fact; return c }
                }
            }
            for await c in group { out += c }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.url).inserted }
    }
}

// MARK: - Link preview / verification

enum LinkPreviewer {
    static func youtubeID(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if host == "youtu.be" { return url.pathComponents.dropFirst().first }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        if url.path == "/watch" {
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
        }
        let parts = url.pathComponents
        if parts.count >= 3, ["embed", "shorts", "live"].contains(parts[1]) { return parts[2] }
        return nil
    }

    static func bilibiliBVID(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), host == "bilibili.com" || host.hasSuffix(".bilibili.com") else { return nil }
        return url.pathComponents.first { $0.hasPrefix("BV") && $0.count >= 10 }
    }

    /// Player URL for inline playback in the card (nil = not a supported video page).
    static func embedURL(_ url: URL) -> URL? {
        if let id = youtubeID(url), id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
            return URL(string: "https://www.youtube.com/embed/\(id)")
        }
        if let bv = bilibiliBVID(url) { return URL(string: "https://player.bilibili.com/player.html?bvid=\(bv)&autoplay=0") }
        return nil
    }

    static func parseWikipediaSummary(_ data: Data) -> LinkPreview? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["type"] as? String != "disambiguation",
              let title = obj["title"] as? String,
              let page = ((obj["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String else { return nil }
        let image = (obj["thumbnail"] as? [String: Any])?["source"] as? String
        // displaytitle follows Accept-Language (zh-CN → simplified); /zh-cn/ opens the simplified page.
        let shown = ShareSources.stripTags(obj["displaytitle"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let url = page.replacingOccurrences(of: "://zh.wikipedia.org/wiki/", with: "://zh.wikipedia.org/zh-cn/")
        return LinkPreview(title: shown.isEmpty ? title : shown, summary: String((obj["extract"] as? String ?? "").prefix(300)),
                           url: url, imageURL: image)
    }

    /// og:title / og:description / og:image (falls back to <title>). Pure; `base` resolves relative images.
    static func parseOpenGraph(_ html: String, base: URL) -> (title: String?, description: String?, image: String?) {
        func meta(_ key: String) -> String? {
            for pattern in [
                "<meta[^>]+(?:property|name)=[\"']\(key)[\"'][^>]*content=[\"']([^\"']*)[\"']",
                "<meta[^>]+content=[\"']([^\"']*)[\"'][^>]*(?:property|name)=[\"']\(key)[\"']",
            ] {
                if let r = html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                    let tag = String(html[r])
                    if let c = tag.range(of: "content=[\"']([^\"']*)[\"']", options: .regularExpression) {
                        let v = String(tag[c].dropFirst(9).dropLast())
                        return ShareSources.stripTags(v).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            }
            return nil
        }
        var title = meta("og:title")
        if title == nil, let r = html.range(of: "<title[^>]*>([^<]*)</title>", options: [.regularExpression, .caseInsensitive]) {
            title = ShareSources.stripTags(String(html[r])).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let image = (meta("og:image") ?? meta("twitter:image")).flatMap { URL(string: $0, relativeTo: base)?.absoluteString }
        return (title.flatMap { $0.isEmpty ? nil : $0 }, meta("og:description") ?? meta("description"), image)
    }

    /// Fetch and verify: nil when the page doesn't load (dead or invented links never reach the user).
    static func preview(_ c: ShareCandidate) async -> LinkPreview? {
        guard let url = URL(string: c.url), url.scheme == "https" || url.scheme == "http" else { return nil }
        if c.source.hasPrefix("wikipedia-"), let lang = c.source.split(separator: "-").last,
           let rawTitle = url.pathComponents.last,
           let encoded = rawTitle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))),
           let api = URL(string: "https://\(lang).wikipedia.org/api/rest_v1/page/summary/\(encoded)") {
            return (try? await ShareSources.get(api)).flatMap(parseWikipediaSummary)
        }
        let embed = embedURL(url)
        if let id = youtubeID(url),
           let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let api = URL(string: "https://www.youtube.com/oembed?format=json&url=https://www.youtube.com/watch?v=\(encoded)") {
            guard let obj = (try? await ShareSources.get(api)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                  let title = obj["title"] as? String else { return nil }
            return LinkPreview(title: title, summary: obj["author_name"] as? String ?? "", url: c.url,
                               imageURL: obj["thumbnail_url"] as? String, embedURL: embed?.absoluteString)
        }
        if let bv = bilibiliBVID(url),
           let encoded = bv.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let api = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(encoded)") {
            guard let obj = (try? await ShareSources.get(api)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                  obj["code"] as? Int == 0, let d = obj["data"] as? [String: Any], let title = d["title"] as? String else { return nil }
            return LinkPreview(title: title, summary: String((d["desc"] as? String ?? "").prefix(300)), url: c.url,
                               imageURL: (d["pic"] as? String).map { $0.replacingOccurrences(of: "http://", with: "https://") },
                               embedURL: embed?.absoluteString)
        }
        guard let data = try? await ShareSources.get(url, maxBytes: 600_000) else { return nil }
        let html = String(decoding: data, as: UTF8.self)
        let og = parseOpenGraph(html, base: url)
        return LinkPreview(title: og.title ?? c.title, summary: String((og.description ?? "").prefix(300)), url: c.url,
                           imageURL: og.image, embedURL: embed?.absoluteString)
    }
}

// MARK: - Curation (model picks, code verifies)

enum ShareCurator {
    struct Query: Equatable, Sendable {
        var fact: String
        var zh: String
        var en: String
    }

    struct Pick: Equatable, Sendable {
        var index: Int
        var why: String
        var line: String
        var topic: String
    }

    /// Facts that can seed a share: interests first, then ongoing life / plans. Topics shared or disliked
    /// recently are skipped, so it rotates instead of hammering one interest.
    static func topics(_ facts: [MemoryFact], avoid: [String], avoidFacts: Set<String> = [], limit: Int = 2,
                       shuffle: ([MemoryFact]) -> [MemoryFact] = { $0.shuffled() }) -> [MemoryFact] {
        let fresh = facts.filter { f in
            !avoidFacts.contains(f.id) && !avoid.contains { MemoryLogic.similarity($0, f.text) >= 0.3 || f.text.contains($0) }
        }
        let interests = shuffle(fresh.filter { $0.kind == .interest })
        let others = shuffle(fresh.filter { $0.kind == .life || $0.kind == .plan })
        return Array((interests + others).prefix(limit))
    }

    /// Search queries leave the machine → short generic keywords only, never personal details.
    static func sanitize(_ q: String) -> String {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 40, !t.contains("@"), !t.lowercased().contains("http"),
              t.range(of: "[0-9]{6,}", options: .regularExpression) == nil else { return "" }
        return t
    }

    static func queriesPrompt(_ topics: [MemoryFact]) -> String {
        if L10n.isEnglish {
            return """
            SideRay wants to share a good article or video related to the user's interests. Below are topics picked from memory.
            Write a search query for each topic to search English Wikipedia and Hacker News:
            - en: 1–4 English keywords; leave zh as ""
            - Aim one step deeper and more interesting than the bare topic (a concrete concept, history, technique, or recent development)
            - Generic keywords only — NEVER include the user's name, company, project name, location, dates, or personal details

            \(topics.map { "\($0.id): \($0.text)" }.joined(separator: "\n"))

            Output JSON only: {"queries": [{"fact": "id", "zh": "", "en": "..."}]}
            """
        }
        return """
        SideRay 想给用户分享一篇和他兴趣有关的好文章或好视频。下面是从记忆里挑出的话题。
        为每个话题写一组搜索词，会拿去搜维基百科和 Hacker News：
        - zh：中文关键词，2–8 个字；en：英文关键词，1–4 个词（技术话题尤其要写）
        - 搜索词往话题里“更进一步、有意思”的方向写（某个具体概念、历史、技巧、新进展），不要只写话题本身
        - 只写通用关键词，绝对不要包含用户的名字、公司、项目名、地点、日期等个人信息

        \(topics.map { "\($0.id)：\($0.text)" }.joined(separator: "\n"))

        只输出 JSON：{"queries": [{"fact": "id", "zh": "…", "en": "…"}]}
        """
    }

    static func parseQueries(_ raw: String) -> [Query] {
        guard let s = raw.firstIndex(of: "{"), let e = raw.lastIndex(of: "}"), s < e,
              let obj = JSON.dict(String(raw[s...e])) else { return [] }
        return (obj["queries"] as? [[String: Any]] ?? []).compactMap { d in
            let q = Query(fact: d["fact"] as? String ?? "", zh: sanitize(d["zh"] as? String ?? ""), en: sanitize(d["en"] as? String ?? ""))
            return q.zh.isEmpty && q.en.isEmpty ? nil : q
        }
    }

    static func pickPrompt(_ candidates: [ShareCandidate], topics: [MemoryFact], recent: [String], disliked: [String]) -> String {
        let list = candidates.enumerated().map { "\($0.offset + 1). [\($0.element.source)] \($0.element.title) — \($0.element.snippet.prefix(120))" }
        if L10n.isEnglish {
            return """
            You are SideRay, the user's friend. Below are search candidates tied to their interests — pick at most one worth sharing (or none).
            User's interests:
            \(topics.map { "- \($0.text)" }.joined(separator: "\n"))
            \(recent.isEmpty ? "" : "Recently shared (don't repeat):\n" + recent.map { "- \($0)" }.joined(separator: "\n"))
            \(disliked.isEmpty ? "" : "Disliked topics:\n" + disliked.map { "- \($0)" }.joined(separator: "\n"))

            Criteria:
            - Specifically tied to their interest and likely new to them: skip broad overview entries or basic intros
            - Genuinely interesting or rewarding; prefer picking nothing over a mediocre match
            - Skip politics, controversy, disasters, medical/health advice, or adult content
            - `why` and `line` may only use facts stated in the candidate title/snippet — never invent extra details or numbers

            Style:
            - why: one short sentence (under 20 words) naming their specific interest, e.g. "Since you've been practicing Go endgames, this breaks down a pro approach"
            - line: one casual friend-like sentence (under 25 words); no "Curated for you" / "Recommended for you" phrasing, no exclamation-mark spam
            - topic: 1–3 words

            [Candidates]
            \(list.joined(separator: "\n"))

            Output JSON only: {"pick": [{"n": candidate_number, "why": "...", "line": "...", "topic": "..."}]} (or {"pick": []}; max 1)
            """
        }
        return """
        你是 SideRay，用户的朋友。下面是按用户兴趣搜到的候选内容，挑出最值得发给他的一条（也可以一条都不挑）。
        用户的兴趣：
        \(topics.map { "- \($0.text)" }.joined(separator: "\n"))
        \(recent.isEmpty ? "" : "最近已经分享过（别重复）：\n" + recent.map { "- \($0)" }.joined(separator: "\n"))
        \(disliked.isEmpty ? "" : "用户说过不感兴趣的：\n" + disliked.map { "- \($0)" }.joined(separator: "\n"))

        挑选标准：
        - 和用户的兴趣具体相关，而且他多半还没看过：不要话题的总条目或太入门的东西（例如他在学围棋，就不要“围棋”这个条目本身）
        - 看了有收获或者有意思；宁缺毋滥，没有合适的就不挑
        - 不挑政治、争议、灾难、疾病医疗、成人内容
        - why 和 line 只能用候选标题和摘要里写着的信息，不要添加候选里没有的事实、数字和细节

        写法：
        - why：一句话说明为什么发给他，要点出他的具体兴趣，不超过 30 字，例如“你最近在看死活题，这个是职业棋手的解题思路”
        - line：递给他时随口说的一句话，像朋友发消息，不超过 40 字；不要“为你精选”“推荐给你”这类话术，不要感叹号堆叠
        - topic：2–6 个字

        [候选]
        \(list.joined(separator: "\n"))

        只输出 JSON：{"pick": [{"n": 候选编号, "why": "…", "line": "…", "topic": "…"}]}（不挑就输出 {"pick": []}；最多 1 条）
        """
    }

    static func parsePicks(_ raw: String, count: Int) -> [Pick] {
        guard let s = raw.firstIndex(of: "{"), let e = raw.lastIndex(of: "}"), s < e,
              let obj = JSON.dict(String(raw[s...e])) else { return [] }
        return (obj["pick"] as? [[String: Any]] ?? []).prefix(1).compactMap { d in
            guard let n = d["n"] as? Int, (1...count).contains(n),
                  let why = d["why"] as? String, !why.isEmpty, let line = d["line"] as? String, !line.isEmpty else { return nil }
            return Pick(index: n - 1, why: String(why.prefix(120)), line: String(line.prefix(160)),
                        topic: (d["topic"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? L10n.s("分享", "share"))
        }
    }

    static func ask(_ prompt: String, config: SideRayConfig) async throws -> String {
        // Use the watcher role (thinking turned off) so background curation finishes in ~2s instead of ~25s.
        let r = try ProviderFactory.resolve(.watcher, config: config)
        let req = LLMRequest(model: r.model, system: L10n.s("你只输出 JSON。", "Output JSON only."), messages: [.user(prompt)],
                             maxTokens: 2048, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
        var text = ""
        for try await ev in r.provider.stream(req) { if case .textDelta(let t) = ev { text += t } }
        return text
    }

    struct Trace: Sendable {
        var topics: [String] = []
        var queries: [Query] = []
        var candidates = 0
        var pick: String?
        var note = ""
    }

    /// The whole pipeline → at most one verified item (nil = nothing worth sharing this time).
    static func curate(facts: [MemoryFact], recent: [String], disliked: [String], avoidFacts: Set<String> = [],
                       config: SideRayConfig, now: Date = Date()) async throws -> (ShareItem?, Trace) {
        var trace = Trace()
        let topics = topics(facts, avoid: disliked, avoidFacts: avoidFacts)
        trace.topics = topics.map(\.text)
        guard !topics.isEmpty else { trace.note = "no topics"; return (nil, trace) }
        let queries = parseQueries(try await ask(queriesPrompt(topics), config: config))
        trace.queries = queries
        guard !queries.isEmpty else { trace.note = "no queries"; return (nil, trace) }
        let cands = Array(await ShareSources.candidates(for: queries, now: now).prefix(30))
        trace.candidates = cands.count
        guard !cands.isEmpty else { trace.note = "no candidates"; return (nil, trace) }
        guard let pick = parsePicks(try await ask(pickPrompt(cands, topics: topics, recent: recent, disliked: disliked), config: config),
                                    count: cands.count).first else { trace.note = "model picked nothing"; return (nil, trace) }
        let c = cands[pick.index]
        trace.pick = c.title
        guard let p = await LinkPreviewer.preview(c) else { trace.note = "link failed verification"; return (nil, trace) }
        let item = ShareItem(id: String(UUID().uuidString.prefix(8)).lowercased(), kind: p.kind, title: p.title,
                             summary: p.summary.isEmpty ? c.snippet : p.summary, url: p.url, embedURL: p.embedURL,
                             imageURL: p.imageURL, why: pick.why, line: pick.line, topic: pick.topic, source: c.source,
                             factID: c.fact.isEmpty ? nil : c.fact, createdAt: now, expiresAt: now.addingTimeInterval(3 * 86400))
        return (item, trace)
    }
}

// MARK: - Delivery rules

/// When a prepared card may be shared. Never auto-backs off on unopened/disliked cards:
/// frequency only slows down when the user explicitly asks to speak less (`paceOffset > 0`).
/// Clicking in (`.opened`) or liking (`.liked`) still warms the pace up.
struct ShareGate {
    var config: CompanionConfig
    /// Explicit user pace preference (-2 = much more active … +2 = much quieter).
    var paceOffset = 0
    private(set) var deliveredAt: [Date] = []
    private(set) var engagedAt: [Date] = []
    private(set) var streak = 0

    static let warmWindow: TimeInterval = 6 * 3600
    static let maxWarmth = 4
    static let gapFloorSeconds: TimeInterval = 15 * 60
    static let budgetPerEngagement = 1
    static let budgetCeiling = 3

    init(config: CompanionConfig) { self.config = config }

    /// Recent clicks / likes (0…maxWarmth).
    func warmth(now: Date = Date()) -> Int {
        min(Self.maxWarmth, engagedAt.filter { (0..<Self.warmWindow).contains(now.timeIntervalSince($0)) }.count)
    }

    var currentGap: TimeInterval { currentGap(now: Date()) }

    func currentGap(now: Date) -> TimeInterval {
        let base = config.shareGapHours * 3600
        guard base > 0 else { return 0 }
        let warm = base / Double(1 + warmth(now: now))
        var gap = min(base, max(Self.gapFloorSeconds, warm))
        if paceOffset < 0 {
            let floor = min(base, Self.gapFloorSeconds)
            gap = max(floor, gap * pow(0.6, Double(-paceOffset)))
        } else if paceOffset > 0 {
            gap = gap * pow(1.6, Double(paceOffset))
        }
        return gap
    }

    func dailyBudget(now: Date = Date(), calendar: Calendar = .current) -> Int {
        let base = max(1, config.sharesPerDay)
        let engagedToday = engagedAt.filter { calendar.isDate($0, inSameDayAs: now) }.count
        if paceOffset > 0 {
            let reduced = max(1, base / (1 + paceOffset))
            return min(base, reduced + engagedToday * Self.budgetPerEngagement)
        }
        let bonus = max(0, -paceOffset) * max(1, base / 2)
        let ceiling = Self.budgetCeiling + max(0, -paceOffset)
        return min(base * ceiling, base + bonus + engagedToday * Self.budgetPerEngagement)
    }

    func evaluate(now: Date = Date(), calendar: Calendar = .current) -> InterruptGate.Verdict {
        if !(config.enabled && config.sharesEnabled) { return .block("shares off") }
        if let last = deliveredAt.last, now.timeIntervalSince(last) < currentGap(now: now) { return .block("share gap") }
        if deliveredAt.filter({ calendar.isDate($0, inSameDayAs: now) }).count >= dailyBudget(now: now, calendar: calendar) {
            return .block("daily share budget")
        }
        return .allow
    }

    mutating func recordDelivered(at now: Date) {
        deliveredAt.append(now)
        deliveredAt.removeAll { now.timeIntervalSince($0) > 2 * 86400 }
    }

    mutating func record(_ r: ShareItem.Reaction, at now: Date = Date()) {
        switch r {
        case .opened, .liked:
            streak = 0
            engagedAt.append(now)
            engagedAt.removeAll { now.timeIntervalSince($0) > 2 * 86400 }
        case .ignored, .disliked:
            // Never stretch the share cooldown implicitly; disliked items are still filtered from future topics.
            break
        }
    }

    mutating func restore(_ items: [ShareItem]) {
        // Chat pictures live in the inbox too, but they aren't shares (no budget, no backoff).
        for i in items.filter({ $0.deliveredAt != nil && $0.kind != .image }).sorted(by: { $0.deliveredAt! < $1.deliveredAt! }) {
            let t = i.deliveredAt!
            recordDelivered(at: t)
            if let r = i.reaction { record(r, at: t) }
        }
    }
}

// MARK: - Inbox

@MainActor
final class ShareCenter: ObservableObject {
    @Published private(set) var items: [ShareItem] = []
    private(set) var gate: ShareGate
    private(set) var lastCurateAt: Date?
    var onChange: () -> Void = {}
    var isPaused: () -> Bool = { false }
    /// A card just landed in the inbox (→ the chat thread shows it too).
    var onDelivered: (ShareItem) -> Void = { _ in }

    private let configStore: ConfigStore
    private let memory: MemoryStore
    private let url: URL
    private var curating = false

    static let curateInterval: TimeInterval = 6 * 3600
    static let unopenedAfter: TimeInterval = 48 * 3600
    static let keepInbox: TimeInterval = 14 * 86400

    private struct File: Codable {
        var lastCurateAt: Date?
        var items: [ShareItem]
    }

    init(configStore: ConfigStore, memory: MemoryStore, url: URL = Paths.home.appendingPathComponent("shares.json")) {
        self.configStore = configStore
        self.memory = memory
        self.url = url
        gate = ShareGate(config: configStore.config.watcher.companion)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url), let f = try? dec.decode(File.self, from: data) {
            items = f.items
            lastCurateAt = f.lastCurateAt
        }
        gate.restore(items)
    }

    var inbox: [ShareItem] { items.filter(\.isDelivered).sorted { $0.deliveredAt! > $1.deliveredAt! } }
    var unread: Int { items.filter(\.isUnread).count }
    var queued: [ShareItem] { items.filter { !$0.isDelivered } }
    var enabled: Bool {
        let c = configStore.config
        return c.watcher.companion.enabled && c.watcher.companion.sharesEnabled && c.memory.enabled
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(File(lastCurateAt: lastCurateAt, items: items)) { try? data.write(to: url, options: .atomic) }
        onChange()
    }

    var paceOffset: Int {
        get { gate.paceOffset }
        set { gate.paceOffset = newValue }
    }

    /// Dynamic curation interval: tracks the adaptive share gap so active engagement never starves the queue.
    func curateInterval(now: Date = Date()) -> TimeInterval {
        let g = gate.currentGap(now: now)
        guard g > 0 else { return 10 * 60 }
        return min(2 * 3600, max(10 * 60, g * 0.75))
    }

    /// Called on user activity (events, no polling): tidy up, deliver if it's a good moment, prepare more if low.
    func noteActivity(now: Date = Date()) {
        gate.config = configStore.config.watcher.companion
        sweep(now: now)
        guard enabled, !isPaused() else { return }
        deliverIfDue(now: now)
        if !curating, queued.count < 2, now.timeIntervalSince(lastCurateAt ?? .distantPast) >= curateInterval(now: now) {
            Task { await self.curate(now: now) }
        }
    }

    func sweep(now: Date = Date()) {
        var changed = false
        for i in items.indices where items[i].isUnread && now.timeIntervalSince(items[i].deliveredAt!) > Self.unopenedAfter {
            items[i].reaction = .ignored
            gate.record(.ignored)
            Metrics.log("share_reaction", ["reaction": "ignored", "topic": items[i].topic])
            changed = true
        }
        let before = items.count
        let drop: (ShareItem) -> Bool = { ($0.deliveredAt == nil && $0.expiresAt < now)
            || ($0.deliveredAt.map { now.timeIntervalSince($0) > Self.keepInbox } ?? false) }
        for i in items where (drop(i) && i.kind == .image) {
            if let u = i.imageURL.flatMap(URL.init(string:)), u.isFileURL { try? FileManager.default.removeItem(at: u) }
        }
        items.removeAll(where: drop)
        if changed || items.count != before { save() }
    }

    func deliverIfDue(now: Date = Date()) {
        guard let i = items.firstIndex(where: { !$0.isDelivered }), gate.evaluate(now: now) == .allow else { return }
        items[i].deliveredAt = now
        gate.recordDelivered(at: now)
        Metrics.log("share_delivered", ["topic": items[i].topic, "kind": items[i].kind.rawValue, "source": items[i].source])
        save()
        onDelivered(items[i])
    }

    /// What to avoid: items shared in the last 7 days (don't repeat), facts used in the last 3 days (rotate
    /// interests), anything disliked in the last 30 days.
    func avoid(now: Date) -> (recent: [String], disliked: [String], facts: Set<String>) {
        let recent = items.filter { now.timeIntervalSince($0.createdAt) < 7 * 86400 }.map { "\($0.topic)：\($0.title)" }
        let disliked = items.filter { $0.reaction == .disliked && now.timeIntervalSince($0.createdAt) < 30 * 86400 }
        let usedFacts = items.filter { now.timeIntervalSince($0.createdAt) < 3 * 86400 }.compactMap(\.factID)
        return (recent, disliked.map { "\($0.topic)：\($0.title)" }, Set(usedFacts + disliked.compactMap(\.factID)))
    }

    @discardableResult
    func curate(now: Date = Date()) async -> ShareCurator.Trace {
        guard !curating else { return .init(note: "busy") }
        curating = true
        defer { curating = false }
        lastCurateAt = now
        save()
        let a = avoid(now: now)
        do {
            let (item, trace) = try await ShareCurator.curate(facts: memory.facts, recent: a.recent, disliked: a.disliked,
                                                              avoidFacts: a.facts, config: configStore.config, now: now)
            Metrics.log("share_curate", ["topics": trace.topics.count, "candidates": trace.candidates,
                                         "picked": item != nil, "note": trace.note])
            if let item {
                items.append(item)
                save()
                deliverIfDue(now: Date())
            }
            return trace
        } catch {
            Metrics.log("share_error", ["error": String(describing: error).prefix(200).description])
            return .init(note: "error: \(error)")
        }
    }

    func react(_ id: String, _ r: ShareItem.Reaction) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        // A like/dislike after opening replaces "opened"; nothing downgrades a like/dislike.
        if let old = items[i].reaction, old == .liked || old == .disliked { return }
        items[i].reaction = r
        gate.record(r)
        Metrics.log("share_reaction", ["reaction": r.rawValue, "topic": items[i].topic])
        if r == .disliked {
            FeedbackMemory.append(L10n.s("不想看的分享：\(items[i].topic)（\(items[i].title)）",
                                         "Disliked share: \(items[i].topic) (\(items[i].title))"))
        }
        save()
    }

    func delete(_ id: String) {
        if let i = items.first(where: { $0.id == id }), i.kind == .image,
           let u = i.imageURL.flatMap(URL.init(string:)), u.isFileURL { try? FileManager.default.removeItem(at: u) }
        items.removeAll { $0.id == id }
        save()
    }

    /// A picture sent with small talk: kept in the inbox so it can be found again (already seen → read).
    func addChatImage(line: String, image: ChatImage, now: Date = Date()) {
        let title = image.kind == .generate ? L10n.s("画给你的：\(image.query)", "Drawn for you: \(image.query)") : image.query
        items.append(ShareItem(id: image.file.deletingPathExtension().lastPathComponent, kind: .image,
                               title: title,
                               summary: image.credit, url: image.pageURL ?? image.file.absoluteString, embedURL: nil,
                               imageURL: image.file.absoluteString,
                               why: L10n.s("闲聊时发给你的图", "Picture from small talk"),
                               line: line, topic: L10n.s("闲聊配图", "chat image"),
                               source: image.kind == .generate ? "ai" : "commons", factID: nil, createdAt: now,
                               expiresAt: now.addingTimeInterval(Self.keepInbox), deliveredAt: now, reaction: .opened))
        save()
    }
}
