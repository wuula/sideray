import Foundation

/// What the activity log says about the user's days — so nothing about their schedule has to be a setting:
/// when they usually call it a night (late = captions only, half the small-talk pace), when work usually ends
/// (the daily debrief), and whether they write code (tips switch themselves on). Pure; recomputed once a day from
/// the journal by `PerceptionHub` (no timers of its own).
struct UsageProfile: Equatable, Sendable {
    /// Minutes after midnight when "late at night" starts (half an hour before their usual last activity).
    var nightStart: Int
    /// Minutes after midnight when the night ends (their usual first activity).
    var morning: Int
    /// Usual time the last work (non-leisure) activity of the day happens, minutes after midnight; nil = unknown.
    var workEnd: Int?
    /// Logical days (05:00–05:00) of history behind these numbers.
    var days: Int
    /// Spent real time in IDEs / terminals on several days this week.
    var isDeveloper: Bool

    static let fallback = UsageProfile(nightStart: 23 * 60, morning: 8 * 60, workEnd: nil, days: 0, isDeveloper: false)
    /// A "day" runs 05:00–05:00, so a 1 a.m. session still belongs to the evening before.
    static let dayStartsAt = 5 * 60
    static let minDays = 3
    static let developerSeconds: TimeInterval = 2 * 3600
    static let developerDays = 2

    /// Late at night by this user's own clock.
    func isNight(_ now: Date, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return nightStart < morning ? (m >= nightStart && m < morning) : (m >= nightStart || m < morning)
    }

    /// From journal rows (any order). `isLeisure` says which rows are downtime (for the end of work).
    /// Today's unfinished logical day is left out.
    static func compute(_ entries: [Journal.Entry], now: Date = Date(), calendar: Calendar = .current,
                        isLeisure: (Journal.Entry) -> Bool) -> UsageProfile {
        let rows = entries.sorted { $0.ts < $1.ts }
        let today = logicalDay(now, calendar: calendar)
        var first: [String: Int] = [:], last: [String: Int] = [:], lastWork: [String: Int] = [:]
        var codeTime: [String: TimeInterval] = [:]
        for (i, e) in rows.enumerated() {
            let day = logicalDay(e.ts, calendar: calendar)
            let m = minutesIntoDay(e.ts, calendar: calendar)
            if day != today {
                first[day] = min(first[day] ?? .max, m)
                last[day] = max(last[day] ?? .min, m)
                if !e.isPrivate, !isLeisure(e) { lastWork[day] = max(lastWork[day] ?? .min, m) }
            }
            if ErrorRadar.appliesTo(e.bundleID) {
                let next = i + 1 < rows.count ? rows[i + 1].ts : now
                codeTime[day, default: 0] += min(max(0, next.timeIntervalSince(e.ts)), 15 * 60)
            }
        }
        let codeDays = codeTime.values.filter { $0 >= 10 * 60 }.count
        let isDev = codeTime.values.reduce(0, +) >= developerSeconds && codeDays >= developerDays
        guard last.count >= minDays else {
            var p = fallback
            p.isDeveloper = isDev
            p.days = last.count
            return p
        }
        // Medians in "minutes since 05:00", clamped to sane ranges, then back to clock time.
        let end = min(max(median(Array(last.values)) - 30, 16 * 60), 22 * 60)        // night starts 21:00–03:00
        let start = min(max(median(Array(first.values)), 0), 7 * 60)                  // morning 05:00–12:00
        let work = lastWork.count >= minDays ? min(max(median(Array(lastWork.values)), 10 * 60), 19 * 60) : nil  // 15:00–00:00
        return UsageProfile(nightStart: clock(end), morning: clock(start), workEnd: work.map(clock),
                            days: last.count, isDeveloper: isDev)
    }

    static func logicalDay(_ d: Date, calendar: Calendar) -> String {
        DailyGoal.dayKey(d.addingTimeInterval(-Double(dayStartsAt) * 60), calendar: calendar)
    }

    /// Minutes since the logical day began (05:00 → 0, 01:00 next night → 1200).
    static func minutesIntoDay(_ d: Date, calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: d)
        return ((c.hour ?? 0) * 60 + (c.minute ?? 0) - dayStartsAt + 1440) % 1440
    }

    static func clock(_ intoDay: Int) -> Int { (intoDay + dayStartsAt) % 1440 }

    static func median(_ xs: [Int]) -> Int {
        let s = xs.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }

    static func hhmm(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }
}
