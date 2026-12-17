import Foundation

// MARK: - Model
// Every field has a default; missing keys in config.json fall back to defaults,
// so users only need to write what they want to change.

struct SideRayConfig: Codable, Equatable, Sendable {
    var providers: [String: ProviderConfig]
    var roles: RolesConfig
    var interrupt: InterruptConfig
    var privacy: PrivacyConfig
    var hotkeys: HotkeyConfig
    var ui: UIConfig
    var voice: VoiceConfig
    var perception: PerceptionConfig
    var watcher: WatcherConfig
    var actions: ActionsConfig
    /// Long-term memory about the user (P7; optional, off by default).
    var memory: MemoryConfig = MemoryConfig()
    /// Same shape as Claude Desktop's `mcpServers`, plus an optional `trust`.
    var mcpServers: [String: MCPServerConfig]

    static let `default` = SideRayConfig(
        providers: [
            "claude": ProviderConfig(type: .anthropic),
            "openai": ProviderConfig(type: .openaiResponses),
            "ollama": ProviderConfig(type: .openaiChat, baseURL: "http://localhost:11434/v1",
                                     model: "qwen3-vl", supportsVision: true),
        ],
        roles: RolesConfig(),
        interrupt: InterruptConfig(),
        privacy: PrivacyConfig(),
        hotkeys: HotkeyConfig(),
        ui: UIConfig(),
        voice: VoiceConfig(),
        perception: PerceptionConfig(),
        watcher: WatcherConfig(),
        actions: ActionsConfig(),
        mcpServers: [:]
    )

    init(providers: [String: ProviderConfig], roles: RolesConfig, interrupt: InterruptConfig,
         privacy: PrivacyConfig, hotkeys: HotkeyConfig, ui: UIConfig, voice: VoiceConfig,
         perception: PerceptionConfig, watcher: WatcherConfig = WatcherConfig(),
         actions: ActionsConfig = ActionsConfig(), mcpServers: [String: MCPServerConfig] = [:]) {
        self.providers = providers; self.roles = roles; self.interrupt = interrupt
        self.privacy = privacy; self.hotkeys = hotkeys; self.ui = ui; self.voice = voice
        self.perception = perception
        self.watcher = watcher
        self.actions = actions
        self.mcpServers = mcpServers
        self.memory = MemoryConfig()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SideRayConfig.default
        providers = try c.value(.providers, default: d.providers)
        roles = try c.value(.roles, default: d.roles)
        interrupt = try c.value(.interrupt, default: d.interrupt)
        privacy = try c.value(.privacy, default: d.privacy)
        hotkeys = try c.value(.hotkeys, default: d.hotkeys)
        ui = try c.value(.ui, default: d.ui)
        voice = try c.value(.voice, default: d.voice)
        perception = try c.value(.perception, default: d.perception)
        watcher = try c.value(.watcher, default: d.watcher)
        actions = try c.value(.actions, default: d.actions)
        mcpServers = try c.value(.mcpServers, default: d.mcpServers)
        memory = try c.value(.memory, default: d.memory)
    }
}

struct MemoryConfig: Codable, Equatable, Sendable {
    var enabled = false
    /// Once a day, infer interests / ongoing work from the previous day's (non-private) window titles.
    var learnFromBrowsing = true
    /// Oldest facts are dropped beyond this.
    var maxFacts = 300
    /// How many relevant facts go into one prompt.
    var factsInPrompt = 8

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MemoryConfig()
        enabled = try c.value(.enabled, default: d.enabled)
        learnFromBrowsing = try c.value(.learnFromBrowsing, default: d.learnFromBrowsing)
        maxFacts = try c.value(.maxFacts, default: d.maxFacts)
        factsInPrompt = try c.value(.factsInPrompt, default: d.factsInPrompt)
    }
}

enum ProviderType: String, Codable, Sendable {
    case anthropic
    case openaiResponses = "openai_responses"
    case openaiChat = "openai_chat"      // any Chat Completions–compatible endpoint (DeepSeek, OpenRouter, Ollama, MLX…)
    case gemini
}

