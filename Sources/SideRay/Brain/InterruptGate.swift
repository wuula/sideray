import Foundation

enum Reaction: String, Sendable, Codable {
    case accepted     // user engaged (replied / asked a follow-up) shortly after
    case ignored      // caption faded, no response
    case dismissed    // Esc
    case muted        // "闭嘴" — don't bring this topic up again for a day

    /// Strength of the signal: a later, stronger reaction replaces a weaker one
    /// (e.g. faded → later seen to be acted on; replied → then told to shut up), never the reverse.
    var rank: Int {
        switch self { case .ignored: 0; case .accepted: 1; case .dismissed: 2; case .muted: 3 }
    }

    func outranks(_ old: Reaction?) -> Bool { old.map { rank > $0.rank } ?? true }
}

/// "Interrupt economics": code-level rules deciding whether a proactive remark may be shown,
/// independent of how confident the model is. Pure value type — time and situation are injected.
///
/// No frequency setting: `config` holds the starting point; with `adaptiveThreshold` each channel's bar moves with
/// the user's reactions (Esc / "shut up" raise it, replies and acted-on remarks lower it — `channelShift`), on top
/// of the per-topic raise. Not reacting counts for nothing.
struct InterruptGate {
    /// Which kind of reminder: Esc on error alerts makes error alerts quieter, not everything.
    enum Channel: String, Sendable, CaseIterable {
        case screen, error, preSend
        static func of(trigger name: String) -> Channel {
            switch name { case "error_text": .error; case "pre_send": .preSend; default: .screen }
        }
    }

    struct Situation: Equatable {
        var isFullscreen = false
        var inMeeting = false
        var isTyping = false
        /// Input bar open, voice capture running, or a user-initiated reply in progress.
        var userBusy = false
    }

    enum Verdict: Equatable {
        case allow
        case block(String)
        var allowed: Bool { self == .allow }
    }

    var config: InterruptConfig
    /// Explicit user pace shift (-2 = much more active … +2 = much quieter), stacked on learned channelShift.
    var paceOffset = 0
    private(set) var spokenAt: [Date] = []
    /// Recent negative feedback per topic (adaptive threshold).
    private(set) var dismissals: [String: [Date]] = [:]
    private(set) var mutedUntil: [String: Date] = [:]
    /// Reactions per channel (for the channel-wide bar).
    private(set) var channelDismissed: [Channel: [Date]] = [:]
    private(set) var channelAccepted: [Channel: [Date]] = [:]

    static let dismissalMemory: TimeInterval = 7 * 86400
    static let muteDuration: TimeInterval = 86400
    /// Channel-wide reactions count this long (shorter than the per-topic memory: it's about the user's mood lately).
    static let channelMemory: TimeInterval = 2 * 86400

    init(config: InterruptConfig) { self.config = config }

    func evaluate(urgency: Urgency, topic: String, channel: Channel = .screen, situation s: Situation,
                  now: Date = Date()) -> Verdict {
        let topic = Self.normalize(topic)
        if s.userBusy { return .block("user busy") }
        if let until = mutedUntil[topic], until > now { return .block("topic muted: \(topic)") }

        let required = effectiveMinUrgency(topic: topic, channel: channel, now: now)
        if urgency < required { return .block("urgency \(urgency.rawValue) < \(required.rawValue)") }

        if urgency < .high {
            if s.inMeeting { return .block("in meeting") }
            if config.quietWhenFullscreen && s.isFullscreen { return .block("fullscreen") }
            if config.quietWhenTyping && s.isTyping { return .block("typing") }
            let cooldown = cooldownSeconds(channel: channel, now: now)
            if cooldown > 0, let last = spokenAt.last, now.timeIntervalSince(last) < cooldown {
                return .block("cooldown")
            }
        }
        if let cap = hourlyCap(channel: channel, now: now) {
            let recent = spokenAt.filter { now.timeIntervalSince($0) < 3600 }.count
            if recent >= cap { return .block("hourly budget \(cap) used") }
        }
        return .allow
    }

