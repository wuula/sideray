import Foundation

// Long-term memory about the user (P7). Facts are distilled from conversations and (optionally) from
// yesterday's window titles, stored locally in memory/facts.json, and *retrieved* per prompt (a few
// relevant lines) instead of being pasted in whole. Users can see and delete everything (Settings → 记忆).

struct MemoryFact: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case life, plan, person, interest, preference, mood

        var label: String {
            switch self {
            case .life: L10n.s("近况", "Life & Work")
            case .plan: L10n.s("计划", "Plans")
            case .person: L10n.s("身边的人", "People")
            case .interest: L10n.s("兴趣", "Interests")
            case .preference: L10n.s("偏好", "Preferences")
            case .mood: L10n.s("心情", "Mood")
            }
        }

        /// Lifetime when the model gives no date (nil = until deleted / replaced).
        var defaultLifetime: TimeInterval? {
            switch self {
            case .plan: 30 * 86400
            case .mood: 3 * 86400
            default: nil
            }
        }
    }

    enum Source: String, Codable, Sendable {
        case chat, browsing, manual
        var label: String {
            switch self {
            case .chat: L10n.s("聊天", "Chat")
            case .browsing: L10n.s("浏览记录", "Browsing")
            case .manual: L10n.s("手动添加", "Manual")
            }
        }
    }

    var id: String
    var kind: Kind
    var text: String
    var source: Source
    var createdAt: Date
    var updatedAt: Date
    var expiresAt: Date?
}

/// What one extraction run wants to change.
struct MemoryOps: Equatable, Sendable {
    struct Add: Equatable, Sendable {
        var kind: MemoryFact.Kind
        var text: String
        var until: Date?
    }
    struct Update: Equatable, Sendable {
        var id: String
        var text: String
        var until: Date?
    }
    var add: [Add] = []
    var update: [Update] = []
    var remove: [String] = []
    /// What the user said they mean to get done today (conversations only) — becomes today's goal if none is set,
    /// so the morning question isn't the only way to have one. Not a memory: never stored in facts.
    var todayGoal: String? = nil

    var isEmpty: Bool { add.isEmpty && update.isEmpty && remove.isEmpty }
    var summary: String { "+\(add.count) ~\(update.count) -\(remove.count)" }
}

/// Pure logic (time and ids injected) → unit-tested.
enum MemoryLogic {
    static let maxAddsPerRun = 5
    static let maxTextLength = 80
    /// Two facts this similar are the same fact (the newer wording wins).
    static let duplicateSimilarity = 0.6
    /// Bigrams every fact shares ("用户最近…") — useless for matching.
    static let stopTokens: Set<String> = [
        "用户", "最近", "正在", "一个", "这个", "喜欢", "经常", "自己", "他的", "她的",
        "the", "and", "user", "recently", "likes", "about", "with", "that", "this", "from", "have", "been", "for", "are",
    ]

    /// Matching units: CJK character bigrams (single char for 1-char runs) + lowercased latin/digit words.
    static func tokens(_ s: String) -> Set<String> {
        var out = Set<String>()
        var cjk: [Character] = []
        var word = ""
        func flushCJK() {
            if cjk.count == 1 { out.insert(String(cjk[0])) }
            if cjk.count >= 2 { for i in 0..<(cjk.count - 1) { out.insert(String(cjk[i...i + 1])) } }
            cjk.removeAll()
        }
        func flushWord() {
            if word.count >= 2 { out.insert(word.lowercased()) }
            word = ""
        }
        for ch in s {
            if isCJK(ch) { flushWord(); cjk.append(ch) }
            else if ch.isLetter || ch.isNumber { flushCJK(); word.append(ch) }
            else { flushCJK(); flushWord() }
        }
        flushCJK(); flushWord()
        return out.subtracting(stopTokens)
    }