struct ProviderConfig: Codable, Equatable, Sendable {
    var type: ProviderType
    var baseURL: String?
    var model: String?
    var headers: [String: String]?
    var supportsVision: Bool?
    var supportsTools: Bool?
    var supportsJSONSchema: Bool?

    init(type: ProviderType, baseURL: String? = nil, model: String? = nil, headers: [String: String]? = nil,
         supportsVision: Bool? = nil, supportsTools: Bool? = nil, supportsJSONSchema: Bool? = nil) {
        self.type = type; self.baseURL = baseURL; self.model = model; self.headers = headers
        self.supportsVision = supportsVision; self.supportsTools = supportsTools
        self.supportsJSONSchema = supportsJSONSchema
    }
}

struct RoleConfig: Codable, Equatable, Sendable {
    var provider: String
    var model: String
    var effort: String?
    /// Extra top-level request fields merged into the provider request body, e.g.
    /// `{"thinking": {"type": "disabled"}}` to turn off reasoning for the watcher on DeepSeek-style APIs.
    var extraBody: [String: JSONValue]? = nil
    /// Tried in order when this role's provider fails before producing any output.
    var fallbacks: [FallbackRef]? = nil
    /// Start the first fallback in parallel if the primary hasn't produced anything after this long;
    /// keep whichever answers first. Default: 3s for the watcher (latency-critical), off for chat.
    var hedgeAfterSeconds: Double? = nil
    /// Give up on a provider that produced nothing for this long. Default: 10s watcher, 20s others.
    var firstEventTimeoutSeconds: Double? = nil
    /// Optional roles (realtime, live) can be switched off without losing their settings.
    /// nil = on (configs written before this flag existed keep working).
    var enabled: Bool? = nil

    var isOn: Bool { enabled ?? true }
}

struct FallbackRef: Codable, Equatable, Sendable {
    var provider: String
    var model: String
    var extraBody: [String: JSONValue]? = nil
}

/// Arbitrary JSON in config (for pass-through request fields).
enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    /// Foundation object for JSONSerialization.
    var any: Any {
        switch self {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? Int(n) as Any : n as Any
        case .bool(let b): b
        case .object(let o): o.mapValues(\.any)
        case .array(let a): a.map(\.any)
        case .null: NSNull()
        }
    }
}

struct RolesConfig: Codable, Equatable, Sendable {
    var watcher = RoleConfig(provider: "claude", model: "claude-haiku-5-5", effort: "low")
    var chat = RoleConfig(provider: "claude", model: "claude-opus-5-5", effort: "low")
    var realtime: RoleConfig? = nil
    /// Optional stronger model that double-checks screenshot-based proactive remarks before they're spoken
    /// (and handles `needsDeepLook`). Absent = no verification.
    var verifier: RoleConfig? = nil
    /// Optional persistent streaming session for the proactive watcher (Gemini Live): keyframes are pushed
    /// into one long-lived session instead of re-sending prompt + screenshot per decision. Off unless configured.
    var live: RoleConfig? = nil
    /// Optional image generation (OpenAI-compatible `POST {baseURL}/images/generations`) for pictures in
    /// small talk. `extraBody` is merged into the request (e.g. `{"size": "1024x1024"}`). Off unless configured.
    var image: RoleConfig? = nil

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RolesConfig()
        watcher = try c.value(.watcher, default: d.watcher)
        chat = try c.value(.chat, default: d.chat)
        realtime = try c.decodeIfPresent(RoleConfig.self, forKey: .realtime)
        verifier = try c.decodeIfPresent(RoleConfig.self, forKey: .verifier)
        live = try c.decodeIfPresent(RoleConfig.self, forKey: .live)
        image = try c.decodeIfPresent(RoleConfig.self, forKey: .image)
    }
}

enum Urgency: String, Codable, Comparable, Sendable {
    case low, medium, high
    private var rank: Int { switch self { case .low: 0; case .medium: 1; case .high: 2 } }
    static func < (a: Urgency, b: Urgency) -> Bool { a.rank < b.rank }
}

