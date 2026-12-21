import Foundation
import SQLite3

/// Every watcher decision worth keeping: what it saw (text context only — never images),
/// what it wanted to say, what the gate decided, and how the user reacted.
/// Feeds the review ("复盘"), the adaptive gate on startup, and offline replay.
actor InterventionLog {
    struct Record: Sendable, Equatable {
        var id: Int64 = 0
        var ts: Date
        var trigger: String
        var app: String
        var context: String
        var speak: Bool
        var urgency: String?
        var line: String?
        var topic: String?
        var reason: String?
        var gate: String            // "allowed" | "blocked: …"
        var reaction: String?
        var latencyMs: Int
        var model: String
    }

    struct Stats: Sendable, Equatable {
        var decisions = 0, spoken = 0, accepted = 0, ignored = 0, dismissed = 0, muted = 0, blocked = 0
    }

    nonisolated(unsafe) private let db: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var h: OpaquePointer?
        guard sqlite3_open_v2(url.path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let h else { throw Journal.JournalError.open("interventions") }
        db = h
        sqlite3_busy_timeout(h, 3000)
        let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS interventions(
          id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL, trigger TEXT NOT NULL, app TEXT,
          context TEXT, speak INTEGER NOT NULL, urgency TEXT, line TEXT, topic TEXT, reason TEXT,
          gate TEXT, reaction TEXT, reaction_ts REAL, latency_ms INTEGER, model TEXT);
        CREATE INDEX IF NOT EXISTS interventions_ts ON interventions(ts);
        """
        guard sqlite3_exec(h, schema, nil, nil, nil) == SQLITE_OK else {
            throw Journal.JournalError.prepare(String(cString: sqlite3_errmsg(h)))
        }
    }

    deinit { sqlite3_close(db) }

    /// Silent decisions are sampled (`silentRate`); spoken or gate-blocked "speak" decisions are always kept.
    @discardableResult
    func record(_ r: Record, silentRate: Double, roll: Double = .random(in: 0..<1)) -> Int64? {
        if !r.speak && roll >= silentRate { return nil }
        var st: OpaquePointer?
        let sql = """
        INSERT INTO interventions(ts,trigger,app,context,speak,urgency,line,topic,reason,gate,latency_ms,model)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
        """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return nil }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_double(st, 1, r.ts.timeIntervalSince1970)
        bind(st, 2, r.trigger); bind(st, 3, r.app); bind(st, 4, r.context)
        sqlite3_bind_int(st, 5, r.speak ? 1 : 0)
        bind(st, 6, r.urgency); bind(st, 7, r.line); bind(st, 8, r.topic); bind(st, 9, r.reason)
        bind(st, 10, r.gate)
        sqlite3_bind_int(st, 11, Int32(r.latencyMs))
        bind(st, 12, r.model)
        return sqlite3_step(st) == SQLITE_DONE ? sqlite3_last_insert_rowid(db) : nil
    }

    /// Sets the reaction unless a stronger one is already recorded (see `Reaction.rank`).
    func setReaction(_ id: Int64, _ reaction: Reaction, at: Date = Date()) {
        let current = withStatementText("SELECT reaction FROM interventions WHERE id=\(id)")
        guard reaction.outranks(current.flatMap(Reaction.init(rawValue:))) else { return }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE interventions SET reaction=?, reaction_ts=? WHERE id=?",
                                 -1, &st, nil) == SQLITE_OK, let st else { return }
        defer { sqlite3_finalize(st) }
        bind(st, 1, reaction.rawValue)
        sqlite3_bind_double(st, 2, at.timeIntervalSince1970)
        sqlite3_bind_int64(st, 3, id)
        sqlite3_step(st)
    }

    private func withStatementText(_ sql: String) -> String? {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return nil }
        defer { sqlite3_finalize(st) }
        return sqlite3_step(st) == SQLITE_ROW ? text(st, 0) : nil
    }

    func recent(limit: Int = 200, since: Date? = nil) -> [Record] {
        var st: OpaquePointer?
        let sql = """
        SELECT id,ts,trigger,app,context,speak,urgency,line,topic,reason,gate,reaction,latency_ms,model
        FROM interventions WHERE ts >= ? ORDER BY ts DESC LIMIT ?
        """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return [] }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_double(st, 1, since?.timeIntervalSince1970 ?? 0)
        sqlite3_bind_int(st, 2, Int32(limit))
        var out: [Record] = []
        while sqlite3_step(st) == SQLITE_ROW {
            out.append(Record(
                id: sqlite3_column_int64(st, 0), ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)),
                trigger: text(st, 2) ?? "", app: text(st, 3) ?? "", context: text(st, 4) ?? "",
                speak: sqlite3_column_int(st, 5) != 0, urgency: text(st, 6), line: text(st, 7),
                topic: text(st, 8), reason: text(st, 9), gate: text(st, 10) ?? "", reaction: text(st, 11),
                latencyMs: Int(sqlite3_column_int(st, 12)), model: text(st, 13) ?? ""))
        }
        return out.reversed()
    }

    /// `chat`: nil = everything, true = only small talk (friend mode), false = only reminders.
    func stats(since: Date, chat: Bool? = nil) -> Stats {
        var s = Stats()
        for r in recent(limit: 100_000, since: since) where chat == nil || WatchTrigger.isChatName(r.trigger) == chat {
            s.decisions += 1
            if r.speak && r.gate == "allowed" { s.spoken += 1 }
            if r.speak && r.gate != "allowed" { s.blocked += 1 }
            switch r.reaction.flatMap(Reaction.init(rawValue:)) {
            case .accepted: s.accepted += 1
            case .ignored: s.ignored += 1
            case .dismissed: s.dismissed += 1
            case .muted: s.muted += 1
            case nil: break
            }
        }
        return s
    }

    @discardableResult
    func prune(olderThanDays days: Double, now: Date = Date()) -> Int {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM interventions WHERE ts < ?", -1, &st, nil) == SQLITE_OK, let st else { return 0 }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_double(st, 1, now.addingTimeInterval(-days * 86400).timeIntervalSince1970)
        sqlite3_step(st)
        return Int(sqlite3_changes(db))
    }

    private func bind(_ st: OpaquePointer, _ i: Int32, _ s: String?) {
        if let s { sqlite3_bind_text(st, i, s, -1, Self.transient) } else { sqlite3_bind_null(st, i) }
    }

    private func text(_ st: OpaquePointer, _ i: Int32) -> String? {
        sqlite3_column_text(st, i).map { String(cString: $0) }
    }
}
