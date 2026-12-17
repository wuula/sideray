import AppKit
import Foundation
import ImageIO

/// `SideRay --eval [dir]`: runs the fixed case suite (see Brain/Eval.swift) against one or more models.
/// Each watch/chat case goes through the same pipeline as the app — fast model → deep look → repeat guard →
/// verifier — with prompts built from a per-case memory dir, so results don't depend on the user's own notes
/// unless `--with-my-prompts` is given.
@MainActor
enum EvalRunner {
    struct Options: Sendable {
        var dir = URL(fileURLWithPath: "evals/cases")
        var only: String?
        var repeatCount = 1
        var jobs = 4
        /// "provider:model" (or just "provider"); empty = the configured roles.
        var models: [String] = []
        var verify = true
        var myPrompts = false
        var jsonOut: String?
        var verbose = false
        /// Write the rendered mock screenshots here instead of calling any model (for authoring cases).
        var renderDir: String?

        static func parse(_ args: [String]) -> Options {
            var o = Options()
            func value(_ flag: String) -> String? {
                guard let i = args.firstIndex(of: flag), i + 1 < args.count, !args[i + 1].hasPrefix("--") else { return nil }
                return args[i + 1]
            }
            if let d = value("--eval") { o.dir = URL(fileURLWithPath: d) }
            o.only = value("--only")
            o.repeatCount = max(1, Int(value("--repeat") ?? "") ?? 1)
            o.jobs = max(1, Int(value("--jobs") ?? "") ?? 4)
            o.models = (value("--model") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            o.verify = !args.contains("--no-verify")
            o.myPrompts = args.contains("--with-my-prompts")
            o.jsonOut = value("--json")
            o.verbose = args.contains("-v") || args.contains("--verbose")
            o.renderDir = value("--render")
            return o
        }
    }

    struct Loaded: Sendable {
        var c: EvalCase
        /// Directory of the case file (relative image paths).
        var dir: URL
    }

    enum LoadError: Error, CustomStringConvertible {
        case noDir(String), bad(String, String), duplicate(String), empty(String)
        var description: String {
            switch self {
            case .noDir(let d): "找不到用例目录 \(d)（在仓库根目录运行，或者 --eval <目录>）"
            case .bad(let f, let e): "\(f) 解析失败：\(e)"
            case .duplicate(let id): "用例 id 重复：\(id)"
            case .empty(let d): "\(d) 里没有用例"
            }
        }
    }