struct InterruptConfig: Codable, Equatable, Sendable {
    /// `nil` (JSON `null`) = unlimited. A *missing* key means the default (4).
    var maxPerHour: Int? = 4
    /// 0 = no cooldown.
    var cooldownSeconds: Double = 300
    var minUrgency: Urgency = .medium
    var quietWhenFullscreen = true
    var quietWhenTyping = true
    var adaptiveThreshold = true
    /// Don't raise the same topic again within this many seconds (0 = allow repeats).
    var repeatTopicSeconds: Double = 180
    /// Remarks the model flags as "the same thing" (`sameAs`) are blocked for this long unless escalated to high
    /// (0 = off). Longer than `repeatTopicSeconds` because it targets one specific issue, not a broad topic label.
    var sameThingSeconds: Double = 1800

    private enum CodingKeys: String, CodingKey {
        case maxPerHour, cooldownSeconds, minUrgency, quietWhenFullscreen, quietWhenTyping, adaptiveThreshold
        case repeatTopicSeconds, sameThingSeconds
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InterruptConfig()
        if c.contains(.maxPerHour) {
            maxPerHour = try c.decodeNil(forKey: .maxPerHour) ? nil : c.decode(Int.self, forKey: .maxPerHour)
        } else {
            maxPerHour = d.maxPerHour
        }
        cooldownSeconds = try c.value(.cooldownSeconds, default: d.cooldownSeconds)
        minUrgency = try c.value(.minUrgency, default: d.minUrgency)
        quietWhenFullscreen = try c.value(.quietWhenFullscreen, default: d.quietWhenFullscreen)
        quietWhenTyping = try c.value(.quietWhenTyping, default: d.quietWhenTyping)
        adaptiveThreshold = try c.value(.adaptiveThreshold, default: d.adaptiveThreshold)
        repeatTopicSeconds = try c.value(.repeatTopicSeconds, default: d.repeatTopicSeconds)
        sameThingSeconds = try c.value(.sameThingSeconds, default: d.sameThingSeconds)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let maxPerHour { try c.encode(maxPerHour, forKey: .maxPerHour) } else { try c.encodeNil(forKey: .maxPerHour) }
        try c.encode(cooldownSeconds, forKey: .cooldownSeconds)
        try c.encode(minUrgency, forKey: .minUrgency)
        try c.encode(quietWhenFullscreen, forKey: .quietWhenFullscreen)
        try c.encode(quietWhenTyping, forKey: .quietWhenTyping)
        try c.encode(adaptiveThreshold, forKey: .adaptiveThreshold)
        try c.encode(repeatTopicSeconds, forKey: .repeatTopicSeconds)
        try c.encode(sameThingSeconds, forKey: .sameThingSeconds)
    }
}

struct PrivacyConfig: Codable, Equatable, Sendable {
    var excludedBundleIDs = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.keychainaccess", "com.apple.Passwords",
    ]
    var incognitoKeywords = ["Private Browsing", "Incognito", "InPrivate", "无痕", "隐私浏览"]
    /// Host suffix match, e.g. "bank.com" or "*.bank.com" both match "www.bank.com".
    var sensitiveDomains: [String] = []
    /// Text timeline retention. Screenshots are never stored.
    var journalRetentionDays: Double = 7

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PrivacyConfig()
        excludedBundleIDs = try c.value(.excludedBundleIDs, default: d.excludedBundleIDs)
        incognitoKeywords = try c.value(.incognitoKeywords, default: d.incognitoKeywords)
        sensitiveDomains = try c.value(.sensitiveDomains, default: d.sensitiveDomains)
        journalRetentionDays = try c.value(.journalRetentionDays, default: d.journalRetentionDays)
    }
}

struct HotkeyConfig: Codable, Equatable, Sendable {
    var inputBar = "option+space"
    var togglePause = "ctrl+option+p"
    var pushToTalk = "rightOption"
    var realtime = "ctrl+option+space"

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HotkeyConfig()
        inputBar = try c.value(.inputBar, default: d.inputBar)
        togglePause = try c.value(.togglePause, default: d.togglePause)
        pushToTalk = try c.value(.pushToTalk, default: d.pushToTalk)
        realtime = try c.value(.realtime, default: d.realtime)
    }
}