    static func isCJK(_ ch: Character) -> Bool {
        guard let v = ch.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x3040...0x30FF).contains(v)
    }

    /// Jaccard similarity of the token sets.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = tokens(a), y = tokens(b)
        guard !x.isEmpty || !y.isEmpty else { return a == b ? 1 : 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    static func clean(_ s: String) -> String {
        String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTextLength))
    }

    static func apply(_ ops: MemoryOps, to facts: [MemoryFact], source: MemoryFact.Source, now: Date = Date(),
                      maxFacts: Int = 300, newID: () -> String = { String(UUID().uuidString.prefix(8)).lowercased() }) -> [MemoryFact] {
        var out = facts.filter { !ops.remove.contains($0.id) }
        for u in ops.update {
            let text = clean(u.text)
            guard !text.isEmpty, let i = out.firstIndex(where: { $0.id == u.id }) else { continue }
            out[i].text = text
            out[i].updatedAt = now
            out[i].source = source
            if let until = u.until { out[i].expiresAt = until }
        }
        for a in ops.add.prefix(maxAddsPerRun) {
            let text = clean(a.text)
            guard !text.isEmpty else { continue }
            let expires = a.until ?? a.kind.defaultLifetime.map { now.addingTimeInterval($0) }
            if let i = out.firstIndex(where: { similarity($0.text, text) >= duplicateSimilarity }) {
                out[i].text = text
                out[i].kind = a.kind
                out[i].source = source
                out[i].updatedAt = now
                out[i].expiresAt = expires
                continue
            }
            out.append(MemoryFact(id: newID(), kind: a.kind, text: text, source: source,
                                  createdAt: now, updatedAt: now, expiresAt: expires))
        }
        return pruned(out, now: now, maxFacts: maxFacts)
    }

    /// Drop expired facts; beyond `maxFacts`, keep the most recently updated (original order otherwise).
    static func pruned(_ facts: [MemoryFact], now: Date = Date(), maxFacts: Int = 300) -> [MemoryFact] {
        let alive = facts.filter { ($0.expiresAt ?? .distantFuture) > now }
        guard alive.count > maxFacts else { return alive }
        let keep = Set(alive.sorted { $0.updatedAt > $1.updatedAt }.prefix(max(0, maxFacts)).map(\.id))
        return alive.filter { keep.contains($0.id) }
    }

    /// The `limit` facts most worth putting in front of the model for this query: word overlap first,
    /// then soon-due plans and fresh news, then recency.
    static func relevant(_ facts: [MemoryFact], query: String, now: Date = Date(), limit: Int = 8) -> [MemoryFact] {
        let q = tokens(query)
        func score(_ f: MemoryFact) -> Double {
            let t = tokens(f.text)
            var s = t.isEmpty ? 0 : 2 * Double(t.intersection(q).count) / Double(t.count)
            if f.kind == .plan, let e = f.expiresAt, e.timeIntervalSince(now) < 7 * 86400 { s += 0.3 }
            if now.timeIntervalSince(f.updatedAt) < 3 * 86400 { s += 0.2 }
            return s
        }
        // Explicit types and a named comparator keep this chain cheap to type-check (it took ~2s as one expression).
        let scored: [(fact: MemoryFact, score: Double)] = pruned(facts, now: now, maxFacts: .max).map { ($0, score($0)) }
        func before(_ a: (fact: MemoryFact, score: Double), _ b: (fact: MemoryFact, score: Double)) -> Bool {
            if a.score != b.score { return a.score > b.score }
            return a.fact.updatedAt > b.fact.updatedAt
        }
        return scored.sorted(by: before).prefix(max(0, limit)).map { $0.fact }
    }

    static func line(_ f: MemoryFact, now: Date = Date(), calendar: Calendar = .current) -> String {
        var s = "- [\(f.kind.label)] \(f.text)"
        if f.kind == .plan, let e = f.expiresAt {
            let day = DailyGoal.dayKey(e, calendar: calendar)
            s += L10n.s("（到 \(day)）", " (until \(day))")
        }
        return s
    }

    /// The block that goes into a user message (nil when there's nothing to say).
    static func promptBlock(_ facts: [MemoryFact], now: Date = Date()) -> String? {
        guard !facts.isEmpty else { return nil }
        let header = L10n.s(
            "[你记得的关于用户的事]（从以前的聊天和浏览中记下的，可能已经过时；用得上才自然地用，不要生硬地提起，也不要说“根据我的记录”）\n",
            "[Things you remember about the user] (from past chats and browsing, may be outdated; use naturally only when relevant — never say \"according to my records\")\n"
        )
        return header + facts.map { line($0, now: now) }.joined(separator: "\n")
    }
}

/// Distilling facts from material with the chat model.
enum MemoryExtractor {
    enum Material: Sendable {
        /// One conversation session: (what the user said, what SideRay answered).
        case conversation([(user: String, assistant: String)])
        /// One day of non-private window titles (Debrief.summaryLines).
        case browsing(day: String, summary: String)

        var source: MemoryFact.Source {
            if case .browsing = self { .browsing } else { .chat }
        }

