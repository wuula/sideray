import Foundation

// Work vs. leisure for sites/apps the built-in list doesn't know: asked once per site (or app) in the background,
// remembered in ~/.sideray/leisure.json. Without this the "break after focus" moment only fires for a hand-kept list.

extension LeisureClassifier {
    /// Cache key: the site for browsers (no usable host → nil: "Chrome" alone says nothing), else the app.
    static func learnKey(bundleID: String, url: String?) -> String? {
        if Browsers.isBrowser(bundleID) {
            guard var host = url.flatMap({ URL(string: $0)?.host?.lowercased() }),
                  host.contains("."), !host.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }  // localhost / IPs
            if host.hasPrefix("www.") { host.removeFirst(4) }
            return "site:" + host
        }
        guard !bundleID.isEmpty, bundleID != Bundle.main.bundleIdentifier else { return nil }
        return "app:" + bundleID
    }

    /// The question for one site/app (no screenshot, no window title: for a site the question is asked before we
    /// know whether it's private — a bank's title can carry a balance — and an app's title is usually a document name).
    /// Sites also get the "private?" question (`sensitive`): those are then never captured (`PerceptionHub`).
    static func learnPrompt(key: String, appName: String) -> String {
        let site = key.hasPrefix("site:")
        let what = site ? L10n.s("网站：", "Website: ") + key.dropFirst(5)
                        : L10n.s("App：", "App: ") + "\(appName)（\(key.dropFirst(4))）"
        if site {
            return L10n.s("""
            判断下面这个网站：
            1. leisure：一个人打开它时，通常是在干活，还是在歇口气。干活：写代码、查文档、代码托管、邮件、办公协作、工作沟通、学习课程。歇口气：看视频、刷社区和论坛、看新闻资讯（技术社区和技术资讯也算，刷帖不是干活）、购物、听音乐、玩游戏、随便逛逛。按它的一般用途判断，拿不准就算干活。
            2. sensitive：页面上通常有不该被截图发出去的私密信息吗？是：网上银行、券商和支付账户、信用卡、报税和社保、政府证件办理、医院病历和体检报告、密码管理、私人云盘和相册的后台。否：普通网站、购物、社交、邮件、文档、代码托管。拿不准就算是。
            \(what)
            只输出 JSON：{"leisure": true 或 false, "sensitive": true 或 false}
            """, """
            About the website below:
            1. leisure: when someone opens it, are they usually getting work done, or taking a breather? Work: coding, docs, code hosting, email, office/collaboration tools, work chat, courses. Breather: videos, browsing communities and forums, news (tech communities and tech news count too — scrolling posts isn't work), shopping, music, games, idle browsing. Judge by its typical use; if unsure, say work.
            2. sensitive: do its pages usually show private information that shouldn't be screenshotted and sent anywhere? Yes: online banking, brokerage and payment accounts, credit cards, taxes and social security, government ID services, medical records and test results, password managers, the admin side of private cloud drives and photo libraries. No: ordinary sites, shopping, social media, email, documents, code hosting. If unsure, say yes.
            \(what)
            Output JSON only: {"leisure": true or false, "sensitive": true or false}
            """)
        }
        return L10n.s("""
        判断一个人打开下面这个 App 时，通常是在干活，还是在歇口气。干活：写代码、查文档、代码托管、邮件、办公协作、工作沟通、学习课程。歇口气：看视频、刷社区和论坛、看新闻资讯（技术社区和技术资讯也算，刷帖不是干活）、购物、听音乐、玩游戏、随便逛逛。按它的一般用途判断，拿不准就算干活。
        \(what)
        只输出 JSON：{"leisure": true} 或 {"leisure": false}
        """, """
        When someone opens the app below, are they usually getting work done, or taking a breather? Work: coding, docs, code hosting, email, office/collaboration tools, work chat, courses. Breather: videos, browsing communities and forums, news (tech communities and tech news count too — scrolling posts isn't work), shopping, music, games, idle browsing. Judge by its typical use; if unsure, say work.
        \(what)
        Output JSON only: {"leisure": true} or {"leisure": false}
        """)
    }

    struct Label: Equatable, Sendable {
        var leisure: Bool
        /// Sites only; nil when the answer didn't say (treated as "ask again", never as "not private").
        var sensitive: Bool?
    }

    static func parse(_ raw: String) -> Label? {
        guard let s = raw.firstIndex(of: "{"), let e = raw.lastIndex(of: "}"), s < e,
              let obj = JSON.dict(String(raw[s...e])), let leisure = obj["leisure"] as? Bool else { return nil }
        return Label(leisure: leisure, sensitive: obj["sensitive"] as? Bool)
    }

    static func parseLabel(_ raw: String) -> Bool? { parse(raw)?.leisure }
}

@MainActor
final class LeisureLearner {
    /// New sites/apps asked about per day (each is one tiny text call).
    static let maxPerDay = 60

