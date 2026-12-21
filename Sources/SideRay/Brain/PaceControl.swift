import Foundation

/// Persisted adaptive pace preference adjusted by natural-language commands (e.g. "多说点" / "写代码时别闲聊").
/// Stored in `~/.sideray/pace.json` so it survives restarts without overwriting hand-edited `config.json`.
struct PacePreference: Codable, Equatable, Sendable {
    /// Default starting pace: proactively active (-1); users can tell her "少说点" / "be quieter" anytime to dial it down.
    static let defaultOffset = -1
    /// -2 (much more active) … -1 (active default) … 0 (balanced) … +2 (much quieter).
    var offset: Int = PacePreference.defaultOffset
    /// Explicit override for small talk during focused work: nil = adaptive, true = allow, false = block.
    var chatDuringWork: Bool? = nil
    var updatedAt: Date? = nil

    static let minOffset = -2
    static let maxOffset = 2

    /// Short prompt nudge for the watcher model reflecting the current pace.
    var promptHint: String? {
        var parts: [String] = []
        if offset <= -2 {
            parts.append(L10n.s(
                "当前处于高活跃主动模式：有价值的观察、思路、更好做法或自然搭话都积极开口，但绝不重复说过的话，也绝不复述屏幕字面内容。",
                "Currently in very active proactive mode: speak up freely when you have a useful observation, idea, better approach, or natural remark — still never repeat yourself or read the screen aloud."
            ))
        } else if offset == -1 {
            parts.append(L10n.s(
                "当前默认处于主动陪伴模式：有新信息、更好做法、潜在坑或有具体由头的自然搭话时主动开口，不必过度克制；但依然不重复、不念屏幕字面内容、不说空话。",
                "Currently in active companion mode (default): speak up proactively when you have genuinely new info, a better approach, a catch, or a concrete small-talk hook — still never repeat yourself, narrate the screen, or make filler remarks."
            ))
        } else if offset >= 1 {
            parts.append(L10n.s(
                "用户明确希望你更安静一些：非必要保持沉默，只挑真正重要或很值得说的内容再开口。",
                "The user explicitly asked you to be quieter: stay silent unless something is genuinely important or especially worthwhile."
            ))
        }
        if chatDuringWork == false {
            parts.append(L10n.s(
                "用户明确说过工作/写代码时不要闲聊。",
                "The user explicitly asked for no small talk while working or coding."
            ))
        } else if chatDuringWork == true {
            parts.append(L10n.s(
                "用户明确说过工作/写代码时也可以适当搭话闲聊。",
                "The user explicitly said casual small talk is welcome even while working or coding."
            ))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    var levelLabel: String {
        switch offset {
        case ...(-2): L10n.s("很活跃", "very active")
        case -1: L10n.s("偏活跃（默认）", "active (default)")
        case 0: L10n.s("适中", "balanced")
        case 1: L10n.s("偏安静", "quieter")
        default: L10n.s("很安静", "very quiet")
        }
    }

    static var defaultURL: URL { Paths.home.appendingPathComponent("pace.json") }

    static func load(from url: URL = defaultURL) -> PacePreference {
        guard let data = try? Data(contentsOf: url),
              let pref = try? JSONDecoder().decode(PacePreference.self, from: data) else {
            return PacePreference()
        }
        var clamped = pref
        clamped.offset = min(maxOffset, max(minOffset, clamped.offset))
        return clamped
    }

    func save(to url: URL = defaultURL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Natural-language pace tuning commands (Muse-style): parsed locally from short user messages/voice utterances.
enum PaceCommand: Equatable, Sendable {
    case moreActive
    case quieter
    case reset
    case noChatDuringWork
    case allowChatDuringWork

    /// Parse a short direct instruction; returns nil for normal questions or longer conversation.
    static func parse(_ raw: String) -> PaceCommand? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Questions ("为什么你少说话了？") are conversation, not commands.
        if trimmed.contains("?") || trimmed.contains("？") { return nil }
        let clean = trimmed.trimmingCharacters(in: .punctuationCharacters).lowercased()
        let isASCII = clean.unicodeScalars.allSatisfy { $0.isASCII }
        guard clean.count <= (isASCII ? 48 : 24) else { return nil }

        // 1) Reset pace
        let resetPhrases = [
            "恢复默认频率", "恢复正常频率", "频率恢复默认", "节奏恢复默认", "恢复自动频率", "恢复默认节奏",
            "reset pace", "default frequency", "normal frequency", "reset frequency",
        ]
        if resetPhrases.contains(where: { clean.contains($0) }) { return .reset }

        // 2) Work-time small talk preference
        let workCues = ["写代码", "工作", "干活", "专注", "coding", "working", "focus"]
        if workCues.contains(where: { clean.contains($0) }) {
            let blockWorkChat = ["别闲聊", "不要闲聊", "别聊", "不要聊", "别打扰", "别搭话", "安静",
                                 "no small talk", "don't chat", "dont chat", "be quiet", "no chat"]
            if blockWorkChat.contains(where: { clean.contains($0) }) { return .noChatDuringWork }
            let allowWorkChat = ["可以聊", "也能聊", "也聊", "随时聊", "多聊", "可以搭话", "可以闲聊", "别客气",
                                 "can chat", "okay to chat", "ok to chat", "talk to me", "chat freely"]
            if allowWorkChat.contains(where: { clean.contains($0) }) { return .allowChatDuringWork }
        }

        // 3) More active / more talkative
        let morePhrases = [
            "多说点", "多说话", "多聊点", "多陪我聊", "多主动", "多提醒", "别这么拘谨", "不用这么客气",
            "活跃一点", "活跃点", "话多一点", "可以多说", "多开口", "多跟我说", "多搭话",
            "talk more", "speak more", "be more proactive", "chat more", "more often", "less shy", "speak up more",
        ]
        if morePhrases.contains(where: { clean.contains($0) }) { return .moreActive }

        // 4) Quieter / less frequent (distinct from one-shot mute "闭嘴" handled by Review.isMuteCommand)
        let quietPhrases = [
            "少说点", "少说一点", "少说两句", "少说话", "少聊点", "少提醒", "安静一点", "安静点", "安静些",
            "话少一点", "话少点", "别太吵", "太吵了", "别老说话", "别总说话", "别一直说话", "别那么频繁",
            "频率低点", "频率低一点", "少搭话", "少开口", "少打扰", "别总打扰", "少主动",
            "talk less", "speak less", "be quieter", "less proactive", "less often", "tone it down",
            "too chatty", "speak up less", "pipe down",
        ]
        if quietPhrases.contains(where: { clean.contains($0) }) { return .quieter }

        return nil
    }

    /// Apply this command to `pref` and return a short confirmation line for the user.
    func apply(to pref: inout PacePreference, now: Date = Date()) -> String {
        pref.updatedAt = now
        switch self {
        case .moreActive:
            pref.offset = max(PacePreference.minOffset, pref.offset - 1)
            return L10n.s("好，我会更主动一点（当前：\(pref.levelLabel)）。",
                          "Got it, I'll speak up more often (now: \(pref.levelLabel)).")
        case .quieter:
            pref.offset = min(PacePreference.maxOffset, pref.offset + 1)
            return L10n.s("好，我会少说一点（当前：\(pref.levelLabel)）。",
                          "Got it, I'll be quieter (now: \(pref.levelLabel)).")
        case .reset:
            pref.offset = PacePreference.defaultOffset
            pref.chatDuringWork = nil
            return L10n.s("好，发言节奏已恢复默认（\(pref.levelLabel)）。",
                          "Got it, speaking pace is back to default (\(pref.levelLabel)).")
        case .noChatDuringWork:
            pref.chatDuringWork = false
            return L10n.s("好，你工作写代码时我不闲聊。",
                          "Got it, no small talk while you're working or coding.")
        case .allowChatDuringWork:
            pref.chatDuringWork = true
            return L10n.s("好，工作时有意思的话我也会搭一句。",
                          "Got it, I'll feel free to chime in while you're working too.")
        }
    }
}

/// How a proactive remark should reach the user (tiered delivery instead of binary speak-or-drop).
enum RemarkDelivery: String, Equatable, Sendable {
    /// Normal bubble + speech (subject to user settings / night / meeting).
    case normal
    /// Visual bubble only (no speech).
    case captionOnly
    /// Silent background note: saved into the chat thread with an unread dot (no popup, no speech).
    case inbox
}

/// Pure policy deciding what to do when the model wants to speak (`speak=true`) but the gate returned a block.
enum GateFallback {
    enum Action: Equatable, Sendable {
        /// Wait briefly for the user to pause typing in the same app, then speak (or fall back to `.inbox`).
        case deferUntilPause
        /// Deliver silently into the chat thread (unread dot, no interruption).
        case quietInbox
        /// Drop completely (e.g. muted topic, duplicate, low urgency, meeting, fullscreen, budget exhausted).
        case drop
    }

    /// Minimum gap between two silent inbox drops so background notes never spam the chat thread.
    static let inboxMinGap: TimeInterval = 60
    /// How long we wait for a typing user to pause before falling back to silent inbox.
    static let typingWaitMax: TimeInterval = 20

    static func decide(blockReason: String, isChat: Bool, isTip: Bool, urgency: Urgency,
                       tipValue: Int, tipRequired: Int, lastInboxAt: Date?, now: Date = Date()) -> Action {
        // Typing is the #1 killer of useful reminders/tips that the model just finished computing: wait for a pause.
        if blockReason == "typing" {
            if isChat { return .drop } // small talk already has its own retryChat loop
            if isTip && tipValue < tipRequired { return .drop }
            return .deferUntilPause
        }

        // Recently spoke / cooldown / tip gap on a genuinely worthwhile remark → save quietly to inbox instead of throwing away.
        let canQuiet = blockReason == "cooldown" || blockReason == "just spoke" || blockReason == "tip gap"
        if canQuiet {
            let worthKeeping = (!isChat && !isTip && urgency >= .medium)
                || (isTip && tipValue >= tipRequired)
            guard worthKeeping else { return .drop }
            if let last = lastInboxAt, now.timeIntervalSince(last) < inboxMinGap { return .drop }
            return .quietInbox
        }

        return .drop
    }
}
