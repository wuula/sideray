import Foundation

// The conversation as one scrollable thread (what every companion app people like is built around):
// her proactive lines, pictures, shared cards, your questions and her answers, daily goal / debrief —
// in order, kept locally (~/.sideray/chat.jsonl), so "what did she say earlier?" has an answer and a
// later conversation can pick up where the last one left off.

struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    enum From: String, Codable, Sendable { case me, her }
    enum Kind: String, Codable, Sendable { case text, image, card }
    /// Where it came from (for display hints and for the context summary).
    enum Source: String, Codable, Sendable { case remark, chat, question, answer, share, goal, debrief, note }

    var id: String
    var ts: Date
    var from: From
    var kind: Kind
    var source: Source
    var text: String
    /// Local file for `.image`.
    var imagePath: String?
    /// "Wikimedia Commons · …" / "AI 生成".
    var credit: String?
    /// Snapshot of the shared card (so the thread keeps it after the inbox expires).
    var card: ShareItem?
    /// Arrived without being seen live (a quietly delivered card, an auto debrief) → counts as unread.
    /// Lines she said on screen were seen already and never count.
    var notify: Bool?
}

/// Pure helpers (unit-tested).
enum ChatThreadLogic {
    /// Recent messages as plain text for a prompt, so a new conversation can continue the old one.
    /// nil when there's nothing recent enough.
    static func contextSummary(_ messages: [ChatMessage], now: Date = Date(), maxAge: TimeInterval = 24 * 3600,
                               limit: Int = 12, excludingQuestion q: String? = nil,
                               include: (ChatMessage) -> Bool = { _ in true }, calendar: Calendar = .current) -> String? {
        var all = messages
        // The question being asked right now was just added to the thread; it's sent separately.
        // (`q` may carry a quote prefix — "[N 秒前你主动对用户说过…]" — so match on the end.)
        if let q, let last = all.last, last.from == .me, !last.text.isEmpty, q.hasSuffix(last.text) { all.removeLast() }
        let recent = all.filter { now.timeIntervalSince($0.ts) < maxAge && include($0) }.suffix(limit)
        guard !recent.isEmpty else { return nil }
        let lines = recent.map { m -> String in
            let who = m.from == .me ? L10n.s("用户", "User") : L10n.s("你", "You")
            let t = stamp(m.ts, now: now, calendar: calendar)
            switch m.kind {
            case .text:
                return L10n.s("\(t) \(who)：\(m.text.prefix(200))", "\(t) \(who): \(m.text.prefix(200))")
            case .image:
                return L10n.s("\(t) \(who)：\(m.text.prefix(120))（附图：\(m.credit ?? "图片")）",
                              "\(t) \(who): \(m.text.prefix(120)) (image: \(m.credit ?? "photo"))")
            case .card:
                return L10n.s("\(t) \(who)分享了：《\(m.card?.title ?? m.text)》",
                              "\(t) \(who) shared: \"\(m.card?.title ?? m.text)\"")
            }
        }
        return L10n.s("[最近的聊天记录]（你们之前聊过的，接着聊时参考；用户可能是在回应其中的某一句）\n",
                      "[Recent chat history] (for continuity; the user may be replying to one of these)\n") + lines.joined(separator: "\n")
    }

    /// What small talk needs from the thread: what you said, her small talk / answers / shares — not her
    /// reminders, goal prompts or debriefs (noise for a friendly chat, and they crowd out the real conversation).
    static func isConversation(_ m: ChatMessage) -> Bool {
        m.from == .me || [.chat, .answer, .share].contains(m.source)
    }

