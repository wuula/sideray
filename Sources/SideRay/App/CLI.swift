import AppKit
import ScreenCaptureKit

/// Headless helpers for development and diagnostics:
///   SideRay --ask "问题" [--screen] [--role chat|watcher]
/// Streams the reply to stdout using the same prompt building as the app.
@MainActor
enum CLI {
    static func ask(_ question: String, screen: Bool, role: ModelRole) async -> Int32 {
        Paths.ensureDirectories()
        let config = ConfigStore().config
        L10n.apply(config.ui.language)
        let resolved: ProviderFactory.Resolved
        do { resolved = try ProviderFactory.resolve(role, config: config) } catch {
            FileHandle.standardError.write(Data("✗ \(error)\n".utf8)); return 1
        }
        let ctx = await ContextSensor().refreshSettled()
        let privacy = PrivacyFilter.evaluate(ctx, config: config.privacy)
        var image: Data?
        if screen, !privacy.isBlocked, let shot = await oneShot(config.perception) {
            image = shot.data
            log("screenshot \(shot.width)×\(shot.height) \(shot.data.count / 1024)KB q=\(shot.quality)")
        }
        let journal = (try? Journal(url: Paths.journal)).map { _ in [Journal.Entry]() } ?? []
        let context = Prompting.contextBlock(ctx, journal: journal, privacy: privacy, hasImage: image != nil)
        let req = Prompting.build(question: question, mode: .typed, context: context, image: image, history: [],
                                  system: Persona.system(), model: resolved.model, effort: resolved.effort)
        log("→ \(resolved.provider.name) / \(resolved.model)  front=\(ctx.appName)  privacy=\(privacy.reason ?? "allow")")

        let start = Date()
        var firstText: Date?, firstAny: Date?
        var reasoning = 0
        do {
            for try await ev in resolved.provider.stream(req) {
                switch ev {
                case .reasoningDelta(let r):
                    if firstAny == nil { firstAny = Date() }
                    reasoning += r.count
                case .textDelta(let t):
                    if firstText == nil { firstText = Date() }
                    if firstAny == nil { firstAny = Date() }
                    FileHandle.standardOutput.write(Data(t.utf8))
                case .toolCall(_, let name, let input):
                    log("\n[tool] \(name) \(input)")
                case .opaqueBlock:
                    break
                case .done(let u, let stop):
                    func ms(_ d: Date?) -> String { d.map { "\(Int($0.timeIntervalSince(start) * 1000))ms" } ?? "-" }
                    log("\n← stop=\(stop ?? "-") first_byte=\(ms(firstAny)) first_text=\(ms(firstText)) total=\(ms(Date())) "
                        + "in=\(u.inputTokens) out=\(u.outputTokens) cache_read=\(u.cacheReadTokens) reasoning_chars=\(reasoning)")
                }
            }
            return 0
        } catch {
            log("\n✗ \(error)")
            return 1
        }
    }

    /// Headless action loop: safe steps run; normal steps run only with `--yes`; high-risk steps are
    /// always refused (no human here to confirm).
    static func act(_ instruction: String, autoApproveNormal: Bool) async -> Int32 {
        Paths.ensureDirectories()
        let config = ConfigStore().config
        L10n.apply(config.ui.language)
        guard let r = try? ProviderFactory.resolve(.chat, config: config) else { log("chat role unresolved"); return 1 }
        let registry = ToolRegistry()
        let req = LLMRequest(model: r.model, system: Persona.system() + ToolRegistry.guidance,
                             messages: [.user(instruction)], tools: registry.specs(), maxTokens: 8192, effort: r.effort)
        let t0 = Date()
        do {
            let out = try await ToolLoop.run(
                provider: r.provider, request: req, registry: registry, context: ToolContext(config: config.actions),
                maxIterations: config.actions.maxToolIterations,
                callbacks: .init(onTool: { log("  \($0)") }, approve: { risk, summary in
                    let ok = risk == .normal && autoApproveNormal
                    log("  [\(risk)] \(ok ? "approved" : "REFUSED")：\(summary)")
                    return ok
                }))
            print(out.text)
            log("← \(out.toolCalls) tool calls, \(Int(Date().timeIntervalSince(t0) * 1000))ms, stop=\(out.stopReason ?? "-")")
            return 0
        } catch {
            log("✗ \(error)"); return 1
        }
    }