    private let url: URL
    private let sensitiveURL: URL
    private(set) var labels: [String: Bool] = [:]
    /// Sites learned to be private (true) or fine to capture (false); in `sensitive.json` next to `leisure.json`.
    private(set) var sensitive: [String: Bool] = [:]
    private var asking: Set<String> = []
    /// Failed this session → don't hammer a broken provider with the same question.
    private var failed: Set<String> = []
    private var askedAt: [Date] = []
    /// A label just arrived (key, isLeisure).
    var onLearned: (@MainActor (String, Bool) -> Void)?

    init(url: URL = Paths.home.appendingPathComponent("leisure.json")) {
        self.url = url
        sensitiveURL = url.deletingLastPathComponent().appendingPathComponent("sensitive.json")
        if let data = try? Data(contentsOf: url), let d = try? JSONDecoder().decode([String: Bool].self, from: data) {
            labels = d
        }
        if let data = try? Data(contentsOf: sensitiveURL), let d = try? JSONDecoder().decode([String: Bool].self, from: data) {
            sensitive = d
        }
    }

    /// Is this site private? nil = not known yet. Built-in leisure sites (video, social…) are known not to be.
    func isSensitive(siteKey key: String) -> Bool? {
        if let v = sensitive[key] { return v }
        let host = String(key.dropFirst(5))
        return LeisureClassifier.hosts.contains { host == $0 || host.hasSuffix("." + $0) } ? false : nil
    }

    /// Would asking about this key go out now (not failed this session, daily budget left)? A site we can't ask
    /// about is captured as before rather than staying blind.
    func canAsk(_ key: String, now: Date = Date()) -> Bool {
        !failed.contains(key) && askedAt.filter { now.timeIntervalSince($0) < 86400 }.count < Self.maxPerDay
    }

    var isAsking: Bool { !asking.isEmpty }

    func isLeisure(bundleID: String, url: String?) -> Bool {
        if LeisureClassifier.isLeisure(bundleID: bundleID, url: url) { return true }
        guard let key = LeisureClassifier.learnKey(bundleID: bundleID, url: url) else { return false }
        return labels[key] ?? false
    }

    /// Unknown site/app → ask once in the background. Callers check privacy / pause first (for a site still being
    /// checked, `PerceptionHub` holds the screen back until the answer is in).
    func learnIfNeeded(_ ctx: ScreenContext, config: SideRayConfig) {
        guard !ctx.browserLookupPending, let key = LeisureClassifier.learnKey(bundleID: ctx.bundleID, url: ctx.url) else { return }
        let isSite = key.hasPrefix("site:")
        let needLeisure = labels[key] == nil && !LeisureClassifier.isLeisure(bundleID: ctx.bundleID, url: ctx.url)
        let needSensitive = isSite && isSensitive(siteKey: key) == nil
        guard needLeisure || needSensitive, !asking.contains(key), canAsk(key) else { return }
        let now = Date()
        askedAt.removeAll { now.timeIntervalSince($0) > 86400 }
        askedAt.append(now)
        asking.insert(key)
        let prompt = LeisureClassifier.learnPrompt(key: key, appName: ctx.appName)
        Task {
            let label = await Self.ask(prompt, config: config)
            asking.remove(key)
            guard let label, !isSite || label.sensitive != nil else {
                failed.insert(key)
                Metrics.log("leisure_learn", ["key": key, "ok": false])
                onLearned?(key, false)   // let a held-back screen go (we couldn't find out)
                return
            }
            if needLeisure || labels[key] == nil { labels[key] = label.leisure; save() }
            if isSite, let s = label.sensitive { sensitive[key] = s; saveSensitive() }
            Metrics.log("leisure_learn", ["key": key, "leisure": label.leisure, "sensitive": label.sensitive ?? false])
            onLearned?(key, label.leisure)
        }
    }

    private func save() { Self.write(labels, to: url) }
    private func saveSensitive() { Self.write(sensitive, to: sensitiveURL) }

    private static func write(_ d: [String: Bool], to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(d) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Cheap watcher model, text only, 15 s cap. Also used by `--leisure-probe`.
    static func ask(_ prompt: String, config: SideRayConfig) async -> LeisureClassifier.Label? {
        guard let r = try? ProviderFactory.resolve(.watcher, config: config) else { return nil }
        let req = LLMRequest(model: r.model, system: L10n.s("你只输出 JSON。", "Output JSON only."), messages: [.user(prompt)],
                             maxTokens: 300, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
        return await withTaskGroup(of: LeisureClassifier.Label?.self) { group in
            group.addTask {
                var text = ""
                do {
                    for try await ev in r.provider.stream(req) { if case .textDelta(let t) = ev { text += t } }
                } catch { return nil }
                return LeisureClassifier.parse(text)
            }
            group.addTask { try? await Task.sleep(for: .seconds(15)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