        var text: String {
            switch self {
            case .conversation(let turns):
                let joined = turns.map {
                    L10n.s("用户：\($0.user)\nSideRay：\($0.assistant)", "User: \($0.user)\nSideRay: \($0.assistant)")
                }.joined(separator: "\n\n")
                return String(joined.suffix(6000))
            case .browsing(_, let summary):
                return String(summary.prefix(6000))
            }
        }
    }

    static var rules: String {
        L10n.s("""
        只记这些（具体、对以后聊天有用）：
        - life 近况：在做的项目、工作或学习的变化、搬家、旅行等
        - plan 计划：打算做的事、截止日期、约定（尽量给出 until 日期）
        - person 身边的人：只写称呼和关系（例如“同事小王，一起做 X 项目”），事情写进 life 或 plan，不记对方的隐私细节
        - interest 兴趣：反复出现的爱好和关注的话题
        - preference 偏好：喜欢或讨厌的东西、说话方式、工作习惯
        - mood 心情：只有用户自己明确说出来的才记（例如“用户说这周很累”），不要推测
        绝对不记：密码、账号、验证码、证件号、银行卡、具体金额和财务细节、健康和疾病、性取向、宗教、政治立场、他人的私密信息、地址和电话；一次性的琐事；SideRay 自己说的话。
        """, """
        Store only concrete facts useful in future chats:
        - life: ongoing projects, work/study changes, moving, travel, etc.
        - plan: upcoming plans, deadlines, commitments (include an `until` date whenever possible)
        - person: name and relationship only (e.g. "Colleague Alex, working together on Project X"); put events under life/plan; never store private details about others
        - interest: recurring hobbies and topics they follow
        - preference: likes/dislikes, communication style, work habits
        - mood: only moods the user explicitly stated (e.g. "User said they're exhausted this week"); never infer
        NEVER store: passwords, accounts, verification codes, IDs, bank cards, exact amounts or financial details, health/medical conditions, sexual orientation, religion, political views, others' private info, addresses/phone numbers; one-off trivia; things SideRay itself said.
        """)
    }

    static func prompt(_ material: Material, existing: [MemoryFact], now: Date = Date()) -> String {
        let known = existing.isEmpty ? L10n.s("（暂无）", "(none)")
            : existing.map { "\($0.id) [\($0.kind.rawValue)] \($0.text)" }.joined(separator: "\n")
        let isConversation: Bool = if case .conversation = material { true } else { false }
        let goalLine = !isConversation ? "" : L10n.s(
            "另外：如果用户在这段对话里明确说了今天要做完的一件事（“今天得把……弄完”“今天打算……”），把它写成一句话填进 todayGoal，否则填 null。\n",
            "Also: if the user clearly said something they mean to get done today (\"I need to finish … today\", \"today I'm going to …\"), put it in todayGoal as one short sentence; otherwise null.\n")
        let goalField = isConversation ? L10n.s(", \"todayGoal\": \"……或 null\"", ", \"todayGoal\": \"... or null\"") : ""
        if L10n.isEnglish {
            let what: String
            switch material {
            case .conversation:
                what = "Below is a conversation that just ended between the user and SideRay. Extract facts only from what the user said; use SideRay's replies only for context."
            case .browsing(let day, _):
                what = "Below is a summary of the user's non-private window titles from \(day). Infer only recurring interests and ongoing work — never infer mood, health, or relationships."
            }
            return """
            You are maintaining long-term memory for SideRay (the user's desktop companion) so future chats feel continuous. Today is \(DailyGoal.dayKey(now)).
            \(what)
            \(rules)
            Don't duplicate existing memories; use `update` when a fact changed; `remove` finished or clearly outdated plans.
            Add at most \(MemoryLogic.maxAddsPerRun) items per run; keep each under 20 words, written in third person ("User ..."), specific. One entry per fact — don't repeat across entries.
            Resolve relative dates ("yesterday", "next Wednesday", "end of month") into concrete dates (e.g. "Dec 23"). If nothing is worth remembering, output empty arrays.

            [Existing memory] (id [kind] text)
            \(known)

            [Material]
            \(material.text)

            \(goalLine)Output a single JSON object only:
            {"add": [{"kind": "plan", "text": "User ...", "until": "YYYY-MM-DD or null"}], "update": [{"id": "...", "text": "...", "until": null}], "remove": ["id"]\(goalField)}
            """
        }
        let what: String
        switch material {
        case .conversation:
            what = "下面是用户和 SideRay 刚结束的一段对话。只从用户自己说的话里提炼；SideRay 的回答只用来理解上下文。"
        case .browsing(let day, _):
            what = "下面是用户 \(day) 一天在电脑上的窗口标题统计（无痕和被排除的内容已去掉）。只能从中推断兴趣和在做的事（持续较久或反复出现才算），不能推断心情、健康、人际关系。"
        }
        return """
        你在帮 SideRay（用户的桌面伙伴）维护一份关于用户的长期记忆，用来让以后的聊天更懂用户。今天是 \(DailyGoal.dayKey(now))。
        \(what)
        \(rules)
        已有记忆里有的不要重复；信息有变化就 update；已经完成或明显过时的计划 remove。
        每次最多新增 \(MemoryLogic.maxAddsPerRun) 条；每条不超过 40 字，用第三人称“用户……”，写具体。同一件事只记一条，不要在几条里重复。
        不要写“昨天”“下周三”“月底”这类相对时间，换算成具体日期（例如“12 月 23 日”）。没有值得记的就全部输出空数组。

        [已有记忆]（id [类型] 内容）
        \(known)

        [材料]
        \(material.text)

        \(goalLine)只输出一个 JSON 对象：
        {"add": [{"kind": "plan", "text": "用户……", "until": "YYYY-MM-DD 或 null"}], "update": [{"id": "…", "text": "…", "until": null}], "remove": ["id"]\(goalField)}
        """
    }

