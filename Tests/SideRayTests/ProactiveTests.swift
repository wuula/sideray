import Foundation
import Testing
@testable import SideRay

// MARK: - InterruptGate

@Suite struct InterruptGateTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    typealias S = InterruptGate.Situation

    func gate(_ mutate: (inout InterruptConfig) -> Void = { _ in }) -> InterruptGate {
        var c = InterruptConfig()
        mutate(&c)
        return InterruptGate(config: c)
    }

    @Test func defaultsAllowMediumBlockLow() {
        let g = gate()
        #expect(g.evaluate(urgency: .medium, topic: "报错", situation: S(), now: t0) == .allow)
        #expect(!g.evaluate(urgency: .low, topic: "报错", situation: S(), now: t0).allowed)
    }

    @Test func hourlyBudget() {
        var g = gate { $0.maxPerHour = 2; $0.cooldownSeconds = 0 }
        g.recordSpoken(at: t0)
        g.recordSpoken(at: t0.addingTimeInterval(60))
        #expect(g.evaluate(urgency: .high, topic: "x", situation: S(), now: t0.addingTimeInterval(120)) == .block("hourly budget 2 used"))
        #expect(g.evaluate(urgency: .medium, topic: "x", situation: S(), now: t0.addingTimeInterval(3601)) == .allow)
    }

    @Test func unlimitedAndNoCooldown() {
        var g = gate { $0.maxPerHour = nil; $0.cooldownSeconds = 0 }
        for i in 0..<50 { g.recordSpoken(at: t0.addingTimeInterval(Double(i))) }
        #expect(g.evaluate(urgency: .medium, topic: "x", situation: S(), now: t0.addingTimeInterval(51)) == .allow)
    }

    @Test func cooldownBlocksButHighBypasses() {
        var g = gate()  // 300 s
        g.recordSpoken(at: t0)
        #expect(g.evaluate(urgency: .medium, topic: "x", situation: S(), now: t0.addingTimeInterval(100)) == .block("cooldown"))
        #expect(g.evaluate(urgency: .high, topic: "x", situation: S(), now: t0.addingTimeInterval(100)) == .allow)
        #expect(g.evaluate(urgency: .medium, topic: "x", situation: S(), now: t0.addingTimeInterval(301)) == .allow)
    }

    @Test func quietSituations() {
        let g = gate()
        #expect(g.evaluate(urgency: .medium, topic: "x", situation: S(isFullscreen: true), now: t0) == .block("fullscreen"))
        #expect(g.evaluate(urgency: .medium, topic: "x", situation: S(isTyping: true), now: t0) == .block("typing"))
        #expect(g.evaluate(urgency: .medium, topic: "x", situation: S(inMeeting: true), now: t0) == .block("in meeting"))
        #expect(g.evaluate(urgency: .high, topic: "x", situation: S(isFullscreen: true, inMeeting: true, isTyping: true), now: t0) == .allow)
        #expect(g.evaluate(urgency: .high, topic: "x", situation: S(userBusy: true), now: t0) == .block("user busy"))
        let off = gate { $0.quietWhenFullscreen = false; $0.quietWhenTyping = false }
        #expect(off.evaluate(urgency: .medium, topic: "x", situation: S(isFullscreen: true, isTyping: true), now: t0) == .allow)
    }

    @Test func dismissalsDoNotRaiseThresholdOnlyExplicitPaceDoes() {
        var g = gate()
        g.record(.dismissed, topic: "目标偏离", at: t0)
        g.record(.dismissed, topic: "目标偏离", at: t0)
        #expect(g.effectiveMinUrgency(topic: "目标偏离", now: t0) == .medium)
        #expect(g.evaluate(urgency: .medium, topic: "目标偏离", situation: S(), now: t0) == .allow)
        g.paceOffset = 1
        #expect(g.effectiveMinUrgency(topic: "目标偏离", now: t0) == .high)
        #expect(!g.evaluate(urgency: .medium, topic: "目标偏离", situation: S(), now: t0).allowed)
    }

    @Test func adaptiveOffStillRespectsExplicitPaceOffset() {
        var g = gate { $0.adaptiveThreshold = false }
        g.record(.accepted, topic: "t", at: t0)
        g.record(.accepted, topic: "t2", at: t0)
        #expect(g.effectiveMinUrgency(topic: "t", now: t0) == .medium)
        g.paceOffset = 1
        #expect(g.effectiveMinUrgency(topic: "t", now: t0) == .high)
    }

    @Test func mutedTopicBlockedForADayEvenIfHigh() {
        var g = gate()
        g.record(.muted, topic: "错别字", at: t0)
        #expect(g.evaluate(urgency: .high, topic: "错别字", situation: S(), now: t0.addingTimeInterval(3600)) == .block("topic muted: 错别字"))
        #expect(g.evaluate(urgency: .high, topic: "错别字", situation: S(), now: t0.addingTimeInterval(86401)).allowed)
    }

    @Test func couldAllowIsACheapPrecheck() {
        var g = gate { $0.maxPerHour = 1 }
        #expect(g.couldAllow(maxUrgency: .high, situation: S(), now: t0))
        g.recordSpoken(at: t0)
        #expect(!g.couldAllow(maxUrgency: .high, situation: S(), now: t0.addingTimeInterval(10)))
        #expect(!gate().couldAllow(maxUrgency: .high, situation: S(userBusy: true), now: t0))
    }
}