struct UIConfig: Codable, Equatable, Sendable {
    var captionLingerSeconds: Double = 4
    var transcriptMaxLines = 12
    var speakTypedReplies = false
    /// Proactive remarks: speak them (true) or caption only (false).
    var speakRemarks = true
    /// Her figure parked at the screen edge (click → chat window). Static when idle.
    var showAvatar = true
    /// Use the pictures in ~/.sideray/avatar/ instead of the built-in character.
    var customAvatar = false
    /// App & companion language: "auto" (follows macOS), "zh" (Simplified Chinese), or "en" (English).
    var language: AppLanguageSetting = .auto

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UIConfig()
        captionLingerSeconds = try c.value(.captionLingerSeconds, default: d.captionLingerSeconds)
        transcriptMaxLines = try c.value(.transcriptMaxLines, default: d.transcriptMaxLines)
        speakTypedReplies = try c.value(.speakTypedReplies, default: d.speakTypedReplies)
        speakRemarks = try c.value(.speakRemarks, default: d.speakRemarks)
        showAvatar = try c.value(.showAvatar, default: d.showAvatar)
        customAvatar = try c.value(.customAvatar, default: d.customAvatar)
        language = try c.value(.language, default: d.language)
    }
}

struct VoiceConfig: Codable, Equatable, Sendable {
    /// nil = follow the app language ("zh-CN" for Chinese, "en-US" for English).
    var locale: String? = nil
    /// Local voice (AVSpeechSynthesisVoice identifier). nil = best installed voice for `resolvedLocale`.
    var ttsVoiceIdentifier: String? = nil
    /// Cloud TTS (OpenAI-compatible `/audio/speech`). nil = local voice only. Falls back to local on failure.
    var cloudTTS: CloudTTSConfig? = nil
    /// "local" or "cloud". nil = cloud when `cloudTTS` is configured, else local. Lets the menu switch
    /// to a local voice without throwing the cloud settings away.
    var engine: String? = nil
    /// Local voice speed relative to the system default rate (1.0 = default).
    var rate: Double = 1.08
    var realtimeVoice = "marin"

    var usesCloud: Bool { cloudTTS != nil && engine != "local" }
    var resolvedLocale: String {
        if let l = locale?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty { return l }
        return L10n.current.defaultVoiceLocale
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        locale = try c.decodeIfPresent(String.self, forKey: .locale)
        ttsVoiceIdentifier = try c.decodeIfPresent(String.self, forKey: .ttsVoiceIdentifier)
        cloudTTS = try c.decodeIfPresent(CloudTTSConfig.self, forKey: .cloudTTS)
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        rate = try c.value(.rate, default: 1.08)
        realtimeVoice = try c.value(.realtimeVoice, default: "marin")
    }
}

struct CloudTTSConfig: Codable, Equatable, Sendable {
    /// Provider instance name (base URL + API key come from it).
    var provider: String
    var model: String
    var voice: String = "alloy"
    var speed: Double? = nil
    /// Optional style prompt for models that take one (e.g. gpt-4o-mini-tts `instructions`).
    var instructions: String? = nil

    init(provider: String, model: String, voice: String = "alloy", speed: Double? = nil, instructions: String? = nil) {
        self.provider = provider; self.model = model; self.voice = voice; self.speed = speed; self.instructions = instructions
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        model = try c.decode(String.self, forKey: .model)
        voice = try c.value(.voice, default: "alloy")
        speed = try c.decodeIfPresent(Double.self, forKey: .speed)
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions)
    }
}

struct PerceptionConfig: Codable, Equatable, Sendable {
    var fps: Double = 1
    var batteryFps: Double = 0.5
    var lowPowerFps: Double = 0.2
    /// Screen must be still this long after a change before a keyframe is emitted.
    var settleSeconds: Double = 1.2
    /// Hamming distance (out of 256 dHash bits) from the last keyframe that counts as "significant".
    var changeThreshold = 10
    var maxLongSide = 1280
    var maxJPEGBytes = 100_000

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PerceptionConfig()
        fps = try c.value(.fps, default: d.fps)
        batteryFps = try c.value(.batteryFps, default: d.batteryFps)
        lowPowerFps = try c.value(.lowPowerFps, default: d.lowPowerFps)
        settleSeconds = try c.value(.settleSeconds, default: d.settleSeconds)
        changeThreshold = try c.value(.changeThreshold, default: d.changeThreshold)
        maxLongSide = try c.value(.maxLongSide, default: d.maxLongSide)
        maxJPEGBytes = try c.value(.maxJPEGBytes, default: d.maxJPEGBytes)
    }
}