    static func parse(_ raw: String, calendar: Calendar = .current) -> MemoryOps? {
        guard let s = raw.firstIndex(of: "{"), let e = raw.lastIndex(of: "}"), s < e,
              let obj = JSON.dict(String(raw[s...e])) else { return nil }
        func date(_ v: Any?) -> Date? {
            guard let str = v as? String else { return nil }
            let p = str.split(separator: "-").compactMap { Int($0) }
            guard p.count == 3, let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 23, minute: 59))
            else { return nil }
            return d
        }
        var ops = MemoryOps()
        for d in obj["add"] as? [[String: Any]] ?? [] {
            guard let text = d["text"] as? String, !text.isEmpty,
                  let kind = (d["kind"] as? String).flatMap({ MemoryFact.Kind(rawValue: $0.lowercased()) }) else { continue }
            ops.add.append(.init(kind: kind, text: text, until: date(d["until"])))
        }
        for d in obj["update"] as? [[String: Any]] ?? [] {
            guard let id = d["id"] as? String, let text = d["text"] as? String else { continue }
            ops.update.append(.init(id: id, text: text, until: date(d["until"])))
        }
        ops.remove = (obj["remove"] as? [Any] ?? []).compactMap { $0 as? String }
        if let g = (obj["todayGoal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty,
           !["null", "无", "none"].contains(g.lowercased()) {
            ops.todayGoal = String(g.prefix(120))
        }
        return ops
    }

    /// One extraction call (chat role, no tools).
    static func run(_ material: Material, existing: [MemoryFact], config: SideRayConfig, now: Date = Date()) async throws -> MemoryOps {
        let r = try ProviderFactory.resolve(.chat, config: config)
        let req = LLMRequest(model: r.model, system: L10n.s("你只输出 JSON。", "Output JSON only."),
                             messages: [.user(prompt(material, existing: existing, now: now))],
                             maxTokens: 2048, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
        var text = ""
        for try await ev in r.provider.stream(req) { if case .textDelta(let t) = ev { text += t } }
        guard let ops = parse(text) else {
            throw LLMError.stream(L10n.s("记忆提炼结果无法解析：\(text.prefix(200))", "Failed to parse memory extraction: \(text.prefix(200))"))
        }
        return ops
    }
}

/// facts.json on disk + change notifications for the settings page. Main-actor only.
@MainActor
final class MemoryStore: ObservableObject {
    @Published private(set) var facts: [MemoryFact] = []
    /// Last day whose browsing history was distilled ("yyyy-MM-dd").
    private(set) var browsingDoneThrough: String?
    let url: URL

    private struct File: Codable {
        var version = 1
        var browsingDoneThrough: String?
        var facts: [MemoryFact]
    }

    init(dir: URL = Paths.memoryDir) {
        url = dir.appendingPathComponent("facts.json")
        reload()
    }

    func reload() {
        guard let data = try? Data(contentsOf: url) else { facts = []; return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let f = try? dec.decode(File.self, from: data) else {
            // Keep the unreadable file (renamed) instead of overwriting it on the next save.
            let aside = url.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            Log.app.error("facts.json unreadable; moved to \(aside.lastPathComponent, privacy: .public)")
            facts = []
            return
        }
        facts = MemoryLogic.pruned(f.facts, maxFacts: .max)
        browsingDoneThrough = f.browsingDoneThrough
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(File(browsingDoneThrough: browsingDoneThrough, facts: facts)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    func apply(_ ops: MemoryOps, source: MemoryFact.Source, maxFacts: Int, now: Date = Date()) {
        facts = MemoryLogic.apply(ops, to: facts, source: source, now: now, maxFacts: maxFacts)
        save()
    }

    func add(_ kind: MemoryFact.Kind, _ text: String, maxFacts: Int = 300) {
        apply(MemoryOps(add: [.init(kind: kind, text: text, until: nil)]), source: .manual, maxFacts: maxFacts)
    }

    func delete(_ id: String) {
        facts.removeAll { $0.id == id }
        save()
    }

    func clear() {
        facts = []
        save()
    }

    func markBrowsingDone(_ day: String) {
        browsingDoneThrough = day
        save()
    }

    func promptBlock(query: String, limit: Int, now: Date = Date()) -> String? {
        MemoryLogic.promptBlock(MemoryLogic.relevant(facts, query: query, now: now, limit: limit), now: now)
    }
}

/// Decides when to distill (end of a conversation; once a day for browsing) and runs it. Event-driven.
@MainActor
final class MemoryLearner {
    let store: MemoryStore
    private let configStore: ConfigStore
    var journal: () -> Journal? = { nil }
    private var running = false
    private var lastDailyAttempt: Date?

    init(store: MemoryStore, configStore: ConfigStore) {
        self.store = store
        self.configStore = configStore
    }

    /// Facts relevant to `query`, formatted for a prompt; nil when memory is off or empty.
    func context(for query: String, limit: Int? = nil) -> String? {
        let cfg = configStore.config.memory
        guard cfg.enabled else { return nil }
        return store.promptBlock(query: query, limit: max(cfg.factsInPrompt, limit ?? 0))
    }

    @discardableResult
    func learn(_ material: MemoryExtractor.Material) async -> Result<MemoryOps, Error> {
        let cfg = configStore.config
        guard cfg.memory.enabled else { return .success(MemoryOps()) }
        let existing = MemoryLogic.relevant(store.facts, query: material.text, limit: 40)
        do {
            let ops = try await MemoryExtractor.run(material, existing: existing, config: cfg)
            if !ops.isEmpty { store.apply(ops, source: material.source, maxFacts: cfg.memory.maxFacts) }
            if let goal = ops.todayGoal, !DailyGoalStore.writtenToday { DailyGoalStore.write(goal) }
            Metrics.log("memory_learn", ["source": material.source.rawValue, "ops": ops.summary, "facts": store.facts.count])
            return .success(ops)
        } catch {
            Metrics.log("memory_error", ["source": material.source.rawValue, "error": String(describing: error).prefix(200).description])
            return .failure(error)
        }
    }

    /// A finished conversation session (called by Conversation after it goes quiet).
    func conversationEnded(_ turns: [(user: String, assistant: String)]) {
        guard configStore.config.memory.enabled, !turns.isEmpty else { return }
        Task { await self.learn(.conversation(turns)) }
    }

    /// On activity: distil yesterday's browsing once (retry at most hourly on failure).
    func maybeDaily(now: Date = Date(), calendar: Calendar = .current) {
        let cfg = configStore.config.memory
        guard cfg.enabled, cfg.learnFromBrowsing, !running,
              let start = Optional(calendar.startOfDay(for: now)),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: start) else { return }
        let day = DailyGoal.dayKey(yesterday, calendar: calendar)
        if let done = store.browsingDoneThrough, done >= day { return }
        if let last = lastDailyAttempt, now.timeIntervalSince(last) < 3600 { return }
        lastDailyAttempt = now
        running = true
        Task {
            defer { self.running = false }
            let entries = await self.journal()?.recent(minutes: 1440, now: start, limit: 2000) ?? []
            guard entries.filter({ !$0.isPrivate }).count >= 20 else { self.store.markBrowsingDone(day); return }
            let summary = Debrief.summaryLines(entries, until: start)
            if case .success = await self.learn(.browsing(day: day, summary: summary)) { self.store.markBrowsingDone(day) }
        }
    }
}
