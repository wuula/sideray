import Foundation

/// "复盘": the chat model reads the last week of proactive decisions + reactions and proposes
/// at most 3 concrete changes (persona rules and/or gate settings). Nothing is applied without
/// the user clicking "采纳".
enum Review {
    struct Suggestion: Equatable, Sendable {
        var text: String
        var rule: String?
        var maxPerHour: Int??          // .some(nil) = set unlimited
        var cooldownSeconds: Double?
        var minUrgency: Urgency?
        /// Small talk (friend mode) — separate settings from the reminder gate above.
        var chatMinGapMinutes: Double?
        var chatMaxPerDay: Int?
        /// Which remarks `rule` is about; rules land in persona-overrides.md, which both modes read.
        var scope: Scope = .all

        enum Scope: String, Sendable { case all, reminder, chat }

        /// The rule as written to persona-overrides.md (scoped rules say so, since both modes read the file).
        var scopedRule: String? {
            guard let rule else { return nil }
            switch scope {
            case .all: return rule
            case .reminder: return L10n.s("主动提醒时：", "For reminders: ") + rule
            case .chat: return L10n.s("闲聊时：", "For small talk: ") + rule
            }
        }
    }

    struct Report: Sendable {
        var text: String
        var suggestions: [Suggestion]
    }

    static let muteWords = ["闭嘴", "安静", "别说了", "别吵", "不用说了", "别提了", "shut up", "be quiet", "stop talking", "mute"]

    /// Short utterances that mean "stop this kind of remark".
    static func isMuteCommand(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        return t.count <= 12 && muteWords.contains { t.contains($0) }
    }