struct WatcherConfig: Codable, Equatable, Sendable {
    var enabled = true
    /// After an app switch, wait this long (same app still in front) before looking.
    var appSettleSeconds: Double = 2
    /// Periodic look while the user is active (goal-drift checks). 0 = off.
    var heartbeatMinutes: Double = 10
    /// Cost guard: minimum gap between watcher model calls (error / pre-send triggers bypass it).
    var minCallIntervalSeconds: Double = 10
    /// Stop watching after this much user inactivity.
    var idleStopSeconds: Double = 120
    /// Fraction of silent (speak=false) decisions kept in the intervention log for review/replay.
    var sampleSilentRate: Double = 0.05
    var maxTokens = 2048
    var errorRadar = true
    var preSendCheck = true
    var preSendPauseSeconds: Double = 2.5
    var dailyGoalPrompt = true
    /// Auto end-of-day debrief after this local time ("HH:mm"); null = only from the menu.
    var debriefTime: String? = "18:30"
    /// Max wait for `roles.verifier`'s second opinion; on timeout/failure the first verdict stands.
    var verifyTimeoutSeconds: Double = 12
    /// Friend mode: unprompted small talk at natural moments (optional, off by default).
    var companion = CompanionConfig()

    private enum CodingKeys: String, CodingKey {
        case enabled, appSettleSeconds, heartbeatMinutes, minCallIntervalSeconds, idleStopSeconds, sampleSilentRate
        case maxTokens, errorRadar, preSendCheck, preSendPauseSeconds, dailyGoalPrompt, debriefTime
        case verifyTimeoutSeconds, companion
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WatcherConfig()
        companion = try c.value(.companion, default: d.companion)
        enabled = try c.value(.enabled, default: d.enabled)
        appSettleSeconds = try c.value(.appSettleSeconds, default: d.appSettleSeconds)
        heartbeatMinutes = try c.value(.heartbeatMinutes, default: d.heartbeatMinutes)
        minCallIntervalSeconds = try c.value(.minCallIntervalSeconds, default: d.minCallIntervalSeconds)
        idleStopSeconds = try c.value(.idleStopSeconds, default: d.idleStopSeconds)
        sampleSilentRate = try c.value(.sampleSilentRate, default: d.sampleSilentRate)
        maxTokens = try c.value(.maxTokens, default: d.maxTokens)
        errorRadar = try c.value(.errorRadar, default: d.errorRadar)
        preSendCheck = try c.value(.preSendCheck, default: d.preSendCheck)
        preSendPauseSeconds = try c.value(.preSendPauseSeconds, default: d.preSendPauseSeconds)
        dailyGoalPrompt = try c.value(.dailyGoalPrompt, default: d.dailyGoalPrompt)
        verifyTimeoutSeconds = try c.value(.verifyTimeoutSeconds, default: d.verifyTimeoutSeconds)
        debriefTime = c.contains(.debriefTime) ? try c.decodeIfPresent(String.self, forKey: .debriefTime) : d.debriefTime
    }

    /// Explicit `null` for `debriefTime`: a missing key means the default, so "off" must survive a save.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(appSettleSeconds, forKey: .appSettleSeconds)
        try c.encode(heartbeatMinutes, forKey: .heartbeatMinutes)
        try c.encode(minCallIntervalSeconds, forKey: .minCallIntervalSeconds)
        try c.encode(idleStopSeconds, forKey: .idleStopSeconds)
        try c.encode(sampleSilentRate, forKey: .sampleSilentRate)
        try c.encode(maxTokens, forKey: .maxTokens)
        try c.encode(errorRadar, forKey: .errorRadar)
        try c.encode(preSendCheck, forKey: .preSendCheck)
        try c.encode(preSendPauseSeconds, forKey: .preSendPauseSeconds)
        try c.encode(dailyGoalPrompt, forKey: .dailyGoalPrompt)
        try c.encode(debriefTime, forKey: .debriefTime)
        try c.encode(verifyTimeoutSeconds, forKey: .verifyTimeoutSeconds)
        try c.encode(companion, forKey: .companion)
    }
}

