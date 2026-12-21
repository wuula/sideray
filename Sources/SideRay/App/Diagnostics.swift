import AppKit
import Foundation

/// Builds a privacy-safe diagnostic report (redacting API keys, auth headers, env secrets,
/// URL credentials/queries, screen content, memory facts, and chat history) for troubleshooting & GitHub issues.
enum Diagnostics {
    static func buildReport(
        config: SideRayConfig,
        observations: [Watcher.Observation],
        mcpStatus: [String: String],
        permissions: [PermissionKind: Bool],
        usageToday: UsageTracker.DayUsage,
        usageWeek: UsageTracker.DayUsage,
        metricsURL: URL = Paths.logsDir.appendingPathComponent("metrics.jsonl")
    ) -> String {
        var sections: [String] = []
        let now = ISO8601DateFormatter().string(from: Date())
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let version = UpdateChecker.currentVersion
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "-"
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif

        let isBundle = Bundle.main.bundleURL.pathExtension == "app"
        sections.append("""
        === SideRay Diagnostics ===
        Generated: \(now)
        App: \(version) (build \(build)) · bundle=\(isBundle)
        OS: \(os) (\(arch))
        """)

        let permLines = PermissionKind.allCases.map { k in
            "  \(String(describing: k)): \(permissions[k] == true ? "granted" : "missing")"
        }.joined(separator: "\n")
        sections.append("=== Permissions ===\n\(permLines)")

        sections.append("""
        === Usage ===
        Today: calls=\(usageToday.calls) (watcher=\(usageToday.watcherCalls), chat=\(usageToday.chatCalls)), in=\(usageToday.inputTokens), out=\(usageToday.outputTokens), cache_read=\(usageToday.cacheReadTokens), reasoning=\(usageToday.reasoningTokens)
        Last 7d: calls=\(usageWeek.calls) (watcher=\(usageWeek.watcherCalls), chat=\(usageWeek.chatCalls)), in=\(usageWeek.inputTokens), out=\(usageWeek.outputTokens)
        Caps: maxDailyCalls=\(config.watcher.maxDailyCalls), maxDailyTokens=\(config.watcher.maxDailyTokens)
        """)

        let outages = ProviderHealth.shared.outages()
        let outageText = outages.isEmpty ? "  (none)" : outages.sorted { $0.key < $1.key }.map { "  \($0.key): \(sanitizeLine($0.value))" }.joined(separator: "\n")
        sections.append("=== Provider Outages ===\n\(outageText)")

        let mcpText = mcpStatus.isEmpty ? "  (none)" : mcpStatus.sorted { $0.key < $1.key }.map { "  \($0.key): \(sanitizeLine($0.value))" }.joined(separator: "\n")
        sections.append("=== MCP Status ===\n\(mcpText)")

        sections.append("=== Sanitized Config ===\n\(sanitizedConfigJSON(config))")

        let obsLines = observations.prefix(20).map { o in
            let ms = o.latencyMs.map { "\($0)ms" } ?? "-"
            let t = ISO8601DateFormatter().string(from: o.ts)
            return "  [\(t)] \(o.outcome.rawValue) trigger=\(o.trigger) app=\(o.app) latency=\(ms)"
        }
        sections.append("=== Recent Observations (metadata only) ===\n" + (obsLines.isEmpty ? "  (none)" : obsLines.joined(separator: "\n")))

        let metricsLines = readMetricsTail(url: metricsURL, maxLines: 120)
        sections.append("=== Recent Metrics Tail ===\n" + (metricsLines.isEmpty ? "  (none)" : metricsLines.joined(separator: "\n")))

        return sections.joined(separator: "\n\n") + "\n"
    }