    /// Connects to a Realtime endpoint, sends one text turn, prints the event stream (no audio devices).
    static func realtimeProbe(base: String, provider: String, model: String) async -> Int32 {
        guard let key = KeyStore.apiKey(for: provider), let url = RealtimeCodec.url(base: base, model: model) else {
            log("missing key for \(provider) or bad base"); return 1
        }
        log("→ \(url.absoluteString.replacingOccurrences(of: base, with: "<base>"))")
        let s = OpenAIRealtimeSession(url: url, apiKey: key, voice: "marin")
        do {
            let events = try await s.connect(instructions: "你是 SideRay。用一句中文回答。")
            let sendTurn = Task {
                try? await Task.sleep(for: .seconds(1.5))
                // Text turn instead of audio so the probe needs no microphone.
                s.sendRaw(RealtimeCodec.userText("用一句话说说你是谁。"))
                s.sendRaw(RealtimeCodec.createResponse())
            }
            var counts: [String: Int] = [:]
            var transcript = ""
            var audio = Data()
            let deadline = Date().addingTimeInterval(25)
            for await ev in events {
                switch ev {
                case .audioDelta(let d): counts["audioDelta(bytes)", default: 0] += d.count; audio.append(d)
                case .transcriptDelta(let t): transcript += t; counts["transcriptDelta", default: 0] += 1
                case .other(let t): counts[t, default: 0] += 1
                case .error(let m): log("  error: \(m)")
                default: log("  \(ev)")
                }
                if case .responseDone = ev { break }
                if Date() > deadline { break }
            }
            sendTurn.cancel()
            log("  events: \(counts)")
            log("  transcript: \(transcript)")
            s.close()
            // Verify the audio bytes: same PCM16 → Float32 conversion the player uses, then on-device STT.
            if let buf = RealtimeVoice.floatBuffer(fromPCM16: audio) {
                let stt = SpeechInput()
                do {
                    try await stt.start(locale: "zh-CN", source: .external(buf.format))
                    stt.feed(buf)
                    log("  audio → STT: \(await stt.stop())")
                } catch { log("  audio → STT failed: \(error)") }
            }
            return transcript.isEmpty ? 1 : 0
        } catch {
            log("✗ \(error)"); return 1
        }
    }

    static func debrief() async -> Int32 {
        Paths.ensureDirectories()
        let store = ConfigStore()
        let journal = try? Journal(url: Paths.journal)
        switch await Debrief.generate(configStore: store, journal: journal, log: nil) {
        case .success(let t): print(t); return 0
        case .failure(let e): log("✗ \(e)"); return 1
        }
    }

    /// Long-term memory diagnostics (runs regardless of `memory.enabled`; use SIDERAY_HOME for synthetic data):
    /// list | recall <query> | learn-text <one user message> | learn-day [yyyy-MM-dd] (default: yesterday).
    static func memory(_ cmd: String, _ arg: String?) async -> Int32 {
        Paths.ensureDirectories()
        let config = ConfigStore().config
        let store = MemoryStore()
        func show(_ facts: [MemoryFact]) { for f in facts { print(MemoryLogic.line(f) + "  #\(f.id) \(f.source.rawValue)") } }
        switch cmd {
        case "list":
            show(store.facts)
            print("\(store.facts.count) facts")
            return 0
        case "recall":
            print(MemoryLogic.promptBlock(MemoryLogic.relevant(store.facts, query: arg ?? "", limit: config.memory.factsInPrompt)) ?? "(empty)")
            return 0
        case "learn-text", "learn-day":
            let material: MemoryExtractor.Material
            if cmd == "learn-text" {
                guard let arg else { log("usage: --memory learn-text \"…\""); return 1 }
                material = .conversation([(user: arg, assistant: "（略）")])
            } else {
                let cal = Calendar.current
                let today = cal.startOfDay(for: Date())
                let day: Date
                if let arg {
                    let p = arg.split(separator: "-").compactMap { Int($0) }
                    guard p.count == 3, let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else {
                        log("bad date \(arg)"); return 1
                    }
                    day = d
                } else {
                    day = cal.date(byAdding: .day, value: -1, to: today)!
                }
                let end = cal.date(byAdding: .day, value: 1, to: day)!
                let entries = await (try? Journal(url: Paths.journal))?.recent(minutes: 1440, now: end, limit: 2000) ?? []
                guard !entries.isEmpty else { log("no journal entries for \(DailyGoal.dayKey(day))"); return 1 }
                material = .browsing(day: DailyGoal.dayKey(day), summary: Debrief.summaryLines(entries, until: end))
            }
            let t0 = Date()
            do {
                let existing = MemoryLogic.relevant(store.facts, query: material.text, limit: 40)
                let ops = try await MemoryExtractor.run(material, existing: existing, config: config)
                print("ops \(ops.summary) (\(Int(Date().timeIntervalSince(t0) * 1000))ms)")
                for a in ops.add { print("  + [\(a.kind.rawValue)] \(a.text)\(a.until.map { " until " + DailyGoal.dayKey($0) } ?? "")") }
                for u in ops.update { print("  ~ #\(u.id) \(u.text)") }
                for r in ops.remove { print("  - #\(r)") }
                store.apply(ops, source: material.source, maxFacts: config.memory.maxFacts)
                print("now \(store.facts.count) facts")
                return 0
            } catch {
                log("✗ \(error)"); return 1
            }
        default:
            log("usage: --memory list | recall <query> | learn-text <text> | learn-day [yyyy-MM-dd]")
            return 1
        }
    }