/// Friend mode. Defaults follow what companion-app communities reward: few messages, always with a
/// concrete reason, backing off when ignored.
struct CompanionConfig: Codable, Equatable, Sendable {
    var enabled = false
    /// Minimum gap between two small-talk remarks; doubles per ignored remark (up to 8×).
    var minGapMinutes: Double = 30
    var maxPerDay = 6
    /// No small talk in this local time window ("HH:mm"; may wrap midnight). Either nil = no quiet hours.
    var quietStart: String? = "23:00"
    var quietEnd: String? = "09:00"
    /// Mean of the randomized "just chat" moment (exponential, clamped to 15–120 min). 0 = off.
    var ambientMeanMinutes: Double = 45
    /// No input for this long, then activity again → "welcome back" moment.
    var awayMinutes: Double = 10
    /// Continuous non-leisure work this long, then a switch to leisure → "taking a break" moment.
    var focusMinutes: Double = 45
    /// P8: now and then leave a link / video card about one of the user's interests in the inbox (no popup).
    var sharesEnabled = false
    var sharesPerDay = 2
    /// Minimum gap between two delivered shares; doubles per unopened / disliked share (up to 8×).
    var shareGapHours: Double = 4
    /// Small talk may come with a picture (web photo, or AI-drawn when `roles.image` is set up).
    var chatImages = false
    var imagesPerDay = 3

    private enum CodingKeys: String, CodingKey {
        case enabled, minGapMinutes, maxPerDay, quietStart, quietEnd, ambientMeanMinutes, awayMinutes, focusMinutes
        case sharesEnabled, sharesPerDay, shareGapHours, chatImages, imagesPerDay
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CompanionConfig()
        enabled = try c.value(.enabled, default: d.enabled)
        minGapMinutes = try c.value(.minGapMinutes, default: d.minGapMinutes)
        maxPerDay = try c.value(.maxPerDay, default: d.maxPerDay)
        quietStart = c.contains(.quietStart) ? try c.decodeIfPresent(String.self, forKey: .quietStart) : d.quietStart
        quietEnd = c.contains(.quietEnd) ? try c.decodeIfPresent(String.self, forKey: .quietEnd) : d.quietEnd
        ambientMeanMinutes = try c.value(.ambientMeanMinutes, default: d.ambientMeanMinutes)
        awayMinutes = try c.value(.awayMinutes, default: d.awayMinutes)
        focusMinutes = try c.value(.focusMinutes, default: d.focusMinutes)
        sharesEnabled = try c.value(.sharesEnabled, default: d.sharesEnabled)
        sharesPerDay = try c.value(.sharesPerDay, default: d.sharesPerDay)
        shareGapHours = try c.value(.shareGapHours, default: d.shareGapHours)
        chatImages = try c.value(.chatImages, default: d.chatImages)
        imagesPerDay = try c.value(.imagesPerDay, default: d.imagesPerDay)
    }

    /// Explicit `null` for the quiet-hour bounds (missing key = default).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(minGapMinutes, forKey: .minGapMinutes)
        try c.encode(maxPerDay, forKey: .maxPerDay)
        try c.encode(quietStart, forKey: .quietStart)
        try c.encode(quietEnd, forKey: .quietEnd)
        try c.encode(ambientMeanMinutes, forKey: .ambientMeanMinutes)
        try c.encode(awayMinutes, forKey: .awayMinutes)
        try c.encode(focusMinutes, forKey: .focusMinutes)
        try c.encode(sharesEnabled, forKey: .sharesEnabled)
        try c.encode(sharesPerDay, forKey: .sharesPerDay)
        try c.encode(shareGapHours, forKey: .shareGapHours)
        try c.encode(chatImages, forKey: .chatImages)
        try c.encode(imagesPerDay, forKey: .imagesPerDay)
    }
}

