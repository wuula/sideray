import Foundation

/// Things about the date itself a friend might bring up — festivals, solar terms, the lunar calendar — so small talk
/// has hooks that have nothing to do with work. All computed locally (Foundation's Chinese calendar + the standard
/// solar-term formula); nothing leaves the machine. Romance-themed days are left out on purpose (`companionRules`).
enum DayHooks {
    struct Hook: Equatable, Sendable {
        var daysAway: Int
        var date: Date
        var name: String
    }

    static let lookahead = 7

    /// Festivals and solar terms from today through `within` days ahead (soonest first).
    static func upcoming(_ now: Date, within: Int = lookahead, calendar: Calendar = .current, zh: Bool = !L10n.isEnglish) -> [Hook] {
        let today = calendar.startOfDay(for: now)
        var out: [Hook] = []
        for d in 0...within {
            guard let day = calendar.date(byAdding: .day, value: d, to: today) else { continue }
            for name in names(on: day, calendar: calendar, zh: zh) { out.append(Hook(daysAway: d, date: day, name: name)) }
        }
        return out
    }

    /// Everything that falls on this date.
    static func names(on day: Date, calendar: Calendar = .current, zh: Bool) -> [String] {
        let c = calendar.dateComponents([.year, .month, .day, .weekday, .weekdayOrdinal], from: day)
        guard let y = c.year, let m = c.month, let d = c.day else { return [] }
        var out: [String] = []
        // Fixed Gregorian dates. (zh name, en name); nil = not usually marked in that language.
        let fixed: [(Int, Int, String?, String?)] = [
            (1, 1, "元旦", "New Year's Day"), (4, 1, "愚人节", "April Fools' Day"), (5, 1, "劳动节", nil),
            (6, 1, "儿童节", nil), (7, 4, nil, "Independence Day"), (10, 1, "国庆节", nil),
            (10, 31, "万圣节", "Halloween"), (12, 24, "平安夜", "Christmas Eve"), (12, 25, "圣诞节", "Christmas"),
            (12, 31, "跨年夜", "New Year's Eve"),
        ]
        for f in fixed where f.0 == m && f.1 == d { if let n = zh ? f.2 : f.3 { out.append(n) } }
        // Floating: nth weekday of a month (weekday 1 = Sunday).
        if let wd = c.weekday, let nth = c.weekdayOrdinal {
            if m == 5 && wd == 1 && nth == 2 { out.append(zh ? "母亲节" : "Mother's Day") }
            if m == 6 && wd == 1 && nth == 3 { out.append(zh ? "父亲节" : "Father's Day") }
            if m == 11 && wd == 5 && nth == 4 { out.append(zh ? "感恩节" : "Thanksgiving") }
        }
        // Lunar festivals.
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let l = chinese.dateComponents([.month, .day, .isLeapMonth], from: day)
        if l.isLeapMonth != true, let lm = l.month, let ld = l.day {
            let lunar: [(Int, Int, String, String?)] = [
                (1, 1, "春节", "Lunar New Year"), (1, 15, "元宵节", "Lantern Festival"), (5, 5, "端午节", "Dragon Boat Festival"),
                (8, 15, "中秋节", "Mid-Autumn Festival"), (9, 9, "重阳节", nil), (12, 8, "腊八", nil),
            ]
            for f in lunar where f.0 == lm && f.1 == ld { if let n = zh ? f.2 : f.3 { out.append(n) } }
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) {
            let t = chinese.dateComponents([.month, .day, .isLeapMonth], from: tomorrow)
            if t.month == 1 && t.day == 1 && t.isLeapMonth != true { out.append(zh ? "除夕" : "Lunar New Year's Eve") }
        }
        // Solar terms (zh: all 24; en: just the solstices and equinoxes).
        for term in solarTerms where term.month == m && solarTermDay(term, year: y) == d {
            if let n = zh ? term.zh : term.en { out.append(n) }
        }
        return out
    }

    struct SolarTerm { let month: Int; let c: Double; let zh: String; let en: String? }