// MARK: - InterventionLog

@Suite struct InterventionLogTests {
    func makeLog() throws -> InterventionLog {
        try InterventionLog(url: FileManager.default.temporaryDirectory.appendingPathComponent("iv-\(UUID().uuidString).sqlite"))
    }

    func rec(speak: Bool, gate: String = "allowed", topic: String = "报错") -> InterventionLog.Record {
        .init(ts: Date(), trigger: "keyframe", app: "Terminal", context: "<ctx>", speak: speak, urgency: "medium",
              line: speak ? "第 3 行少了冒号" : "", topic: topic, reason: "r", gate: gate, latencyMs: 900, model: "m")
    }

    @Test func silentDecisionsAreSampled() async throws {
        let log = try makeLog()
        #expect(await log.record(rec(speak: false), silentRate: 0.05, roll: 0.5) == nil)
        #expect(await log.record(rec(speak: false), silentRate: 0.05, roll: 0.01) != nil)
        #expect(await log.record(rec(speak: true), silentRate: 0, roll: 0.99) != nil)
        #expect(await log.recent().count == 2)
    }

    @Test func reactionsAndStats() async throws {
        let log = try makeLog()
        let a = try #require(await log.record(rec(speak: true), silentRate: 0))
        let b = try #require(await log.record(rec(speak: true), silentRate: 0))
        _ = await log.record(rec(speak: true, gate: "blocked: cooldown"), silentRate: 0)
        await log.setReaction(a, .accepted)
        await log.setReaction(b, .dismissed)
        await log.setReaction(b, .ignored)            // a weaker reaction never overwrites a stronger one
        let s = await log.stats(since: Date().addingTimeInterval(-60))
        #expect(s == InterventionLog.Stats(decisions: 3, spoken: 2, accepted: 1, ignored: 0, dismissed: 1, muted: 0, blocked: 1))
        let rows = await log.recent()
        #expect(rows.first { $0.id == b }?.reaction == "dismissed")
        #expect(rows.allSatisfy { $0.context == "<ctx>" })
    }
}

// MARK: - Signals

@Suite struct ErrorRadarTests {
    @Test func appendedTextDetection() {
        #expect(ErrorRadar.appended(old: "", new: "anything") == "")             // first sight: history ignored
        #expect(ErrorRadar.appended(old: "$ ls\n", new: "$ ls\na.txt\n") == "a.txt\n")
        let old = String(repeating: "x", count: 50) + "\n$ make\n"
        let scrolled = String(old.dropFirst(30)) + "error: boom\n"                // scrollback trimmed at the top
        #expect(ErrorRadar.appended(old: old, new: scrolled) == "error: boom\n")
        #expect(ErrorRadar.appended(old: "completely different text here!!", new: "cleared screen") == "")
    }