    /// "14:05" today, "昨天 14:05" / "12-14 14:05" earlier — bare times across days read as today.
    static func stamp(_ d: Date, now: Date, calendar: Calendar = .current) -> String {
        let t = d.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(d, inSameDayAs: now) { return t }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) {
            return L10n.s("昨天 ", "Yesterday ") + t
        }
        let c = calendar.dateComponents([.month, .day], from: d)
        return String(format: "%02d-%02d ", c.month ?? 0, c.day ?? 0) + t
    }

    /// Unread = quietly delivered messages after the last time the thread was seen.
    static func unread(_ messages: [ChatMessage], seenAt: Date?) -> Int {
        messages.filter { $0.from == .her && $0.notify == true && $0.ts > (seenAt ?? .distantPast) }.count
    }

    /// A date header goes before the first message of each day.
    static func startsDay(_ messages: [ChatMessage], at i: Int, calendar: Calendar = .current) -> Bool {
        i == 0 || !calendar.isDate(messages[i].ts, inSameDayAs: messages[i - 1].ts)
    }
}

@MainActor
final class ChatThreadStore: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    /// Her reply while it streams in (nil = not answering).
    @Published var pending: String?
    @Published private(set) var seenAt: Date?
    /// The chat window is on screen → new messages count as seen.
    var isOpen = false {
        didSet { if isOpen { markSeen() } }
    }
    var onChange: () -> Void = {}

    let url: URL
    static let keepInMemory = 500
    static let compactAbove = 5000

    init(url: URL = Paths.home.appendingPathComponent("chat.jsonl")) {
        self.url = url
        load()
    }

    var unread: Int { ChatThreadLogic.unread(messages, seenAt: seenAt) }

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }()

    private func load() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n")
        var all: [ChatMessage] = []
        var seen: Date?
        for line in lines {
            if line.hasPrefix("{\"seenAt\"") {   // read marker
                seen = (try? Self.decoder.decode([String: Date].self, from: Data(line.utf8)))?["seenAt"]
                continue
            }
            if let m = try? Self.decoder.decode(ChatMessage.self, from: Data(line.utf8)) { all.append(m) }
        }
        messages = Array(all.suffix(Self.keepInMemory))
        seenAt = seen
        if lines.count > Self.compactAbove { rewrite(all.suffix(Self.compactAbove / 2)) }
    }

    private func append(_ line: Data) {
        var d = line
        d.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: d)
            try? h.close()
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: url)
        }
    }

    private func rewrite(_ keep: ArraySlice<ChatMessage>) {
        var out = Data()
        for m in keep { if let d = try? Self.encoder.encode(m) { out.append(d); out.append(0x0A) } }
        if let seenAt, let d = try? Self.encoder.encode(["seenAt": seenAt]) { out.append(d); out.append(0x0A) }
        try? out.write(to: url, options: .atomic)
    }

    @discardableResult
    func add(_ from: ChatMessage.From, _ source: ChatMessage.Source, text: String, kind: ChatMessage.Kind = .text,
             imagePath: String? = nil, credit: String? = nil, card: ShareItem? = nil, notify: Bool = false,
             at: Date = Date()) -> ChatMessage {
        let m = ChatMessage(id: String(UUID().uuidString.prefix(10)).lowercased(), ts: at, from: from, kind: kind,
                            source: source, text: text, imagePath: imagePath, credit: credit, card: card,
                            notify: notify ? true : nil)
        messages.append(m)
        if messages.count > Self.keepInMemory { messages.removeFirst(messages.count - Self.keepInMemory) }
        if let d = try? Self.encoder.encode(m) { append(d) }
        if isOpen { markSeen(at) } else { onChange() }
        return m
    }

    func markSeen(_ at: Date = Date()) {
        guard seenAt.map({ $0 < at }) ?? true else { return }
        seenAt = at
        if let d = try? Self.encoder.encode(["seenAt": at]) { append(d) }
        onChange()
    }

    func contextSummary(excludingQuestion q: String? = nil, maxAge: TimeInterval = 24 * 3600, limit: Int = 12,
                        include: (ChatMessage) -> Bool = { _ in true }, now: Date = Date()) -> String? {
        ChatThreadLogic.contextSummary(messages, now: now, maxAge: maxAge, limit: limit, excludingQuestion: q, include: include)
    }

    /// "清空聊天记录".
    func clear() {
        messages = []
        pending = nil
        try? FileManager.default.removeItem(at: url)
        onChange()
    }
}
