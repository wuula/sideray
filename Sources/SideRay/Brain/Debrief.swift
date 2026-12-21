import Foundation

/// End-of-day three-sentence debrief from the text timeline (+ today's goal + proactive stats).
enum Debrief {
    /// Time per app from consecutive timeline rows. Each row lasts until the next one, capped
    /// (gaps longer than `cap` are idle time, not app time). Private rows count under their app.
    static func timeByApp(_ entries: [Journal.Entry], until end: Date, cap: TimeInterval = 15 * 60) -> [(app: String, seconds: TimeInterval)] {
        var totals: [String: TimeInterval] = [:]
        for (i, e) in entries.enumerated() {
            let next = i + 1 < entries.count ? entries[i + 1].ts : end
            totals[e.app, default: 0] += min(max(0, next.timeIntervalSince(e.ts)), cap)
        }
        return totals.map { ($0.key, $0.value) }.sorted { $0.seconds > $1.seconds }
    }

    static func summaryLines(_ entries: [Journal.Entry], until end: Date) -> String {
        let apps = timeByApp(entries, until: end).prefix(8).map {
            let mins = Int($0.seconds / 60)
            return L10n.s("\($0.app) \(mins) 分钟", "\($0.app) \(mins) min")
        }
        let titles = entries.filter { !$0.isPrivate }.suffix(60).map {
            "\($0.ts.formatted(date: .omitted, time: .shortened)) \($0.app) — \($0.title ?? "")"
        }
        return L10n.s("[按 App 统计]\n", "[Time by app]\n") + apps.joined(separator: "\n")
            + L10n.s("\n\n[时间线（节选）]\n", "\n\n[Timeline (excerpt)]\n") + titles.joined(separator: "\n")
    }

    static var dir: URL { Paths.memoryDir.appendingPathComponent("debriefs", isDirectory: true) }

    @MainActor
    static func generate(configStore: ConfigStore, journal: Journal?, log: InterventionLog?, now: Date = Date()) async -> Result<String, Error> {
        let startOfDay = Calendar.current.startOfDay(for: now)
        let minutes = now.timeIntervalSince(startOfDay) / 60
        let entries = await journal?.recent(minutes: minutes, now: now, limit: 2000) ?? []
        guard entries.count >= 3 else {
            return .failure(LLMError.stream(L10n.s("今天的记录太少，还没法复盘", "Not enough activity recorded today for a debrief yet")))
        }
        var statLine = ""
        if let log {
            let s = await log.stats(since: startOfDay, chat: false)
            statLine = L10n.s(
                "今天我主动提醒 \(s.spoken) 次（你采纳 \(s.accepted)、按 Esc \(s.dismissed)）。",
                "Today I gave \(s.spoken) proactive remarks (\(s.accepted) accepted, \(s.dismissed) dismissed)."
            )
            let c = await log.stats(since: startOfDay, chat: true)
            if c.spoken > 0 {
                statLine += L10n.s("闲聊 \(c.spoken) 次（你接话 \(c.accepted)）。",
                                   " Small talk: \(c.spoken) (\(c.accepted) replied).")
            }
        }
        let goal = DailyGoal.isFromToday(DailyGoalStore.url)
            ? ((try? String(contentsOf: DailyGoalStore.url, encoding: .utf8)) ?? "")
            : L10n.s("（今天没写目标）", "(No goal set today)")
        let prompt = L10n.s("""
        根据下面的记录，用三句话复盘用户的今天：
        1. 今天主要做了什么（具体到事，不要罗列 App）；
        2. 和今天的目标比怎么样，有没有明显的时间黑洞（直说，不客套）；
        3. 明天一个具体可执行的建议。
        今天的目标：\(goal)
        \(statLine)

        \(summaryLines(entries, until: now))
        """, """
        Based on the log below, debrief the user's day in three concise sentences:
        1. What they actually accomplished today (focus on concrete work, not a list of apps);
        2. How it compared to today's goal, and any obvious time sinks (be direct, no fluff);
        3. One concrete, actionable suggestion for tomorrow.
        Today's goal: \(goal)
        \(statLine)

        \(summaryLines(entries, until: now))
        """)
        do {
            let r = try ProviderFactory.resolve(.chat, config: configStore.config)
            let req = LLMRequest(model: r.model, system: Persona.system(), messages: [.user(prompt)],
                                 maxTokens: 4096, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
            var text = ""
            for try await ev in r.provider.stream(req) { if case .textDelta(let t) = ev { text += t } }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .failure(LLMError.stream(L10n.s("模型没有返回内容", "Model returned no content"))) }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(DailyGoal.dayKey(now)).md")
            let heading = L10n.s("# \(DailyGoal.dayKey(now)) 小结", "# \(DailyGoal.dayKey(now)) Debrief")
            try? Data("\(heading)\n\n\(text)\n".utf8).write(to: file, options: .atomic)
            return .success(text)
        } catch {
            return .failure(error)
        }
    }

    /// Auto-debrief once a day after `HH:mm` (config), only while the user is around.
    /// When today's debrief may be written, in minutes after midnight: from half an hour before the user's usual end
    /// of work (learned, `UsageProfile.workEnd`), at the latest 90 minutes after it. Until there's enough history the
    /// configured time is the start. nil = automatic debrief off.
    static func window(fallback hhmm: String?, usage: UsageProfile) -> (from: Int, latest: Int)? {
        guard let hhmm, let (h, m) = parse(hhmm) else { return nil }
        let end = usage.workEnd.map { $0 < 5 * 60 ? 24 * 60 - 1 : $0 }   // after midnight → end of today
        let from = end.map { $0 - 30 } ?? h * 60 + m
        let latest = min(24 * 60 - 1, end.map { $0 + 90 } ?? from + 120)
        return (from, max(from, latest))
    }

    /// Due once a day when the user winds down — inside the window, as soon as they've moved on to leisure for a while;
    /// at the window's end regardless (for people who never do).
    static func isDue(now: Date, window: (from: Int, latest: Int)?, windingDown: Bool, lastDay: String?,
                      calendar: Calendar = .current) -> Bool {
        guard let window, lastDay != DailyGoal.dayKey(now, calendar: calendar) else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let m = c.hour! * 60 + c.minute!
        return m >= window.latest || (m >= window.from && windingDown)
    }

    static func parse(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, (0..<24).contains(p[0]), (0..<60).contains(p[1]) else { return nil }
        return (p[0], p[1])
    }
}