    /// P8 diagnostics: one full curation with the current memory (topics → queries → search → pick → verify).
    /// The item (if any) goes into the inbox queue of SIDERAY_HOME, like the app would do.
    static func shareCurate() async -> Int32 {
        Paths.ensureDirectories()
        let config = ConfigStore()
        let center = ShareCenter(configStore: config, memory: MemoryStore())
        let t0 = Date()
        let trace = await center.curate()
        print("topics: \(trace.topics.joined(separator: " | "))")
        for q in trace.queries { print("query #\(q.fact): zh=\(q.zh) en=\(q.en)") }
        print("candidates: \(trace.candidates)  pick: \(trace.pick ?? "-")  note: \(trace.note)  (\(Int(Date().timeIntervalSince(t0) * 1000))ms)")
        if let item = center.items.last(where: { !$0.isDelivered && Date().timeIntervalSince($0.createdAt) < 60 }) {
            print("→ [\(item.kind.rawValue)] \(item.title)\n  \(item.url)\n  line: \(item.line)\n  why: \(item.why)")
            print("  image: \(item.imageURL ?? "-")  embed: \(item.embedURL ?? "-")\n  summary: \(item.summary.prefix(120))")
        }
        return 0
    }

    /// Wikimedia Commons search → download → vision check, like a small-talk picture.
    static func commons(_ query: String) async -> Int32 {
        Paths.ensureDirectories()
        guard let data = try? await ShareSources.getSearch(ChatImages.commonsSearchURL(query)) else { log("✗ search failed"); return 1 }
        let hits = ChatImages.parseCommons(data)
        for h in hits.prefix(5) { print("hit: \(h.title) \(h.width)×\(h.height) [\(ChatImages.credit(h))]") }
        let t0 = Date()
        let (img, note) = await ChatImages.fetch(kind: .web, query: query, config: ConfigStore().config)
        print("fetch: \(note) (\(Int(Date().timeIntervalSince(t0) * 1000))ms)" + (img.map { " → \($0.file.path)" } ?? ""))
        return img == nil ? 1 : 0
    }

    /// One drawing with roles.image (costs one generation).
    static func imageGen(_ prompt: String) async -> Int32 {
        Paths.ensureDirectories()
        let t0 = Date()
        let (img, note) = await ChatImages.fetch(kind: .generate, query: prompt, config: ConfigStore().config)
        print("\(note) (\(Int(Date().timeIntervalSince(t0) * 1000))ms)" + (img.map { " → \($0.file.path)" } ?? ""))
        return img == nil ? 1 : 0
    }