struct ActionsConfig: Codable, Equatable, Sendable {
    var enabled = true
    /// Normal-risk actions run after this countdown unless cancelled with Esc. 0 = immediately.
    var normalCountdownSeconds: Double = 1.5
    /// High-risk actions wait this long for confirmation, then are cancelled.
    var confirmTimeoutSeconds: Double = 30
    var maxToolIterations = 8
    var shellTimeoutSeconds: Double = 30
    var maxOutputChars = 8000
    /// Bundle IDs SideRay may watch but never operate (no keys/clicks/AX writes/scripts). Chat apps ban
    /// accounts for automation. [] = no restriction.
    var observeOnlyApps: [String] = ObserveOnly.defaultApps

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ActionsConfig()
        enabled = try c.value(.enabled, default: d.enabled)
        normalCountdownSeconds = try c.value(.normalCountdownSeconds, default: d.normalCountdownSeconds)
        confirmTimeoutSeconds = try c.value(.confirmTimeoutSeconds, default: d.confirmTimeoutSeconds)
        maxToolIterations = try c.value(.maxToolIterations, default: d.maxToolIterations)
        shellTimeoutSeconds = try c.value(.shellTimeoutSeconds, default: d.shellTimeoutSeconds)
        maxOutputChars = try c.value(.maxOutputChars, default: d.maxOutputChars)
        observeOnlyApps = try c.value(.observeOnlyApps, default: d.observeOnlyApps)
    }
}

struct MCPServerConfig: Codable, Equatable, Sendable {
    enum Trust: String, Codable, Sendable {
        case readonly   // only tools annotated readOnlyHint; run without asking
        case ask        // every call needs confirmation
        case auto       // normal-risk countdown
    }
    var command: String?
    var args: [String]?
    var env: [String: String]?
    var url: String?
    var headers: [String: String]?
    var trust: Trust?
    var disabled: Bool?
    /// Resource URIs read into the watcher's context (e.g. today's calendar), refreshed every few minutes.
    var contextResources: [String]?
}

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, default fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

// MARK: - Coding helpers

enum ConfigCodec {
    static func decode(_ data: Data) throws -> SideRayConfig {
        try JSONDecoder().decode(SideRayConfig.self, from: data)
    }

    static func encode(_ config: SideRayConfig) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(config)
    }
}

// MARK: - Store with hot reload

@MainActor
final class ConfigStore {
    private(set) var config: SideRayConfig
    private(set) var lastError: String?
    private var observers: [(SideRayConfig) -> Void] = []
    private var source: DispatchSourceFileSystemObject?
    private let url: URL

    init(url: URL = Paths.config) {
        self.url = url
        self.config = .default
        load(createIfMissing: true)
        watch()
    }

    func onChange(_ handler: @escaping (SideRayConfig) -> Void) {
        observers.append(handler)
    }

    /// Persist a modified config (atomic write; the file watcher then reloads it).
    func save(_ new: SideRayConfig) throws {
        try ConfigCodec.encode(new).write(to: url, options: .atomic)
        if new != config { config = new; observers.forEach { $0(new) } }
    }

    private func load(createIfMissing: Bool) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            guard createIfMissing else { return }
            do {
                try ConfigCodec.encode(.default).write(to: url, options: .atomic)
                Log.config.info("wrote default config to \(self.url.path, privacy: .public)")
            } catch {
                Log.config.error("cannot write default config: \(error.localizedDescription, privacy: .public)")
            }
            config = .default
            return
        }
        do {
            let new = try ConfigCodec.decode(Data(contentsOf: url))
            lastError = nil
            if new != config {
                config = new
                observers.forEach { $0(new) }
            }
        } catch {
            // Keep the previous good config; a half-saved file must not take the app down.
            lastError = "\(error)"
            Log.config.error("config parse failed, keeping previous: \(String(describing: error), privacy: .public)")
        }
    }

    /// Editors usually save atomically (write temp + rename), which invalidates the watched fd,
    /// so on rename/delete we re-open the file and re-arm the watcher.
    private func watch() {
        source?.cancel()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.source else { return }
                let events = source.data
                self.load(createIfMissing: false)
                if events.contains(.rename) || events.contains(.delete) {
                    // Give the editor a moment to finish the rename before re-arming.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        MainActor.assumeIsolated {
                            self.load(createIfMissing: false)
                            self.watch()
                        }
                    }
                }
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }
}