    /// Terminal.app pads its text with a blank line per empty row; output uses those rows up.
    @Test func appendedIgnoresEmptyRowsAndRedrawnLastLine() {
        let rows = String(repeating: "\n", count: 24)
        let typed = "➜  /tmp/web npm install" + rows
        let failed = "➜  /tmp/web npm install\nnpm error code ERESOLVE\nnpm error peer react@\"^18\"\n➜  /tmp/web \n" + "\n\n"
        #expect(ErrorRadar.appended(old: typed, new: failed)
                == "npm error code ERESOLVE\nnpm error peer react@\"^18\"\n➜  /tmp/web\n")
        #expect(ErrorRadar.detect(ErrorRadar.appended(old: typed, new: failed), before: typed) != nil)
        // A spinner on the last line is overwritten by the output.
        let spinning = "➜  /tmp/web npm install\n⠙" + rows
        #expect(ErrorRadar.appended(old: spinning, new: failed).hasPrefix("npm error code ERESOLVE"))
        // Nothing new, just fewer empty rows reported.
        #expect(ErrorRadar.appended(old: "➜  /tmp/web" + rows, new: "➜  /tmp/web\n\n") == "")
    }

    @Test func detectsCommonErrors() {
        #expect(ErrorRadar.detect("$ python app.py\nTraceback (most recent call last):\n  File \"app.py\", line 3\nNameError: name 'x' is not defined\n") != nil)
        #expect(ErrorRadar.detect("zsh: command not found: pnpm") != nil)
        #expect(ErrorRadar.detect("npm error code ERESOLVE\nnpm error ERESOLVE unable to resolve dependency tree") != nil)  // npm ≥ 10
        #expect(ErrorRadar.detect(" ERR_PNPM_PEER_DEP_ISSUES  Unmet peer dependencies") != nil)
        #expect(ErrorRadar.detect("src/main.rs:4:5: error[E0425]: cannot find value") != nil)
        #expect(ErrorRadar.detect("npm ERR! code ERESOLVE") != nil)
        #expect(ErrorRadar.detect("Test Suite 'All tests' failed") != nil)
    }

    @Test func ignoresBenignLines() {
        #expect(ErrorRadar.detect("Build complete, 0 errors, 2 warnings") == nil)
        #expect(ErrorRadar.detect("✔ 69 tests passed, 0 failed") == nil)
        #expect(ErrorRadar.detect("$ git status\nnothing to commit, working tree clean") == nil)
    }

    @Test func promptLinesAreRecognized() {
        #expect(ErrorRadar.command(in: "$ grep -c ERROR app.log") == "grep -c ERROR app.log")
        #expect(ErrorRadar.command(in: "yue@MacBook-Pro web % npm run dev") == "npm run dev")
        #expect(ErrorRadar.command(in: "u@host:~/web$ tail -f log/dev.log") == "tail -f log/dev.log")
        #expect(ErrorRadar.command(in: "➜  web git:(main) ✗ rg panic") == "rg panic")
        #expect(ErrorRadar.command(in: "(venv) u@mbp tools % python3 fetch.py") == "python3 fetch.py")
        #expect(ErrorRadar.command(in: "❯ cargo build") == "cargo build")
        // Output, not prompts.
        #expect(ErrorRadar.command(in: "Error: listen EADDRINUSE: address already in use :::3000") == nil)
        #expect(ErrorRadar.command(in: "    x = a % b") == nil)
        #expect(ErrorRadar.command(in: "TypeError: unsupported operand type(s) for %: 'int'") == nil)
        #expect(ErrorRadar.command(in: "error: build 50 % done") == nil)          // error word in the prefix
    }

    @Test func viewerCommands() {
        for c in ["grep -rn ERROR logs/", "rg -i panic", "tail -f app.log", "cat app.log | grep ERROR", "git log --oneline",
                  "kubectl logs -f api-7d9", "docker logs web", "docker compose logs -f", "cd logs && grep ERROR app.log",
                  "sudo journalctl -u nginx", "LC_ALL=C grep -c ERROR x.log", "/usr/bin/grep ERROR x"] {
            #expect(ErrorRadar.isViewer(c), "\(c)")
        }
        for c in ["npm test 2>&1 | tail -20", "make 2>&1 | grep error", "git push origin main", "python3 fetch.py",
                  "grep ERROR x.log && npm run deploy", "cd web", "ls", ""] {
            #expect(!ErrorRadar.isViewer(c), "\(c)")
        }
    }

    @Test func errorsInViewedTextDontCount() {
        // Searching logs for errors: the user is looking at them, nothing failed.
        let grep = "$ grep -c ERROR logs/app.log\n37\n$ grep ERROR logs/app.log | head -3\n09:12:03 ERROR [pay] upstream timeout\n09:12:05 ERROR [pay] upstream timeout"
        #expect(ErrorRadar.detect(grep) == nil)
        // The command line itself isn't output.
        #expect(ErrorRadar.detect("$ rg 'Traceback|Error:' src/") == nil)
        // Streaming `tail -f`: the command line is only in the earlier text.
        #expect(ErrorRadar.detect("10:01 ERROR db timeout\n", before: "u@h ~ % tail -f /var/log/app.log\n10:00 INFO ok\n") == nil)
        // …but a real failure after the log viewing still counts.
        let after = "$ tail -3 app.log\n10:00 ERROR old\n$ npm run build\nnpm ERR! Missing script: \"build\""
        let snip = ErrorRadar.detect(after)
        #expect(snip?.contains("Missing script") == true)
        #expect(ErrorRadar.detect("npm ERR! code ELIFECYCLE\n", before: "$ npm test 2>&1 | tail -5\n") != nil)
        // Piping a build into grep still reports the build's errors.
        #expect(ErrorRadar.detect("$ make 2>&1 | grep error\nmain.c:4:5: error: expected ';'") != nil)
    }

    @Test func snippetEndsNearLastErrorAndIsBounded() throws {
        let lines = (0..<40).map { "line \($0)" } + ["fatal: not a git repository"] + ["after"]
        let snip = try #require(ErrorRadar.detect(lines.joined(separator: "\n")))
        #expect(snip.hasSuffix("after"))
        #expect(snip.split(separator: "\n").count <= 15)
    }

    @Test func appliesToTerminalsAndIDEs() {
        #expect(ErrorRadar.appliesTo("com.apple.Terminal") && ErrorRadar.wantsTail("com.googlecode.iterm2"))
        #expect(ErrorRadar.appliesTo("com.jetbrains.pycharm") && !ErrorRadar.wantsTail("com.microsoft.VSCode"))
        #expect(!ErrorRadar.appliesTo("com.google.Chrome"))
    }
}