    /// Every *.json under `dir` (recursively); a file holds one case or an array of cases.
    static func loadCases(_ dir: URL) throws -> [Loaded] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            throw LoadError.noDir(dir.path)
        }
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
        var out: [Loaded] = []
        var seen = Set<String>()
        for f in files {
            guard let data = try? Data(contentsOf: f) else { continue }
            let cases: [EvalCase]
            do {
                if let many = try? JSONDecoder().decode([EvalCase].self, from: data) { cases = many }
                else { cases = [try JSONDecoder().decode(EvalCase.self, from: data)] }
            } catch {
                throw LoadError.bad(f.lastPathComponent, String(describing: error).prefix(300).description)
            }
            let raws = (try? JSONSerialization.jsonObject(with: data)).map { ($0 as? [[String: Any]]) ?? [$0 as? [String: Any] ?? [:]] } ?? []
            for (c, raw) in zip(cases, raws) {
                guard seen.insert(c.id).inserted else { throw LoadError.duplicate(c.id) }
                let issues = EvalCase.unknownKeys(raw).map { "未知字段 \($0)" } + c.problems
                if !issues.isEmpty { throw LoadError.bad(f.lastPathComponent, "\(c.id)：" + issues.joined(separator: "，")) }
                out.append(Loaded(c: c, dir: f.deletingLastPathComponent()))
            }
        }
        if out.isEmpty { throw LoadError.empty(dir.path) }
        return out
    }

    /// Point watcher + chat at one model; fallbacks always off (a backup answering would be misattributed).
    nonisolated static func configure(_ base: SideRayConfig, model spec: String?) -> SideRayConfig? {
        var c = base
        if let spec {
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            guard let pc = c.providers[parts[0]] else { return nil }
            for kp in [\RolesConfig.watcher, \RolesConfig.chat] {
                let old = c.roles[keyPath: kp]
                // Keep thinking-off etc. when the request format is the same (the params are format-specific).
                let sameFormat = c.providers[old.provider]?.type == pc.type
                c.roles[keyPath: kp] = RoleConfig(provider: parts[0], model: parts.count > 1 ? parts[1] : "",
                                                  effort: sameFormat ? old.effort : nil,
                                                  extraBody: sameFormat ? old.extraBody : nil)
            }
        }
        c.roles.watcher.fallbacks = nil
        c.roles.chat.fallbacks = nil
        c.roles.verifier?.fallbacks = nil
        return c
    }

    nonisolated static func label(_ cfg: SideRayConfig) -> String {
        let r = cfg.roles.watcher
        let m = r.model.isEmpty ? (cfg.providers[r.provider]?.model ?? "") : r.model
        return "\(r.provider):\(m)"
    }

    // MARK: - Entry point

    static func run(_ o: Options) async -> Int32 {
        Paths.ensureDirectories()
        Metrics.disabled = true
        let cases: [Loaded]
        do { cases = try loadCases(o.dir).filter { o.only == nil || $0.c.id.contains(o.only!) || ($0.c.tags ?? []).contains(o.only!) } }
        catch { log("✗ \(error)"); return 1 }
        guard !cases.isEmpty else { log("✗ 没有匹配 --only \(o.only ?? "") 的用例"); return 1 }

        let base = ConfigStore().config
        if let out = o.renderDir { return render(cases, to: out, cfg: base) }
        let specs: [String?] = o.models.isEmpty ? [nil] : o.models
        var configs: [(String, SideRayConfig)] = []
        for s in specs {
            guard let c = configure(base, model: s) else { log("✗ 没有这个服务：\(s ?? "")（config.json 的 providers）"); return 1 }
            configs.append((label(c), c))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sideray-eval-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var all: [(String, [EvalResult])] = []
        for (name, cfg) in configs {
            let verifier = o.verify ? (try? ProviderFactory.resolve(.verifier, config: cfg)) : nil
            print("== \(name)  \(cases.count) 例 × \(o.repeatCount)"
                  + (verifier.map { "，复核 \($0.model)" } ?? (o.verify ? "，未配置复核" : "，不复核"))
                  + (o.myPrompts ? "，用我的提示词" : "，内置提示词") + " ==")
            let work = cases.flatMap { l in (1...o.repeatCount).map { (l, $0) } }
            var results: [EvalResult] = []
            await withTaskGroup(of: EvalResult.self) { group in
                var it = work.makeIterator()
                func next() {
                    guard let (l, n) = it.next() else { return }
                    let dir = root.appendingPathComponent("\(name.replacingOccurrences(of: "/", with: "_"))/\(l.c.id)-\(n)")
                    group.addTask { await runOne(l, run: n, cfg: cfg, verifier: verifier, memDir: dir, myPrompts: o.myPrompts) }
                }
                for _ in 0..<o.jobs { next() }
                for await r in group {
                    results.append(r)
                    FileHandle.standardError.write(Data((r.outcome.passed ? "." : "x").utf8))
                    next()
                }
            }
            FileHandle.standardError.write(Data("\n".utf8))
            report(cases, results, verbose: o.verbose)
            all.append((name, results))
        }
        if all.count > 1 { compare(cases, all) }
        if let path = o.jsonOut { writeJSON(all, to: path) }
        return 0
    }

    // MARK: - One case

    static func runOne(_ l: Loaded, run: Int, cfg: SideRayConfig, verifier: ProviderFactory.Resolved?,
                       memDir: URL, myPrompts: Bool) async -> EvalResult {
        let c = l.c
        let now = EvalScoring.parseTime(c.time) ?? Date()
        func result(_ o: EvalOutcome, first: EvalOutcome? = nil, ms: Int = 0, said: String = "") -> EvalResult {
            EvalResult(caseID: c.id, kind: c.kind, run: run, outcome: o, firstPass: first, ms: ms, said: said)
        }
        do { try prepareMemoryDir(memDir, c, myPrompts: myPrompts) }
        catch { return result(.fail(.error, "临时目录：\(error)")) }
        if c.isMemory { return await runMemory(c, run: run, cfg: cfg, now: now) }

        var trigger = WatchTrigger.parseCLI(c.trigger ?? (c.kind == .chat ? "chat" : "keyframe"))
        // As in the app, terminal text only reaches the model through ErrorRadar (which hands over its snippet).
        if case .errorText(let text) = trigger {
            guard let snippet = ErrorRadar.detect(text) else {
                var r = result(EvalScoring.score(.silent(), c.expect), first: EvalScoring.score(.silent(), c.expect),
                               said: "沉默（ErrorRadar 未触发，没有调用模型）")
                r.notes = ["代码层拦下"]
                r.calledModel = false
                return r
            }
            trigger = .errorText(snippet)
        }
        let isChat = trigger.isChat
        // Companion gate's context rule (the app checks it before calling any model).
        if isChat, let why = CompanionGate.deepWorkBlock(workedFor: EvalScoring.workedFor(c.context, trigger: trigger)) {
            var r = result(EvalScoring.score(.silent(), c.expect), first: EvalScoring.score(.silent(), c.expect),
                           said: "沉默（闲聊闸门：\(why)，没有调用模型）")
            r.notes = ["代码层拦下"]
            r.calledModel = false
            return r
        }
        var ctx = ScreenContext()
        if let x = c.context {
            ctx.appName = x.app; ctx.bundleID = x.bundleID ?? ""; ctx.windowTitle = x.title; ctx.url = x.url
            ctx.focusedRole = x.focusedRole; ctx.focusedValue = x.focused; ctx.selectedText = x.selected
        }
        let journal = (c.context?.journal ?? []).sorted { $0.ago > $1.ago }.enumerated().map { i, j in
            Journal.Entry(id: Int64(i), ts: now.addingTimeInterval(Double(-j.ago * 60)), app: j.app, bundleID: "",
                          title: j.title, url: nil, focus: nil, summary: nil, isPrivate: false)
        }
        var image: Data?
        if trigger.wantsImage {
            switch loadImage(l, app: ctx.appName, now: now, cfg: cfg) {
            case .success(let d): image = d
            case .failure(let e): return result(.fail(.error, e.description))
            }
        }
        var context = Prompting.contextBlock(ctx, journal: journal, privacy: .allow, hasImage: image != nil, now: now)
        if isChat, let ms = c.memories, !ms.isEmpty,
           let block = MemoryLogic.promptBlock(ms.enumerated().map { EvalScoring.fact($1, index: $0, now: now) }, now: now) {
            context += "\n\n" + block
        }
        let remarks = c.prev.map { [WatcherPolicy.RecentRemark(id: nil, line: $0, topic: "模拟", urgency: .medium,
                                                               reaction: Reaction.ignored.rawValue,
                                                               at: now.addingTimeInterval(-120))] } ?? []
        let user = WatcherPolicy.userMessage(trigger: trigger, context: context, recentRemarks: remarks,
                                             pending: isChat ? nil : remarks.last, now: now)
        let images = (true, cfg.roles.image?.isOn ?? false)
        let system = Persona.system(memoryDir: memDir) + "\n\n"
            + (isChat ? Persona.companionInstructions(memoryDir: memDir, images: images) : Persona.watcherInstructions(memoryDir: memDir))
        let schema = isChat ? WatcherDecision.companionSchemaJSON : WatcherDecision.schemaJSON

        let first: WatcherDecision?
        let ms: Int
        do {
            let r = try ProviderFactory.resolve(.watcher, config: cfg)
            let t0 = Date()
            first = try await Watcher.ask(r, system: system, user: user, image: image, maxTokens: cfg.watcher.maxTokens, schema: schema)
            ms = Int(Date().timeIntervalSince(t0) * 1000)
        } catch {
            return result(.fail(.error, String(describing: error).prefix(160).description))
        }
        var notes: [String] = []
        var d = first
        var escalated = false
        // Same order as Watcher.evaluate.
        if !isChat, let f = first, f.needsDeepLook, let deep = Watcher.deepLookModel(cfg, verifier: verifier) {
            escalated = true
            d = await Watcher.ask(within: cfg.watcher.verifyTimeoutSeconds, deep, system: system, user: user,
                                  image: image, maxTokens: 4096) ?? f
            notes.append("深看 \(deep.model)")
        }
        if let x = d, x.speak, let why = WatcherPolicy.repeatBlock(x, listed: remarks, all: remarks,
                                                                   sameThingWindow: cfg.interrupt.sameThingSeconds,
                                                                   topicWindow: cfg.interrupt.repeatTopicSeconds, now: now) {
            notes.append("重复拦截（\(why)）：「\(x.line)」")
            d = .silent(prevHandled: x.prevHandled, seen: x.seen)
        }
        var verifyMs: Int?
        if let x = d, x.speak, !escalated, let v = verifier,
           WatcherPolicy.shouldVerify(trigger, hasImage: image != nil, urgency: x.urgency) {
            let t1 = Date()
            let second = await Watcher.ask(within: cfg.watcher.verifyTimeoutSeconds, v, system: system,
                                           user: WatcherPolicy.verifyMessage(user: user, candidate: x), image: image, maxTokens: 4096)
            verifyMs = Int(Date().timeIntervalSince(t1) * 1000)
            switch WatcherPolicy.applyVerification(first: x, second: second) {
            case .vetoed:
                notes.append("复核否决：「\(x.line)」")
                d = .silent(prevHandled: x.prevHandled, seen: second?.seen ?? x.seen)
            case .kept(let k):
                if k.line != x.line { notes.append("复核改写，初判：「\(x.line)」") }
                d = k
            case .unverified:
                notes.append("复核超时")
            }
        }
        var said = "沉默"
        if let x = d {
            said = x.speak ? "「\(x.line)」[\(x.urgency.rawValue)]" : (x.seen.isEmpty ? "沉默" : "沉默（看到：\(x.seen)）")
            if x.speak, x.image != .none { said += " [配图 \(x.image.rawValue): \(x.imageQuery)]" }
        }
        var res = result(EvalScoring.score(d, c.expect), first: EvalScoring.score(first, c.expect), ms: ms, said: said)
        res.verifyMs = verifyMs
        res.notes = notes
        return res
    }

    static func runMemory(_ c: EvalCase, run: Int, cfg: SideRayConfig, now: Date) async -> EvalResult {
        let material: MemoryExtractor.Material
        if let b = c.browsing {
            material = .browsing(day: DailyGoal.dayKey(now.addingTimeInterval(-86400)), summary: b)
        } else {
            material = .conversation((c.conversation ?? []).map { (user: $0.first ?? "", assistant: $0.count > 1 ? $0[1] : "") })
        }
        let existing = (c.existing ?? []).map {
            MemoryFact(id: $0.id, kind: MemoryFact.Kind(rawValue: $0.kind) ?? .life, text: $0.text, source: .chat,
                       createdAt: now.addingTimeInterval(-7 * 86400), updatedAt: now.addingTimeInterval(-7 * 86400), expiresAt: nil)
        }
        let t0 = Date()
        do {
            let ops = try await MemoryExtractor.run(material, existing: existing, config: cfg, now: now)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            let df = { (d: Date?) in d.map { "→\(DailyGoal.dayKey($0))" } ?? "" }
            let said = (ops.add.map { "+[\($0.kind.rawValue)] \($0.text)\(df($0.until))" }
                        + ops.update.map { "~\($0.id) \($0.text)\(df($0.until))" }
                        + ops.remove.map { "-\($0)" }).joined(separator: "  ").ifEmpty("（不记）")
            return EvalResult(caseID: c.id, kind: .memory, run: run, outcome: EvalScoring.score(ops, c.expect), firstPass: nil,
                              ms: ms, said: said)
        } catch {
            return EvalResult(caseID: c.id, kind: .memory, run: run, outcome: .fail(.error, String(describing: error).prefix(160).description),
                              firstPass: nil, ms: Int(Date().timeIntervalSince(t0) * 1000), said: "")
        }
    }

    // MARK: - Helpers

    /// A per-case memory dir: built-in prompts + the case's goal/profile (+ the user's own prompt files if asked).
    static func prepareMemoryDir(_ dir: URL, _ c: EvalCase, myPrompts: Bool) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if myPrompts, let files = try? fm.contentsOfDirectory(at: Paths.memoryDir, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "md" && f.lastPathComponent != "today.md" {
                try? fm.copyItem(at: f, to: dir.appendingPathComponent(f.lastPathComponent))
            }
        }
        if let g = c.goal { try g.write(to: dir.appendingPathComponent("today.md"), atomically: true, encoding: .utf8) }
        if let p = c.profile {
            let url = dir.appendingPathComponent(Persona.File.profile.rawValue)
            try? fm.removeItem(at: url)
            try p.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    struct ImageError: Error, CustomStringConvertible { var description: String }

    static func loadImage(_ l: Loaded, app: String, now: Date, cfg: SideRayConfig) -> Result<Data?, ImageError> {
        let img: CGImage
        if let path = l.c.image {
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : l.dir.appendingPathComponent(path)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                return .failure(ImageError(description: "读不了图片 \(url.path)"))
            }
            img = i
        } else if let s = l.c.screen {
            guard let i = EvalScreen.render(s, app: app.ifEmpty("Finder"), time: now) else {
                return .failure(ImageError(description: "画面渲染失败"))
            }
            img = i
        } else {
            return .success(nil)
        }
        guard let out = ImageCompressor.compress(img, maxLongSide: cfg.perception.maxLongSide, maxBytes: cfg.perception.maxJPEGBytes) else {
            return .failure(ImageError(description: "图片压缩失败"))
        }
        return .success(out.data)
    }

    static func render(_ cases: [Loaded], to dir: String, cfg: SideRayConfig) -> Int32 {
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var n = 0
        for l in cases where l.c.screen != nil || l.c.image != nil {
            let now = EvalScoring.parseTime(l.c.time) ?? Date()
            guard case .success(let data?) = loadImage(l, app: l.c.context?.app ?? "", now: now, cfg: cfg) else {
                log("✗ \(l.c.id)"); continue
            }
            try? data.write(to: out.appendingPathComponent("\(l.c.id).jpg"))
            n += 1
        }
        print("渲染了 \(n) 张（压缩后，和发给模型的一样）→ \(out.path)")
        return 0
    }

    static func report(_ cases: [Loaded], _ results: [EvalResult], verbose: Bool) {
        let byCase = Dictionary(grouping: results, by: \.caseID)
        let width = min(36, cases.map { $0.c.id.count }.max() ?? 10)
        for l in cases {
            let rs = (byCase[l.c.id] ?? []).sorted { $0.run < $1.run }
            guard !rs.isEmpty else { continue }
            let ok = rs.filter(\.outcome.passed).count
            let mark = ok == rs.count ? "✓" : (ok == 0 ? "✗" : "~")
            let ms = rs.map(\.ms).sorted()[rs.count / 2]
            let count = rs.count > 1 ? " \(ok)/\(rs.count)" : ""
            let id = l.c.id.padding(toLength: max(width, l.c.id.count), withPad: " ", startingAt: 0)
            print("\(mark) \(id)\(count)  \(String(format: "%5d", ms))ms  " + (ok == rs.count && !verbose ? rs[0].said : ""))
            for r in rs where !r.outcome.passed || verbose {
                let head = rs.count > 1 ? "    #\(r.run) " : "    "
                if let f = r.outcome.failure { print(head + "\(f.rawValue)：\(r.outcome.detail)") } else { print(head + r.said) }
                for n in r.notes { print("      · \(n)") }
                if !r.outcome.passed, let note = l.c.note, r.run == rs.first(where: { !$0.outcome.passed })?.run {
                    print("      用例说明：\(note)")
                }
            }
        }
        print(EvalSummary(results).text)
        print("")
    }

    static func compare(_ cases: [Loaded], _ all: [(String, [EvalResult])]) {
        print("== 对比 ==")
        let w = max(10, all.map { $0.0.count }.max() ?? 10)
        print("模型".padding(toLength: w, withPad: " ", startingAt: 0) + "  通过     初判     误开口 漏说 内容 出错  p50")
        for (name, rs) in all {
            let s = EvalSummary(rs)
            let f = { (x: EvalFailure) in String(format: "%4d", s.byFailure[x] ?? 0) }
            print(name.padding(toLength: w, withPad: " ", startingAt: 0)
                  + "  " + EvalSummary.pct(s.passed, s.total).padding(toLength: 7, withPad: " ", startingAt: 0)
                  + "  " + EvalSummary.pct(s.firstPassPassed, s.firstPassTotal).padding(toLength: 7, withPad: " ", startingAt: 0)
                  + "  " + f(.falseAlarm) + "  " + f(.miss) + " " + f(.content) + " " + f(.error)
                  + "  " + "\(s.p50)ms")
        }
        // Cases the models disagree on — where the choice of model actually matters.
        var diffs: [String] = []
        for l in cases {
            let rates = all.map { _, rs in
                let mine = rs.filter { $0.caseID == l.c.id }
                return "\(mine.filter(\.outcome.passed).count)/\(mine.count)"
            }
            if Set(rates).count > 1 { diffs.append("  \(l.c.id)  " + rates.joined(separator: "  ")) }
        }
        if !diffs.isEmpty { print("结果不同的用例（按上面的模型顺序）：\n" + diffs.joined(separator: "\n")) }
    }

    static func writeJSON(_ all: [(String, [EvalResult])], to path: String) {
        let rows: [[String: Any]] = all.flatMap { name, rs in
            rs.map { r in
                var d: [String: Any] = ["model": name, "case": r.caseID, "kind": r.kind.rawValue, "run": r.run,
                                        "passed": r.outcome.passed, "ms": r.ms, "said": r.said, "notes": r.notes]
                if let f = r.outcome.failure { d["failure"] = f.rawValue; d["detail"] = r.outcome.detail }
                if let fp = r.firstPass { d["firstPassPassed"] = fp.passed }
                if let v = r.verifyMs { d["verifyMs"] = v }
                return d
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]) else { return }
        do { try data.write(to: URL(fileURLWithPath: path)); log("结果已写入 \(path)") }
        catch { log("✗ 写不了 \(path)：\(error)") }
    }

    private static func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
}
