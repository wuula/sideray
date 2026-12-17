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
struct InterruptGate {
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
    private(set) var spokenAt: [Date] = []
    /// Recent negative feedback per topic (adaptive threshold).
    private(set) var dismissals: [String: [Date]] = [:]
    private(set) var mutedUntil: [String: Date] = [:]

    static let dismissalMemory: TimeInterval = 7 * 86400
    static let muteDuration: TimeInterval = 86400

    init(config: InterruptConfig) { self.config = config }

    func evaluate(urgency: Urgency, topic: String, situation s: Situation, now: Date = Date()) -> Verdict {
        let topic = Self.normalize(topic)
        if s.userBusy { return .block("user busy") }
        if let until = mutedUntil[topic], until > now { return .block("topic muted: \(topic)") }

        let required = effectiveMinUrgency(topic: topic, now: now)
        if urgency < required { return .block("urgency \(urgency.rawValue) < \(required.rawValue)") }

        if urgency < .high {
            if s.inMeeting { return .block("in meeting") }
            if config.quietWhenFullscreen && s.isFullscreen { return .block("fullscreen") }
            if config.quietWhenTyping && s.isTyping { return .block("typing") }
            if config.cooldownSeconds > 0, let last = spokenAt.last,
               now.timeIntervalSince(last) < config.cooldownSeconds {
                return .block("cooldown")
            }
        }
        if let cap = config.maxPerHour {
            let recent = spokenAt.filter { now.timeIntervalSince($0) < 3600 }.count
            if recent >= cap { return .block("hourly budget \(cap) used") }
        }
        return .allow
    }

    /// Cheap pre-check before paying for a model call: could *anything* get through right now?
    func couldAllow(maxUrgency: Urgency, situation: Situation, now: Date = Date()) -> Bool {
        evaluate(urgency: maxUrgency, topic: "__probe__", situation: situation, now: now).allowed
    }

    /// Base threshold, raised one level per topic dismissal in the last week (if adaptive).
    func effectiveMinUrgency(topic: String, now: Date = Date()) -> Urgency {
        let base = config.minUrgency
        guard config.adaptiveThreshold else { return base }
        let n = (dismissals[Self.normalize(topic)] ?? []).filter { now.timeIntervalSince($0) < Self.dismissalMemory }.count
        let levels: [Urgency] = [.low, .medium, .high]
        let idx = min(levels.firstIndex(of: base)! + n, levels.count - 1)
        return levels[idx]
    }

    mutating func recordSpoken(at now: Date = Date()) {
        spokenAt.append(now)
        spokenAt.removeAll { now.timeIntervalSince($0) > 3600 }
    }

    mutating func record(_ reaction: Reaction, topic: String, at now: Date = Date()) {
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
    }

    static func normalize(_ topic: String) -> String {
        topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