@Suite struct SendGuardTests {
    func ctx(_ bundle: String, role: String = "AXTextArea", value: String?, title: String? = nil) -> ScreenContext {
        var c = ScreenContext(); c.bundleID = bundle; c.focusedRole = role; c.focusedValue = value; c.windowTitle = title
        return c
    }

    @Test func composeInMessagingAndMail() {
        #expect(SendGuard.isCompose(ctx("com.tencent.xinWeChat", value: "王总，合同我明天发您确认一下哈")))
        #expect(SendGuard.isCompose(ctx("com.apple.mail", value: "Hi team, the deadline is Friday the 31st.")))
        #expect(SendGuard.isCompose(ctx("com.microsoft.VSCode", value: "fix: handle nil config on startup", title: "COMMIT_EDITMSG — repo")))
    }

    @Test func notCompose() {
        #expect(!SendGuard.isCompose(ctx("com.tencent.xinWeChat", value: "好的")))                     // too short
        #expect(!SendGuard.isCompose(ctx("com.tencent.xinWeChat", role: "AXStaticText", value: "很长的一段聊天记录内容内容")))
        #expect(!SendGuard.isCompose(ctx("com.apple.TextEdit", value: "a long document paragraph here")))
    }
}

@Suite struct MeetingDetectorTests {
    @Test func detectsAppsAndTitles() {
        var c = ScreenContext(); c.bundleID = "us.zoom.xos"
        #expect(MeetingDetector.inMeeting(c))
        c.bundleID = "com.google.Chrome"; c.windowTitle = "Weekly sync - Google Meet"
        #expect(MeetingDetector.inMeeting(c))
        c.windowTitle = "GitHub"
        #expect(!MeetingDetector.inMeeting(c))
    }
}

// MARK: - Watcher decision + policy