    @MainActor
    static func run(configStore: ConfigStore, log: InterventionLog?) async -> Result<Report, Error> {
        guard let log else { return .failure(LLMError.stream(L10n.s("没有干预记录数据库", "No intervention log database"))) }
        let since = Date().addingTimeInterval(-7 * 86400)
        let reminders = await log.stats(since: since, chat: false)
        let chats = await log.stats(since: since, chat: true)
        let records = await log.recent(limit: 150, since: since)
        let summaryLine = Self.statLine(reminders: reminders, chats: chats)
        guard records.contains(where: { $0.speak }) else {
            return .success(Report(text: summaryLine + L10n.s("\n\n数据还太少，先用几天再复盘。", "\n\nNot enough data yet — check back after a few days."), suggestions: []))
        }
        let cfg = configStore.config
        let prompt = Self.prompt(records: records, statLine: summaryLine, config: cfg)
        do {
            let r = try ProviderFactory.resolve(.chat, config: cfg)
            let req = LLMRequest(model: r.model, system: Persona.system(), messages: [.user(prompt)],
                                 maxTokens: 4096, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
            var text = ""
            for try await ev in r.provider.stream(req) { if case .textDelta(let t) = ev { text += t } }
            guard let parsed = parse(text) else {
                return .failure(LLMError.stream(L10n.s("复盘结果无法解析：\(text.prefix(200))", "Failed to parse review result: \(text.prefix(200))")))
            }
            var body = summaryLine + "\n\n" + parsed.summary
            if !parsed.suggestions.isEmpty {
                body += L10n.s("\n\n建议：\n", "\n\nSuggestions:\n")
                    + parsed.suggestions.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
            }
            return .success(Report(text: body, suggestions: parsed.suggestions))
        } catch {
            return .failure(error)
        }
    }

    static func statLine(reminders r: InterventionLog.Stats, chats c: InterventionLog.Stats) -> String {
        var s = L10n.s(
            "最近 7 天的主动提醒：判断 \(r.decisions) 次（含抽样的沉默判断），开口 \(r.spoken) 次，被闸门拦下 \(r.blocked) 次；"
                + "反应：采纳 \(r.accepted)、忽略 \(r.ignored)、Esc \(r.dismissed)、闭嘴 \(r.muted)。",
            "Reminders (last 7 days): \(r.decisions) checks (incl. sampled silences), \(r.spoken) spoken, \(r.blocked) gated; "
                + "reactions: \(r.accepted) accepted, \(r.ignored) ignored, \(r.dismissed) dismissed, \(r.muted) muted."
        )
        if c.decisions > 0 {
            s += L10n.s(
                "\n闲聊（朋友模式）：判断 \(c.decisions) 次，开口 \(c.spoken) 次，被闸门拦下 \(c.blocked) 次；"
                    + "反应：接话 \(c.accepted)、没理 \(c.ignored)、Esc \(c.dismissed)、闭嘴 \(c.muted)。",
                "\nSmall talk (Friend mode): \(c.decisions) checks, \(c.spoken) spoken, \(c.blocked) gated; "
                    + "reactions: \(c.accepted) replied, \(c.ignored) ignored, \(c.dismissed) dismissed, \(c.muted) muted."
            )
        }
        return s
    }

    static func prompt(records: [InterventionLog.Record], statLine: String, config cfg: SideRayConfig) -> String {
        let spoken = records.filter { $0.speak }.suffix(80)
        let hasChat = spoken.contains { WatchTrigger.isChatName($0.trigger) }
        let table = spoken.map { r in
            let kind = WatchTrigger.isChatName(r.trigger) ? L10n.s("闲聊", "chat") : L10n.s("提醒", "reminder")
            let reactLabel = L10n.s("反应=\(r.reaction ?? "无")", "reaction=\(r.reaction ?? "none")")
            return "\(r.ts.formatted(date: .abbreviated, time: .shortened)) | \(kind) | \(r.trigger) | \(r.urgency ?? "") | "
                + "\(r.topic ?? "") | \(r.line ?? "") | \(r.gate) | \(reactLabel)"
        }.joined(separator: "\n")
        let c = cfg.watcher.companion
        if L10n.isEnglish {
            let chatPart = hasChat ? """

            There are two independent categories of remarks — evaluate them separately:
            - reminder: useful alerts (errors, goal drift, pre-send checks), controlled by the interrupt settings above.
            - chat: casual Friend Mode lines. Current baseline: min gap \(Int(c.minGapMinutes))m, max \(c.maxPerDay)/day; replies shorten the gap and raise the day's budget, Esc backs off, ignores change nothing. Small talk doesn't require a reply, so occasional ignores are fine; Esc, mute, or many consecutive ignores signal a mismatch.
            Only fix small-talk issues with chatMinGapMinutes / chatMaxPerDay or scope="chat" rules — don't change reminder settings because of small talk.
            """ : ""
            return """
            Below is your (SideRay's) log of proactive remarks over the last 7 days and how the user reacted.
            \(statLine)
            Current reminder settings: maxPerHour \(cfg.interrupt.maxPerHour.map(String.init) ?? "unlimited"), cooldown \(Int(cfg.interrupt.cooldownSeconds))s, minUrgency \(cfg.interrupt.minUrgency.rawValue).\(chatPart)

            Log (time | kind | trigger | urgency | topic | line | gate | reaction):
            \(table)

            Review what the user found useful vs annoying, and whether the pace fits. Propose at most 3 concrete changes.
            Output JSON only:
            {"summary": "2-3 sentence takeaway",
             "suggestions": [{"text": "one-sentence suggestion shown to the user",
                              "rule": "one persona rule to add, or empty string",
                              "scope": "which remarks the rule targets: reminder / chat / all",
                              "maxPerHour": null or number or "unlimited",
                              "cooldownSeconds": null or number,
                              "minUrgency": null or "low"/"medium"/"high",
                              "chatMinGapMinutes": null or number,
                              "chatMaxPerDay": null or number}]}
            Use null for fields that don't need changing.
            """
        }
        let chatPart = hasChat ? """

        记录里有两类发言，设置互相独立，不要混在一起评价：
        - 提醒：有用才说（报错、跑偏、发送前检查）。由上面的打断设置控制。
        - 闲聊：朋友模式下随口说的一句。当前起步值：两次至少隔 \(Int(c.minGapMinutes)) 分钟，每天最多 \(c.maxPerDay) 次；用户回话会自动缩短间隔、增加当天次数，按 Esc 会拉长间隔，没理不改变节奏。闲聊不需要回应，偶尔没理不算打扰；按 Esc、说闭嘴、或者连续很多次没理才说明不合适。
        闲聊的问题只能用 chatMinGapMinutes / chatMaxPerDay 或 scope="chat" 的规则来改，不要因为闲聊去改提醒的设置。
        """ : ""
        return """
        下面是你（SideRay）最近 7 天主动发言的记录，以及用户的反应。
        \(statLine)
        当前提醒的打断设置：每小时上限 \(cfg.interrupt.maxPerHour.map(String.init) ?? "不限")，冷却 \(Int(cfg.interrupt.cooldownSeconds)) 秒，最低紧急度 \(cfg.interrupt.minUrgency.rawValue)。\(chatPart)

        记录（时间 | 类型 | 触发 | 紧急度 | 话题 | 说的话 | 闸门 | 反应）：
        \(table)

        请复盘：哪些话题用户买账、哪些在打扰他，频率是否合适。给出最多 3 条具体修改建议。
        只输出 JSON：
        {"summary": "两三句话的结论",
         "suggestions": [{"text": "建议（给用户看的一句话）",
                          "rule": "要加入人设的一条规则，没有就留空字符串",
                          "scope": "rule 针对哪类发言：reminder / chat / all",
                          "maxPerHour": null 或 数字 或 "unlimited",
                          "cooldownSeconds": null 或 数字,
                          "minUrgency": null 或 "low"/"medium"/"high",
                          "chatMinGapMinutes": null 或 数字,
                          "chatMaxPerDay": null 或 数字}]}
        不需要改的字段填 null。
        """
    }

    static func parse(_ raw: String) -> (summary: String, suggestions: [Suggestion])? {
        guard let s = raw.firstIndex(of: "{"), let e = raw.lastIndex(of: "}"), s < e,
              let obj = JSON.dict(String(raw[s...e])) else { return nil }
        let summary = (obj["summary"] as? String) ?? ""
        let items = (obj["suggestions"] as? [[String: Any]] ?? []).prefix(3).compactMap { d -> Suggestion? in
            guard let text = d["text"] as? String, !text.isEmpty else { return nil }
            var sug = Suggestion(text: text)
            if let rule = d["rule"] as? String, !rule.trimmingCharacters(in: .whitespaces).isEmpty { sug.rule = rule }
            if let n = d["maxPerHour"] as? Int { sug.maxPerHour = .some(n) }
            if let str = d["maxPerHour"] as? String, str.lowercased() == "unlimited" { sug.maxPerHour = .some(nil) }
            if let c = d["cooldownSeconds"] as? Double { sug.cooldownSeconds = c }
            if let u = (d["minUrgency"] as? String).flatMap(Urgency.init(rawValue:)) { sug.minUrgency = u }
            if let g = d["chatMinGapMinutes"] as? Double { sug.chatMinGapMinutes = g }
            if let n = d["chatMaxPerDay"] as? Int { sug.chatMaxPerDay = n }
            if let sc = (d["scope"] as? String).flatMap({ Suggestion.Scope(rawValue: $0.lowercased()) }) { sug.scope = sc }
            return sug
        }
        return (summary, Array(items))
    }

    /// Writes rules to memory/persona-overrides.md and gate settings to config.json.
    @MainActor
    static func apply(_ suggestions: [Suggestion], configStore: ConfigStore, memoryDir: URL = Paths.memoryDir) throws {
        let rules = suggestions.compactMap(\.scopedRule)
        if !rules.isEmpty {
            let url = memoryDir.appendingPathComponent("persona-overrides.md")
            var existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if !existing.isEmpty && !existing.hasSuffix("\n") { existing += "\n" }
            existing += rules.map {
                let day = DailyGoal.dayKey(Date())
                return L10n.s("- \($0)（\(day) 复盘采纳）", "- \($0) (adopted from review \(day))")
            }.joined(separator: "\n") + "\n"
            try Data(existing.utf8).write(to: url, options: .atomic)
        }
        var cfg = configStore.config
        for s in suggestions {
            if let m = s.maxPerHour { cfg.interrupt.maxPerHour = m }
            if let c = s.cooldownSeconds { cfg.interrupt.cooldownSeconds = max(0, c) }
            if let u = s.minUrgency { cfg.interrupt.minUrgency = u }
            if let g = s.chatMinGapMinutes { cfg.watcher.companion.minGapMinutes = max(10, g) }
            if let n = s.chatMaxPerDay { cfg.watcher.companion.maxPerDay = max(1, n) }
        }
        if cfg != configStore.config { try configStore.save(cfg) }
    }
}