    /// 21st-century constants for day = ⌊Y·0.2422 + C⌋ − ⌊L/4⌋ (Y = year % 100; L = Y−1 for Jan/Feb terms, else Y).
    /// Off by a day in a handful of years — fine for "coming up in a few days".
    static let solarTerms: [SolarTerm] = [
        .init(month: 1, c: 5.4055, zh: "小寒", en: nil), .init(month: 1, c: 20.12, zh: "大寒", en: nil),
        .init(month: 2, c: 3.87, zh: "立春", en: nil), .init(month: 2, c: 18.73, zh: "雨水", en: nil),
        .init(month: 3, c: 5.63, zh: "惊蛰", en: nil), .init(month: 3, c: 20.646, zh: "春分", en: "Spring equinox"),
        .init(month: 4, c: 4.81, zh: "清明", en: nil), .init(month: 4, c: 20.1, zh: "谷雨", en: nil),
        .init(month: 5, c: 5.52, zh: "立夏", en: nil), .init(month: 5, c: 21.04, zh: "小满", en: nil),
        .init(month: 6, c: 5.678, zh: "芒种", en: nil), .init(month: 6, c: 21.37, zh: "夏至", en: "Summer solstice"),
        .init(month: 7, c: 7.108, zh: "小暑", en: nil), .init(month: 7, c: 22.83, zh: "大暑", en: nil),
        .init(month: 8, c: 7.5, zh: "立秋", en: nil), .init(month: 8, c: 23.13, zh: "处暑", en: nil),
        .init(month: 9, c: 7.646, zh: "白露", en: nil), .init(month: 9, c: 23.042, zh: "秋分", en: "Autumn equinox"),
        .init(month: 10, c: 8.318, zh: "寒露", en: nil), .init(month: 10, c: 23.438, zh: "霜降", en: nil),
        .init(month: 11, c: 7.438, zh: "立冬", en: nil), .init(month: 11, c: 22.36, zh: "小雪", en: nil),
        .init(month: 12, c: 7.18, zh: "大雪", en: nil), .init(month: 12, c: 21.94, zh: "冬至", en: "Winter solstice"),
    ]

    static func solarTermDay(_ t: SolarTerm, year: Int) -> Int {
        let y = year % 100
        let l = t.month <= 2 ? y - 1 : y
        return Int((Double(y) * 0.2422 + t.c).rounded(.down)) - Int((Double(l) / 4).rounded(.down))
    }

    /// "冬月廿八" (with 闰 for a leap month).
    static func lunarDate(_ day: Date, calendar: Calendar = .current) -> String {
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let l = chinese.dateComponents([.month, .day, .isLeapMonth], from: day)
        guard let m = l.month, let d = l.day, (1...12).contains(m), (1...30).contains(d) else { return "" }
        let months = ["正", "二", "三", "四", "五", "六", "七", "八", "九", "十", "冬", "腊"]
        let digits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        let dayName: String = switch d {
        case 1...10: "初" + digits[d]
        case 11...19: "十" + digits[d - 10]
        case 20: "二十"
        case 21...29: "廿" + digits[d - 20]
        default: "三十"
        }
        return (l.isLeapMonth == true ? "闰" : "") + months[m - 1] + "月" + dayName
    }

    /// The block small talk sees; nil when nothing's coming up this week.
    static func block(_ now: Date, calendar: Calendar = .current, zh: Bool = !L10n.isEnglish) -> String? {
        let hooks = upcoming(now, calendar: calendar, zh: zh)
        guard !hooks.isEmpty else { return nil }
        let df = DateFormatter()
        df.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
        df.setLocalizedDateFormatFromTemplate("MMMd")
        df.timeZone = calendar.timeZone
        let items = hooks.map { h -> String in
            let when = h.daysAway == 0 ? (zh ? "就是今天" : "today")
                : h.daysAway == 1 ? (zh ? "明天" : "tomorrow")
                : (zh ? "还有 \(h.daysAway) 天" : "in \(h.daysAway) days")
            return zh ? "\(h.name)（\(df.string(from: h.date))，\(when)）" : "\(h.name) (\(df.string(from: h.date)), \(when))"
        }
        if zh {
            let lunar = lunarDate(now, calendar: calendar)
            return "[日子] " + (lunar.isEmpty ? "" : "今天农历\(lunar)。") + "这几天：" + items.joined(separator: "、")
        }
        return "[Calendar] Coming up: " + items.joined(separator: ", ")
    }
}
