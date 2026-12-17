import Foundation
import Testing
@testable import SideRay

private func msg(_ from: ChatMessage.From, _ text: String, ago: TimeInterval, kind: ChatMessage.Kind = .text,
                 notify: Bool? = nil, card: ShareItem? = nil, now: Date) -> ChatMessage {
    ChatMessage(id: UUID().uuidString, ts: now.addingTimeInterval(-ago), from: from, kind: kind, source: .chat,
                text: text, credit: kind == .image ? "AI 生成" : nil, card: card, notify: notify)
}

@Suite struct ChatThreadLogicTests {
    @Test func contextSummaryContinuesTheConversation() {
        let now = Date()
        let card = ShareItem(id: "c", kind: .link, title: "玄玄棋经", summary: "", url: "u", why: "w", line: "l", topic: "t",
                             source: "s", createdAt: now, expiresAt: now)
        let ms = [msg(.her, "很久以前", ago: 2 * 86400, now: now),
                  msg(.her, "那个 bug 搞定了？", ago: 3600, now: now),
                  msg(.me, "搞定了", ago: 3500, now: now),
                  msg(.her, "画给你的", ago: 600, kind: .image, now: now),
                  msg(.her, "这本可以看看", ago: 300, kind: .card, card: card, now: now),
                  msg(.me, "周末去哪玩", ago: 1, now: now)]
        let s = ChatThreadLogic.contextSummary(ms, now: now, excludingQuestion: "[20 秒前你主动对用户说过：「x」]\n周末去哪玩")!
        #expect(s.hasPrefix("[最近的聊天记录]"))
        #expect(s.contains("你：那个 bug 搞定了？") && s.contains("用户：搞定了"))
        #expect(s.contains("（附图：AI 生成）") && s.contains("你分享了：《玄玄棋经》"))
        #expect(!s.contains("很久以前"))                       // older than a day
        #expect(!s.contains("周末去哪玩"))                       // the question being asked is sent separately
        #expect(ChatThreadLogic.contextSummary([msg(.me, "x", ago: 90000, now: now)], now: now) == nil)
    }

    @Test func onlyQuietDeliveriesAreUnread() {
        let now = Date()
        let ms = [msg(.her, "当面说的", ago: 100, now: now),
                  msg(.her, "分享卡片", ago: 50, notify: true, now: now),
                  msg(.me, "我说的", ago: 40, notify: true, now: now)]
        #expect(ChatThreadLogic.unread(ms, seenAt: nil) == 1)
        #expect(ChatThreadLogic.unread(ms, seenAt: now.addingTimeInterval(-10)) == 0)
    }

    @Test func dayHeaders() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let base = cal.date(from: DateComponents(year: 2027, month: 1, day: 13, hour: 23, minute: 50))!
        let ms = [msg(.her, "a", ago: 0, now: base), msg(.her, "b", ago: -300, now: base), msg(.her, "c", ago: -1200, now: base)]
        #expect(ChatThreadLogic.startsDay(ms, at: 0, calendar: cal))
        #expect(!ChatThreadLogic.startsDay(ms, at: 1, calendar: cal))     // 23:55 same day
        #expect(ChatThreadLogic.startsDay(ms, at: 2, calendar: cal))      // 00:10 next day
    }
}

@Suite struct ChatThreadStoreTests {
    @Test @MainActor func persistsSeenStateAndClears() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("chat.jsonl")
        var changes = 0
        let s = ChatThreadStore(url: url)
        s.onChange = { changes += 1 }
        s.add(.her, .remark, text: "git push 被拒了")
        s.add(.her, .share, text: "这本可以看看", kind: .card, notify: true)
        #expect(s.unread == 1 && changes >= 2)
        let again = ChatThreadStore(url: url)
        #expect(again.messages.map(\.text) == ["git push 被拒了", "这本可以看看"] && again.unread == 1)
        again.isOpen = true                                  // opening the window marks everything seen
        #expect(again.unread == 0)
        again.add(.her, .share, text: "又一条", notify: true) // arrives while open → already seen
        #expect(again.unread == 0)
        #expect(ChatThreadStore(url: url).unread == 0 && ChatThreadStore(url: url).messages.count == 3)
        again.clear()
        #expect(ChatThreadStore(url: url).messages.isEmpty)
    }

    @Test @MainActor func keepsOnlyRecentInMemory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = ChatThreadStore(url: dir.appendingPathComponent("chat.jsonl"))
        for i in 0..<(ChatThreadStore.keepInMemory + 5) { s.add(.me, .question, text: "q\(i)") }
        #expect(s.messages.count == ChatThreadStore.keepInMemory && s.messages.first?.text == "q5")
    }
}

@Suite struct ChatThreadCompanionTests {
    private func m(_ from: ChatMessage.From, _ source: ChatMessage.Source, _ text: String, _ ts: Date) -> ChatMessage {
        .init(id: UUID().uuidString, ts: ts, from: from, kind: .text, source: source, text: text)
    }

    @Test func smallTalkSeesTheConversationNotReminders() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ms = [m(.her, .remark, "密钥明文打出来了", now.addingTimeInterval(-600)),
                  m(.her, .chat, "黄山的票订好了吗？", now.addingTimeInterval(-500)),
                  m(.me, .question, "订好了，周六走", now.addingTimeInterval(-400)),
                  m(.her, .goal, "早。今天最重要的一件事是？", now.addingTimeInterval(-300)),
                  m(.her, .debrief, "今日小结", now.addingTimeInterval(-200))]
        let s = ChatThreadLogic.contextSummary(ms, now: now, include: ChatThreadLogic.isConversation)!
        #expect(s.contains("黄山") && s.contains("周六走"))
        #expect(!s.contains("密钥") && !s.contains("最重要") && !s.contains("小结"))
    }

    @Test func olderMessagesCarryTheDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 15))!
        #expect(!ChatThreadLogic.stamp(now.addingTimeInterval(-3600), now: now, calendar: cal).contains("-"))
        #expect(ChatThreadLogic.stamp(now.addingTimeInterval(-86400), now: now, calendar: cal).hasPrefix(L10n.s("昨天", "Yesterday")))
        #expect(ChatThreadLogic.stamp(now.addingTimeInterval(-3 * 86400), now: now, calendar: cal).hasPrefix("12-13"))
    }
}