    static func sharePreview(_ url: String) async -> Int32 {
        let host = URL(string: url)?.host ?? ""
        let source = host.hasSuffix("wikipedia.org") ? "wikipedia-" + (host.split(separator: ".").first.map(String.init) ?? "en") : "web"
        guard let p = await LinkPreviewer.preview(ShareCandidate(title: "", url: url, snippet: "", source: source)) else {
            log("✗ preview failed (unreachable or not a page)"); return 1
        }
        print("[\(p.kind.rawValue)] \(p.title)\nimage: \(p.imageURL ?? "-")\nembed: \(p.embedURL ?? "-")\n\(p.summary.prefix(200))")
        return 0
    }

    /// One real watcher decision on the current screen (diagnostics). `trigger`: heartbeat | error:<text> | send:<text>
    /// `prev`: simulate one remark shown 2 minutes ago (faded, no reaction) to exercise `sameAs` / `prevHandled`.
    /// `imagePath`: use this image instead of a live screenshot (offline scenarios / eval sets).
    static func watchOnce(trigger raw: String, prev: String? = nil, imagePath: String? = nil) async -> Int32 {
        Paths.ensureDirectories()
        let config = ConfigStore().config
        let trigger = WatchTrigger.parseCLI(raw)
        let ctx = await ContextSensor().refreshSettled()
        let privacy = PrivacyFilter.evaluate(ctx, config: config.privacy)
        if privacy.isBlocked { log("privacy blocked: \(privacy.reason ?? "")"); return 0 }
        var shot = trigger.wantsImage ? await oneShot(config.perception) : nil
        if let imagePath {
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: imagePath) as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  let out = ImageCompressor.compress(img, maxLongSide: config.perception.maxLongSide) else {
                log("✗ can't read image \(imagePath)"); return 1
            }
            shot = out
        }
        let journal = try? Journal(url: Paths.journal)
        let entries = await journal?.recent(minutes: 30) ?? []
        var context = Prompting.contextBlock(ctx, journal: entries, privacy: privacy, hasImage: shot != nil)
        if trigger.isChat {   // same memory lookup as the app (ignores memory.enabled: diagnostics)
            let query = ([ctx.appName, ctx.windowTitle ?? "", ctx.url ?? ""] + entries.suffix(10).compactMap(\.title)).joined(separator: " ")
            if let m = MemoryStore().promptBlock(query: query, limit: config.memory.factsInPrompt) {
                context += "\n\n" + m
                print(m)
            }
        }
        let remarks = prev.map { [WatcherPolicy.RecentRemark(id: nil, line: $0, topic: "模拟", urgency: .medium,
                                                              reaction: Reaction.ignored.rawValue,
                                                              at: Date().addingTimeInterval(-120))] } ?? []
        let user = WatcherPolicy.userMessage(trigger: trigger, context: context, recentRemarks: remarks, pending: remarks.last)
        do {
            let r = try ProviderFactory.resolve(.watcher, config: config)
            let t0 = Date()
            // Diagnostics: pictures allowed (web always; drawing when roles.image is configured).
            let images = (true, config.roles.image?.isOn ?? false)
            let instructions = trigger.isChat ? Persona.companionInstructions(images: images) : Persona.watcherInstructions()
            let d = try await Watcher.ask(r, system: Persona.system() + "\n\n" + instructions,
                                          user: user, image: shot?.data, maxTokens: config.watcher.maxTokens,
                                          schema: trigger.isChat ? WatcherDecision.companionSchemaJSON : WatcherDecision.schemaJSON)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            guard let d else { log("✗ unparsable decision (\(ms)ms)"); return 1 }
            var companion = config.watcher.companion
            companion.enabled = true   // diagnostics: show the gate as if friend mode were on
            let gate = trigger.isChat
                ? CompanionGate(config: companion).evaluate(situation: .init(), lastAnyRemark: nil)
                : InterruptGate(config: config.interrupt).evaluate(urgency: d.urgency, topic: d.topic, situation: .init())
            print("trigger=\(trigger.name) model=\(r.model) \(ms)ms")
            print("speak=\(d.speak) urgency=\(d.urgency.rawValue) topic=\(d.topic) deep=\(d.needsDeepLook) sameAs=\(d.sameAs) prevHandled=\(d.prevHandled.rawValue)")
            if let why = WatcherPolicy.repeatBlock(d, listed: remarks, all: remarks, sameThingWindow: config.interrupt.sameThingSeconds,
                                                   topicWindow: config.interrupt.repeatTopicSeconds), d.speak {
                print("repeat guard: blocked (\(why))")
            }
            print("line: \(d.line)")
            if trigger.isChat, d.speak, d.image != .none {
                let t1 = Date()
                let (img, note) = await ChatImages.fetch(kind: d.image, query: d.imageQuery, config: config)
                print("image: \(d.image.rawValue) \"\(d.imageQuery)\" → \(note) (\(Int(Date().timeIntervalSince(t1) * 1000))ms)"
                      + (img.map { " \($0.file.path)  [\($0.credit)]" } ?? ""))
            }
            print("seen: \(d.seen)")
            print("reason: \(d.reason)")
            if d.speak, WatcherPolicy.shouldVerify(trigger, hasImage: shot != nil, urgency: d.urgency),
               let v = try? ProviderFactory.resolve(.verifier, config: config) {
                let t1 = Date()
                let second = await Watcher.ask(within: config.watcher.verifyTimeoutSeconds, v,
                                               system: Persona.system() + "\n\n" + Persona.watcherInstructions(),
                                               user: WatcherPolicy.verifyMessage(user: user, candidate: d),
                                               image: shot?.data, maxTokens: 4096)
                let out = WatcherPolicy.applyVerification(first: d, second: second)
                print("verify (\(v.model), \(Int(Date().timeIntervalSince(t1) * 1000))ms): \(out.label)")
                if case .kept(let k) = out { print("  final line: \(k.line) [\(k.urgency.rawValue)]") }
                print("  \(out.logReason)")
            }
            print("gate (fresh state): \(gate)")
            return 0
        } catch {
            log("✗ \(error)"); return 1
        }
    }

    /// Re-run logged decisions (text context only — screenshots are never stored) with the current
    /// prompt/model and compare speak decisions. Offline evaluation for persona/prompt changes.
    static func replay(limit: Int) async -> Int32 {
        Paths.ensureDirectories()
        let config = ConfigStore().config
        guard let logDB = try? InterventionLog(url: Paths.home.appendingPathComponent("interventions.sqlite")) else {
            log("no interventions.sqlite"); return 1
        }
        let records = await logDB.recent(limit: limit)
        guard !records.isEmpty else { log("no records yet"); return 0 }
        guard let r = try? ProviderFactory.resolve(.watcher, config: config) else { log("watcher role unresolved"); return 1 }
        let system = Persona.system() + "\n\n" + Persona.watcherInstructions()
        let chatSystem = Persona.system() + "\n\n" + Persona.companionInstructions()
        var agree = 0, flippedOn = 0, flippedOff = 0, failed = 0
        for rec in records {
            let user = rec.context + "\n\n（回放：当时的截图不可用，只根据文字判断。）"
            let sys = WatchTrigger.isChatName(rec.trigger) ? chatSystem : system
            guard let d = try? await Watcher.ask(r, system: sys, user: user, image: nil, maxTokens: config.watcher.maxTokens) else {
                failed += 1; continue
            }
            if d.speak == rec.speak { agree += 1 } else if d.speak { flippedOn += 1 } else { flippedOff += 1 }
            let mark = d.speak == rec.speak ? "=" : (d.speak ? "+" : "-")
            print("\(mark) #\(rec.id) [\(rec.trigger)] was speak=\(rec.speak)\(rec.reaction.map { " (\($0))" } ?? "") "
                  + "→ now speak=\(d.speak) \(d.urgency.rawValue) \(d.line)")
        }
        print("\nagree \(agree)/\(records.count - failed)  newly speaking \(flippedOn)  newly silent \(flippedOff)  failed \(failed)")
        return 0
    }

    private static func oneShot(_ p: PerceptionConfig) async -> ImageCompressor.Output? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first
        else { return nil }
        let cfg = SCStreamConfiguration()
        let long = Double(p.maxLongSide), w = Double(display.width), h = Double(display.height)
        cfg.width = Int(w >= h ? long : long * w / h)
        cfg.height = Int(w >= h ? long * h / w : long)
        cfg.showsCursor = false
        let filter = SCContentFilter(display: display, excludingWindows: [])
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { return nil }
        return ImageCompressor.compress(img, maxLongSide: p.maxLongSide, maxBytes: p.maxJPEGBytes)
    }

    private static func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
}