    static func sanitizedConfigJSON(_ config: SideRayConfig) -> String {
        var copy = config
        for (name, var p) in copy.providers {
            if let u = p.baseURL { p.baseURL = sanitizeURL(u) }
            if let h = p.headers, !h.isEmpty {
                p.headers = Dictionary(uniqueKeysWithValues: h.keys.map { ($0, "<redacted>") })
            }
            copy.providers[name] = p
        }
        for (name, var s) in copy.mcpServers {
            if let u = s.url { s.url = sanitizeURL(u) }
            if let a = s.args, !a.isEmpty { s.args = sanitizeArgs(a) }
            if let h = s.headers, !h.isEmpty {
                s.headers = Dictionary(uniqueKeysWithValues: h.keys.map { ($0, "<redacted>") })
            }
            if let e = s.env, !e.isEmpty {
                s.env = Dictionary(uniqueKeysWithValues: e.keys.map { ($0, "<redacted>") })
            }
            copy.mcpServers[name] = s
        }
        guard let data = try? ConfigCodec.encode(copy) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Strips userinfo and query parameters (which may carry tokens) while preserving scheme/host/port/path.
    static func sanitizeURL(_ raw: String) -> String {
        guard var comps = URLComponents(string: raw) else { return "<invalid-url>" }
        comps.user = nil
        comps.password = nil
        if comps.query != nil { comps.query = "redacted" }
        return comps.string ?? raw
    }

    /// Redacts secret flags, inline KEY=VALUE credentials, and URL credentials/queries inside CLI args.
    static func sanitizeArgs(_ args: [String]) -> [String] {
        let secretFlag = try? NSRegularExpression(pattern: #"(?i)^--?.*(key|token|secret|pass|pwd|auth|cred|cookie)"#)
        var out: [String] = []
        var redactNext = false
        for raw in args {
            if redactNext {
                out.append("<redacted>")
                redactNext = false
                continue
            }
            if let eq = raw.firstIndex(of: "=") {
                let lhs = String(raw[..<eq])
                let range = NSRange(lhs.startIndex..., in: lhs)
                if secretFlag?.firstMatch(in: lhs, range: range) != nil ||
                    lhs.range(of: #"(?i)(key|token|secret|pass|auth|cred)"#, options: .regularExpression) != nil {
                    out.append("\(lhs)=<redacted>")
                    continue
                }
            }
            let range = NSRange(raw.startIndex..., in: raw)
            if secretFlag?.firstMatch(in: raw, range: range) != nil {
                out.append(raw)
                redactNext = true
                continue
            }
            if raw.hasPrefix("http://") || raw.hasPrefix("https://") || raw.contains("://") {
                out.append(sanitizeURL(raw))
                continue
            }
            out.append(sanitizeLine(raw))
        }
        return out
    }

    static func sanitizeLine(_ line: String) -> String {
        var s = line
        let patterns = [
            #"(?i)((?:Bearer|Basic)\s+)[A-Za-z0-9._\-+/=]+"#,
            #"(?i)(sk-[A-Za-z0-9_\-]{8,})"#,
            #"(?i)(AIza[A-Za-z0-9_\-]{12,})"#,
            #"(?:gh[pousr]_[A-Za-z0-9_]{16,}|github_pat_[A-Za-z0-9_]{16,}|xox[baprs]-[A-Za-z0-9\-]{10,})"#,
            #"(?i)("?(?:api[_-]?key|authorization|token|secret|password)"?\s*[:=]\s*"?)([^",\s\}]+)"#,
        ]
        for (idx, p) in patterns.enumerated() {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let range = NSRange(s.startIndex..., in: s)
            let template = (idx == 0 || idx == 4) ? "$1<redacted>" : "<redacted>"
            s = re.stringByReplacingMatches(in: s, range: range, withTemplate: template)
        }
        return s
    }

    /// Sanitizes one metrics JSONL line: drops/masks sensitive fields (window titles, learned site keys, topics)
    /// and runs secret redaction so exported diagnostics are safe for public GitHub issues.
    static func sanitizeMetricsLine(_ line: String) -> String {
        if let data = line.data(using: .utf8),
           var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if obj["title"] != nil { obj["title"] = "<redacted>" }
            if let ev = obj["event"] as? String {
                if ev == "leisure_learn", obj["key"] != nil { obj["key"] = "<redacted>" }
                if (ev == "frame_skipped" || ev == "watcher_skip"), let r = obj["reason"] as? String, r.contains("sensitive") {
                    obj["reason"] = "privacy: <redacted>"
                }
                if ev == "watcher" || ev == "reaction" || ev == "share_delivered" || ev == "share_reaction" {
                    if obj["topic"] != nil { obj["topic"] = "<redacted>" }
                }
            }
            if let out = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) {
                return sanitizeLine(String(decoding: out, as: UTF8.self))
            }
        }
        return sanitizeLine(line)
    }

    private static func readMetricsTail(url: URL, maxLines: Int) -> [String] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        let tailBytes: UInt64 = 64 * 1024
        let size = (try? fh.seekToEnd()) ?? 0
        if size > tailBytes {
            try? fh.seek(toOffset: size - tailBytes)
        } else {
            try? fh.seek(toOffset: 0)
        }
        guard let data = try? fh.readToEnd(), !data.isEmpty else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if size > tailBytes && !lines.isEmpty { lines.removeFirst() }   // drop partial leading line
        return lines.suffix(maxLines).map { sanitizeMetricsLine(String($0)) }
    }

    @MainActor
    @discardableResult
    static func saveWithPanel(report: String) -> URL? {
        let panel = NSSavePanel()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        panel.nameFieldStringValue = "sideray-diagnostics-\(fmt.string(from: Date())).txt"
        panel.title = L10n.s("导出脱敏诊断报告", "Export Sanitized Diagnostics")
        panel.message = L10n.s("已自动移除 API Key、鉴权头、聊天记录与屏幕内容，可直接附在 GitHub Issue 里。",
                               "API keys, auth headers, chat messages, and screen contents are excluded — safe to attach to a GitHub issue.")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try Data(report.utf8).write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return url
        } catch {
            Log.app.error("diagnostics export failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