@Suite struct WatcherDecisionTests {
    @Test func parsesCleanJSON() throws {
        let d = try #require(WatcherDecision.parse(#"{"speak":true,"urgency":"high","line":"rm -rf 后面多了个空格","topic":"危险命令","reason":"r","needsDeepLook":false}"#))
        #expect(d.speak && d.urgency == .high && d.topic == "危险命令")
    }

    @Test func toleratesFencesProseAndStringBools() throws {
        let raw = "好的，判断如下：\n```json\n{\"speak\": \"true\", \"urgency\": \"MEDIUM\", \"line\": \"第 12 行拼错了 recieve\"}\n```"
        let d = try #require(WatcherDecision.parse(raw))
        #expect(d.speak && d.urgency == .medium && d.topic == "其他" && !d.needsDeepLook)
    }

    @Test func speakWithoutLineIsSilent() throws {
        let d = try #require(WatcherDecision.parse(#"{"speak":true,"urgency":"high","line":"  "}"#))
        #expect(!d.speak)
    }

    @Test func garbageIsNil() {
        #expect(WatcherDecision.parse("I think you should rest.") == nil)
    }
}

@Suite struct WatcherPolicyTests {
    func call(_ t: WatchTrigger, paused: Bool = false, privacy: Bool = false, idle: Double = 5, inFlight: Bool = false,
              since: Double = 100, gate: Bool = true) -> String? {
        WatcherPolicy.shouldCall(t, enabled: true, paused: paused, privacyBlocked: privacy, idleSeconds: idle,
                                 idleStop: 120, inFlight: inFlight, sinceLastCall: since, minInterval: 20, gateCouldAllow: gate)
    }

    @Test func normalTriggers() {
        #expect(call(.keyframe) == nil)
        #expect(call(.keyframe, since: 5) == "min interval")
        #expect(call(.heartbeat, idle: 300) == "user idle")
        #expect(call(.keyframe, privacy: true) == "privacy")
        #expect(call(.keyframe, paused: true) == "paused")
        #expect(call(.keyframe, gate: false) == "gate closed")
        #expect(call(.keyframe, inFlight: true) == "in flight")
    }

    @Test func priorityTriggersBypassCostGuard() {
        #expect(call(.errorText("boom"), since: 1) == nil)
        #expect(call(.preSend("hi"), idle: 300) == nil)
        #expect(call(.errorText("boom"), privacy: true) == "privacy")             // never bypasses privacy
    }

    @Test func tipsSkipTheCallIntervalButNotTheRest() {
        #expect(call(.tip(.pause(app: "Xcode")), since: 2) == nil)
        #expect(call(.tip(.stuck), inFlight: true) == "in flight")
        #expect(call(.tip(.stuck), gate: false) == "gate closed")
        #expect(call(.tip(.stuck), idle: 300) == "user idle")
    }

    @Test func silentBackoffSlowsRoutineScreenTriggersOnly() {
        #expect(WatcherPolicy.effectiveMinInterval(for: .keyframe, base: 10, consecutiveSilents: 0) == 10)
        #expect(WatcherPolicy.effectiveMinInterval(for: .keyframe, base: 10, consecutiveSilents: 1) == 10)
        #expect(WatcherPolicy.effectiveMinInterval(for: .keyframe, base: 10, consecutiveSilents: 3) == 30)
        #expect(WatcherPolicy.effectiveMinInterval(for: .keyframe, base: 10, consecutiveSilents: 10) == 60)
        #expect(WatcherPolicy.effectiveMinInterval(for: .appSettled, base: 10, consecutiveSilents: 4) == 40)
        #expect(WatcherPolicy.effectiveMinInterval(for: .heartbeat, base: 10, consecutiveSilents: 6) == 10)
        #expect(WatcherPolicy.effectiveMinInterval(for: .chat(.ambient), base: 10, consecutiveSilents: 6) == 10)
        #expect(WatcherPolicy.shouldCall(.keyframe, enabled: true, paused: false, privacyBlocked: false,
                                         idleSeconds: 5, idleStop: 120, inFlight: false, sinceLastCall: 25,
                                         minInterval: 10, gateCouldAllow: true, consecutiveSilents: 4) == "min interval")
        #expect(WatcherPolicy.shouldCall(.keyframe, enabled: true, paused: false, privacyBlocked: false,
                                         idleSeconds: 5, idleStop: 120, inFlight: false, sinceLastCall: 45,
                                         minInterval: 10, gateCouldAllow: true, consecutiveSilents: 4) == nil)
        #expect(WatcherPolicy.shouldCall(.errorText("boom"), enabled: true, paused: false, privacyBlocked: false,
                                         idleSeconds: 5, idleStop: 120, inFlight: false, sinceLastCall: 1,
                                         minInterval: 10, gateCouldAllow: true, consecutiveSilents: 6) == nil)
    }

    @Test func userMessageIncludesTriggerAndRecentRemarks() {
        let now = Date()
        let r = WatcherPolicy.RecentRemark(id: 1, line: "先别提交", topic: "提交", urgency: .medium,
                                           reaction: "dismissed", at: now.addingTimeInterval(-130))
        let m = WatcherPolicy.userMessage(trigger: .errorText("NameError: x"), context: "<屏幕信息>…</屏幕信息>",
                                          recentRemarks: [r], now: now)
        #expect(m.contains("NameError: x") && m.contains("#1 · 2 分钟前 · dismissed：先别提交") && m.hasSuffix("只输出 JSON。"))
        #expect(!m.contains("[上一条提醒]"))
    }
}

