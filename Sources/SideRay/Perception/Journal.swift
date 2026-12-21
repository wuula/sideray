import Foundation
import SQLite3

/// Text-only activity timeline (app / title / URL / focus snippet / one-line summary).
/// Never stores screenshots. Private moments are recorded as "[private]" with no details.
actor Journal {
    struct Entry: Sendable, Equatable {
        let id: Int64
        let ts: Date
        let app: String
        let bundleID: String
        let title: String?
        let url: String?
        let focus: String?
        let summary: String?
        let isPrivate: Bool
    }

    enum JournalError: Error { case open(String), prepare(String) }

    nonisolated(unsafe) private let db: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
            == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(handle)
            throw JournalError.open(msg)
        }
        db = handle
        sqlite3_busy_timeout(handle, 3000)
        let schema = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS timeline(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          ts REAL NOT NULL,
          app TEXT NOT NULL,
          bundle TEXT NOT NULL,
          title TEXT, url TEXT, focus TEXT, summary TEXT,
          private INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS timeline_ts ON timeline(ts);
        """
        guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else {
            throw JournalError.prepare(String(cString: sqlite3_errmsg(handle)))
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func record(_ ctx: ScreenContext, isPrivate: Bool, at date: Date = Date()) -> Int64? {
        let sql = "INSERT INTO timeline(ts, app, bundle, title, url, focus, private) VALUES (?,?,?,?,?,?,?)"
        return withStatement(sql) { st in
            sqlite3_bind_double(st, 1, date.timeIntervalSince1970)
            bind(st, 2, ctx.appName)
            bind(st, 3, ctx.bundleID)
            if isPrivate {
                bind(st, 4, "[private]")
                sqlite3_bind_null(st, 5)
                sqlite3_bind_null(st, 6)
            } else {
                bind(st, 4, ctx.windowTitle)
                bind(st, 5, ScreenContext.sanitizeURL(ctx.url))
                bind(st, 6, ScreenContext.truncate(ctx.focusedValue, 300))
            }
            sqlite3_bind_int(st, 7, isPrivate ? 1 : 0)
            return sqlite3_step(st) == SQLITE_DONE ? sqlite3_last_insert_rowid(db) : nil
        } ?? nil
    }

    func setSummary(_ id: Int64, _ text: String) {
        _ = withStatement("UPDATE timeline SET summary=? WHERE id=? AND private=0") { st in
            bind(st, 1, text)
            sqlite3_bind_int64(st, 2, id)
            return sqlite3_step(st)
        }
    }

    func recent(minutes: Double, now: Date = Date(), limit: Int = 200) -> [Entry] {
        let since = now.addingTimeInterval(-minutes * 60).timeIntervalSince1970
        let sql = """
        SELECT id, ts, app, bundle, title, url, focus, summary, private FROM timeline
        WHERE ts >= ? ORDER BY ts DESC LIMIT ?
        """
        let rows: [Entry]? = withStatement(sql) { st in
            sqlite3_bind_double(st, 1, since)
            sqlite3_bind_int(st, 2, Int32(limit))
            var out: [Entry] = []
            while sqlite3_step(st) == SQLITE_ROW {
                out.append(Entry(
                    id: sqlite3_column_int64(st, 0),
                    ts: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)),
                    app: text(st, 2) ?? "", bundleID: text(st, 3) ?? "",
                    title: text(st, 4), url: text(st, 5), focus: text(st, 6), summary: text(st, 7),
                    isPrivate: sqlite3_column_int(st, 8) != 0))
            }
            return out
        }
        return (rows ?? []).reversed() // chronological
    }

    @discardableResult
    func prune(olderThanDays days: Double, now: Date = Date()) -> Int {
        let cutoff = now.addingTimeInterval(-days * 86400).timeIntervalSince1970
        let n: Int? = withStatement("DELETE FROM timeline WHERE ts < ?") { st in
            sqlite3_bind_double(st, 1, cutoff)
            sqlite3_step(st)
            return Int(sqlite3_changes(db))
        }
        return n ?? 0
    }

    // MARK: helpers

    private func withStatement<T>(_ sql: String, _ body: (OpaquePointer) -> T) -> T? {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return nil }
        defer { sqlite3_finalize(st) }
        return body(st)
    }

    private func bind(_ st: OpaquePointer, _ i: Int32, _ s: String?) {
        if let s { sqlite3_bind_text(st, i, s, -1, Self.transient) } else { sqlite3_bind_null(st, i) }
    }

    private func text(_ st: OpaquePointer, _ i: Int32) -> String? {
        sqlite3_column_text(st, i).map { String(cString: $0) }
    }
}