    /// Cheap pre-check before paying for a model call: could *anything* get through right now?
    func couldAllow(maxUrgency: Urgency, channel: Channel = .screen, situation: Situation, now: Date = Date()) -> Bool {
        evaluate(urgency: maxUrgency, topic: "__probe__", channel: channel, situation: situation, now: now).allowed
    }

    /// −2…−1 (welcome: replies / acted-on remarks lately), 0, or +1…+2 (one level per two dismissals
    /// lately — a single dismissal only touches its topic; later acceptances earn it back). Always 0 when not adaptive.
    func channelShift(_ channel: Channel, now: Date = Date()) -> Int {
        guard config.adaptiveThreshold else { return 0 }
        let recent = { (d: [Date]?) in (d ?? []).filter { now.timeIntervalSince($0) < Self.channelMemory } }
        let dismissed = recent(channelDismissed[channel])
        let accepted = recent(channelAccepted[channel])
        let learned: Int
        if dismissed.isEmpty {
            if accepted.count >= 5 { learned = -2 }
            else if accepted.count >= 2 { learned = -1 }
            else { learned = 0 }
        } else {
            let last = dismissed.max()!
            let earnedBack = accepted.filter { $0 > last }.count
            if earnedBack >= dismissed.count + 3 {
                learned = -1
            } else {
                learned = max(0, min(2, (dismissed.count - earnedBack) / 2))
            }
        }
        return max(-2, min(2, learned + paceOffset))
    }

    /// Starting threshold, moved by the channel's recent reactions and raised one level per topic dismissal in the
    /// last week (if adaptive).
    func effectiveMinUrgency(topic: String, channel: Channel = .screen, now: Date = Date()) -> Urgency {
        let base = config.minUrgency
        guard config.adaptiveThreshold else { return base }
        let n = (dismissals[Self.normalize(topic)] ?? []).filter { now.timeIntervalSince($0) < Self.dismissalMemory }.count
        let levels: [Urgency] = [.low, .medium, .high]
        let idx = min(max(0, levels.firstIndex(of: base)! + channelShift(channel, now: now) + n), levels.count - 1)
        return levels[idx]
    }

    /// Cooldown follows the channel's mood: halved when welcome, doubled per raised level.
    func cooldownSeconds(channel: Channel = .screen, now: Date = Date()) -> Double {
        config.cooldownSeconds * pow(2, Double(channelShift(channel, now: now)))
    }

    /// Hourly cap: expanded when welcome (2× / 3×), halved per raised level (at least 1). nil = unlimited.
    func hourlyCap(channel: Channel = .screen, now: Date = Date()) -> Int? {
        guard let cap = config.maxPerHour else { return nil }
        let shift = channelShift(channel, now: now)
        if shift <= -2 { return cap * 3 }
        if shift == -1 { return cap * 2 }
        return max(1, cap >> shift)
    }

    mutating func recordSpoken(at now: Date = Date()) {
        spokenAt.append(now)
        spokenAt.removeAll { now.timeIntervalSince($0) > 3600 }
    }

    /// `channel` nil = not a reminder (small talk): only the per-topic memory is touched.
    mutating func record(_ reaction: Reaction, topic: String, channel: Channel? = .screen, at now: Date = Date()) {
        let topic = Self.normalize(topic)
        switch reaction {
        case .dismissed:
            dismissals[topic, default: []].append(now)
        case .muted:
            mutedUntil[topic] = now.addingTimeInterval(Self.muteDuration)
            dismissals[topic, default: []].append(now)
        case .accepted:
            // Engagement earns back one level.
            if var d = dismissals[topic], !d.isEmpty { d.removeFirst(); dismissals[topic] = d }
        case .ignored:
            break
        }
        guard let channel else { return }
        switch reaction {
        case .dismissed, .muted:
            channelDismissed[channel, default: []].append(now)
            channelDismissed[channel]!.removeAll { now.timeIntervalSince($0) > Self.channelMemory }
        case .accepted:
            channelAccepted[channel, default: []].append(now)
            channelAccepted[channel]!.removeAll { now.timeIntervalSince($0) > Self.channelMemory }
        case .ignored:
            break
        }
    }

    static func normalize(_ topic: String) -> String {
        topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