// MARK: - Daily goal, review, persona

@Suite struct DailyGoalTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return c }

    func at(_ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: h))! }

    @Test func asksOncePerDayAfterFive() {
        #expect(!DailyGoal.shouldAsk(now: at(4), lastAskedDay: nil, goalWrittenToday: false, calendar: cal))
        #expect(DailyGoal.shouldAsk(now: at(9), lastAskedDay: "2026-12-14", goalWrittenToday: false, calendar: cal))
        #expect(!DailyGoal.shouldAsk(now: at(9), lastAskedDay: "2026-12-15", goalWrittenToday: false, calendar: cal))
        #expect(!DailyGoal.shouldAsk(now: at(9), lastAskedDay: nil, goalWrittenToday: true, calendar: cal))
    }

    @Test func personaIncludesOnlyTodaysGoalAndOverrides() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mem-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let today = dir.appendingPathComponent("today.md")
        try Data("- 交周报".utf8).write(to: today)
        try Data("- 不要提醒喝水".utf8).write(to: dir.appendingPathComponent("persona-overrides.md"))
        #expect(Persona.system(memoryDir: dir).contains("交周报"))
        #expect(Persona.system(memoryDir: dir).contains("不要提醒喝水"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86400)], ofItemAtPath: today.path)
        #expect(!Persona.system(memoryDir: dir).contains("交周报"))      // yesterday's goal is stale
    }
}

@Suite struct ReviewTests {
    @Test func muteCommands() {
        #expect(Review.isMuteCommand("闭嘴"))
        #expect(Review.isMuteCommand("别说了！"))
        #expect(Review.isMuteCommand("Shut up."))
        #expect(!Review.isMuteCommand("帮我看看为什么别说了这个函数报错"))   // long sentence, not a command
    }

    @Test func parsesSuggestions() throws {
        let raw = """
        ```json
        {"summary":"报错提醒很有用，目标偏离提醒太频繁。",
         "suggestions":[{"text":"降低目标偏离提醒","rule":"目标偏离只在持续 30 分钟以上时提醒","maxPerHour":null,"cooldownSeconds":600,"minUrgency":null},
                        {"text":"不限次数","rule":"","maxPerHour":"unlimited","cooldownSeconds":null,"minUrgency":"high"},
                        {"text":"c"},{"text":"d"}]}
        ```
        """
        let p = try #require(Review.parse(raw))
        #expect(p.summary.contains("报错"))
        #expect(p.suggestions.count == 3)
        #expect(p.suggestions[0].rule == "目标偏离只在持续 30 分钟以上时提醒" && p.suggestions[0].cooldownSeconds == 600)
        #expect(p.suggestions[0].maxPerHour == nil)                  // null = don't change
        #expect(p.suggestions[1].rule == nil && p.suggestions[1].minUrgency == .high)
        if case .some(.none) = p.suggestions[1].maxPerHour {} else { Issue.record("unlimited should map to .some(nil)") }
    }

    @Test @MainActor func applyWritesRulesAndConfig() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var unlimited = Review.Suggestion(text: "a", rule: "只在真的出错时开口")
        unlimited.maxPerHour = .some(nil)
        unlimited.cooldownSeconds = 60
        try Review.apply([unlimited], configStore: store, memoryDir: dir)
        #expect(store.config.interrupt.maxPerHour == nil && store.config.interrupt.cooldownSeconds == 60)
        let saved = try ConfigCodec.decode(Data(contentsOf: dir.appendingPathComponent("config.json")))
        #expect(saved.interrupt.maxPerHour == nil)
        let rules = try String(contentsOf: dir.appendingPathComponent("persona-overrides.md"), encoding: .utf8)
        #expect(rules.contains("只在真的出错时开口"))
    }
}

@Suite struct WatcherStreamParserTests {
    /// Feeds `json` in tiny chunks; returns the first decisive state and how much of the text was consumed.
    func run(_ json: String, chunk: Int = 3) -> (WatcherStreamParser.State, Int) {
        var p = WatcherStreamParser()
        var i = json.startIndex
        while i < json.endIndex {
            let j = json.index(i, offsetBy: chunk, limitedBy: json.endIndex) ?? json.endIndex
            let st = p.feed(String(json[i..<j]))
            if st != .undecided { return (st, json.distance(from: json.startIndex, to: j)) }
            i = j
        }
        return (.undecided, json.count)
    }

    @Test func silentStopsEarly() {
        let json = #"{"speak": false, "needsDeepLook": false, "urgency": "low", "topic": "", "line": "", "reason": "屏幕上是普通的文档编辑，没有错误，也没有偏离目标，不需要打扰。"}"#
        let (st, used) = run(json)
        #expect(st == .silent)
        #expect(used < json.count / 2)                       // didn't wait for the reason
    }

    @Test func remarkStopsAtEndOfLineWithEscapes() {
        let json = #"{"speak":true,"needsDeepLook":false,"urgency":"high","topic":"危险命令","line":"别跑 rm -rf \"$DIR\"/，DIR 是空的","reason":"变量为空时会删到根目录"}"#
        let (st, used) = run(json)
        guard case .remark(let d) = st else { Issue.record("expected remark, got \(st)"); return }
        #expect(d.line == #"别跑 rm -rf "$DIR"/，DIR 是空的"#)
        #expect(d.urgency == .high && d.topic == "危险命令" && !d.needsDeepLook)
        #expect(used < json.count)                           // stopped before the reason finished
    }

    @Test func deepLookWaitsForFullAnswer() {
        let json = #"{"speak":false,"needsDeepLook":true,"urgency":"low","topic":"","line":"","reason":"看不清"}"#
        #expect(run(json).0 == .undecided)                   // caller falls back to full parse + escalation
        #expect(WatcherDecision.parse(json)?.needsDeepLook == true)
    }

    @Test func speakWithoutClosedLineIsUndecided() {
        var p = WatcherStreamParser()
        #expect(p.feed(#"{"speak":true,"needsDeepLook":false,"urgency":"medium","topic":"报错","line":"第 14 行把 int"#) == .undecided)
        if case .remark(let d) = p.feed(#" 和 str 相加了","reason":"x"}"#) {
            #expect(d.line == "第 14 行把 int 和 str 相加了")
        } else { Issue.record("expected remark") }
    }

    @Test func emptyLineMeansSilentAndOrderDoesNotMatter() {
        #expect(run(#"{"needsDeepLook":false,"line":"","speak":true}"#).0 == .silent)
        let out = run(#"{"line":"日期写错了","topic":"日期","urgency":"high","needsDeepLook":false,"speak":true}"#).0
        if case .remark(let d) = out { #expect(d.line == "日期写错了" && d.urgency == .high) } else { Issue.record("expected remark") }
    }

    @Test func toleratesFencesAndStringBooleans() {
        let out = run("```json\n{\"speak\": \"false\", \"needsDeepLook\": \"false\"}\n```").0
        #expect(out == .silent)
    }
}
