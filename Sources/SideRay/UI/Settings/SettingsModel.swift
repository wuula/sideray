import AppKit
import Combine
import ServiceManagement

/// Backing state of the settings window. Edits a draft of the config and writes it back to
/// `config.json` (debounced) through `ConfigStore.save`, so the file stays the single source of truth:
/// hand edits to the file show up here, and changes made here hot-reload like hand edits.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var config: SideRayConfig {
        didSet {
            if config.ui.language != oldValue.ui.language {
                L10n.apply(config.ui.language)
            }
            if config != oldValue { scheduleSave() }
        }
    }
    @Published private(set) var saveError: String?
    @Published private(set) var launchAtLogin = false
    @Published private(set) var launchAtLoginNote: String?
    @Published var todayGoal = ""
    @Published private(set) var latency: [ModelRole: String] = [:]
    @Published private(set) var keyVersion = 0          // bump to refresh "key set" marks
    @Published var tab = 0
    @Published var ttsStatus: String?
    @Published var realtimeStatus: String?
    @Published var liveStatus: String?
    @Published var imageStatus: String?
    @Published var imagePreview: Data?

    let state: AppState
    private let store: ConfigStore
    private var saveTask: Task<Void, Never>?
    /// Settings UI wants the global hotkeys off while recording a new one (else Carbon eats the keys).
    var suspendHotkeys: (Bool) -> Void = { _ in }
    var previewVoice: () -> Void = {}
    /// Latest (privacy-checked) keyframe, for the Live test.
    var latestFrame: () -> Data? = { nil }
    /// Long-term memory store (shared with the app; nil in contexts without one).
    var memory: MemoryStore?
    /// Her face (for the preview) and how to reload the custom look after its files change.
    var avatar: AvatarModel?
    var reloadAvatar: () -> Void = {}
    @Published var avatarStatus: String?

    /// One-off actions that used to live in the menu bar.
    struct Actions {
        var debrief: () -> Void = {}
        var review: () -> Void = {}
        var permissions: () -> Void = {}
        var exportKeyframe: () -> Void = {}
    }
    var actions = Actions()

    init(store: ConfigStore, state: AppState) {
        self.store = store
        self.state = state
        self.config = store.config
        store.onChange { [weak self] new in
            // External edit (or our own save echoing back). Don't clobber a pending local edit.
            guard let self, self.saveTask == nil, new != self.config else { return }
            self.config = new
            self.saveTask?.cancel(); self.saveTask = nil      // that assignment scheduled a save; drop it
        }
        refreshLaunchAtLogin()
        loadGoal()
    }

    // MARK: Save

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            self.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard config != store.config else { return }       // nothing changed: leave the file (and its formatting) alone
        do {
            try store.save(config)
            saveError = nil
        } catch {
            saveError = L10n.s("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)")
        }
    }

    var configPath: String { Paths.config.path }
    func openConfigFile() { saveNow(); NSWorkspace.shared.open(Paths.config) }
    func openDataDir() { NSWorkspace.shared.open(Paths.home) }

    // MARK: Avatar

    /// Pick a picture → copied into ~/.sideray/avatar/ as idle.<ext> (other mood pictures there stay).
    func chooseAvatarImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = L10n.s("选一张图片作为她的形象（透明背景的 PNG 效果最好；普通照片会裁成圆形）",
                               "Choose an image for her avatar (transparent PNG works best; regular photos are cropped into a circle)")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AvatarSkin.install(url, into: Paths.avatarDir)
        } catch {
            avatarStatus = L10n.s("复制失败：\(error.localizedDescription)", "Copy failed: \(error.localizedDescription)"); return
        }
        useCustomAvatar(true)
    }

    func useCustomAvatar(_ on: Bool) {
        if on && AvatarSkin.load(from: Paths.avatarDir) == nil {
            avatarStatus = L10n.s("形象文件夹里没有能用的图片", "No usable images found in the avatar folder"); return
        }
        avatarStatus = nil
        config.ui.customAvatar = on
        saveNow()
        reloadAvatar()
    }

    /// For per-mood pictures (idle / listening / thinking / speaking / sharing / sleeping).
    func openAvatarFolder() {
        try? FileManager.default.createDirectory(at: Paths.avatarDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Paths.avatarDir)
    }

    // MARK: Launch at login

    func refreshLaunchAtLogin() {
        let s = SMAppService.mainApp.status
        launchAtLogin = s == .enabled
        launchAtLoginNote = s == .requiresApproval
            ? L10n.s("需要在 系统设置 → 通用 → 登录项 里允许 SideRay",
                     "Allow SideRay in System Settings → General → Login Items")
            : nil
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            launchAtLoginNote = L10n.s("设置失败：\(error.localizedDescription)", "Failed: \(error.localizedDescription)")
        }
        refreshLaunchAtLogin()
    }

    // MARK: Today's goal (memory/today.md)

    func loadGoal() {
        guard DailyGoalStore.writtenToday, let s = try? String(contentsOf: DailyGoalStore.url, encoding: .utf8) else {
            todayGoal = ""; return
        }
        // Stored as "# yyyy-mm-dd\n- goal" — show just the goal lines.
        todayGoal = s.split(separator: "\n").filter { !$0.hasPrefix("# ") }
            .map { $0.hasPrefix("- ") ? String($0.dropFirst(2)) : String($0) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func saveGoal() {
        let t = todayGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { try? FileManager.default.removeItem(at: DailyGoalStore.url) } else { DailyGoalStore.write(t) }
    }

    // MARK: Prompt files (memory/*.md)

    private func promptURL(_ f: Persona.File) -> URL { Paths.memoryDir.appendingPathComponent(f.rawValue) }

    func isPromptCustomized(_ f: Persona.File) -> Bool { FileManager.default.fileExists(atPath: promptURL(f).path) }

    /// File content, or the built-in text for files that replace one.
    func loadPrompt(_ f: Persona.File) -> String {
        if let s = try? String(contentsOf: promptURL(f), encoding: .utf8),
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        return f.builtIn ?? ""
    }

    /// Saving the unchanged built-in text (or nothing) removes the override instead of freezing a copy.
    func savePrompt(_ f: Persona.File, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t == f.builtIn?.trimmingCharacters(in: .whitespacesAndNewlines) {
            resetPrompt(f); return
        }
        try? FileManager.default.createDirectory(at: Paths.memoryDir, withIntermediateDirectories: true)
        try? Data((t + "\n").utf8).write(to: promptURL(f), options: .atomic)
    }

    func resetPrompt(_ f: Persona.File) { try? FileManager.default.removeItem(at: promptURL(f)) }

    // MARK: Providers / keys

    var providerNames: [String] { config.providers.keys.sorted() }

    func hasKey(_ provider: String) -> Bool { _ = keyVersion; return KeyStore.hasKey(for: provider) }

    func setKey(_ key: String, for provider: String) {
        KeyStore.setAPIKey(key, for: provider)
        keyVersion += 1
    }

    /// Where a provider is referenced (so it can't be deleted out from under a role).
    func usages(of provider: String) -> [String] {
        var u: [String] = []
        if config.roles.watcher.provider == provider { u.append(L10n.s("后台判断", "Watcher")) }
        if config.roles.chat.provider == provider { u.append(L10n.s("对话", "Chat")) }
        if config.roles.realtime?.provider == provider { u.append(L10n.s("实时语音", "Realtime Voice")) }
        if config.roles.live?.provider == provider { u.append(L10n.s("实时画面", "Live Vision")) }
        if config.roles.verifier?.provider == provider { u.append(L10n.s("复核", "Verifier")) }
        if (config.roles.watcher.fallbacks ?? []).contains(where: { $0.provider == provider }) { u.append(L10n.s("后台判断的备用", "Watcher Fallback")) }
        if (config.roles.chat.fallbacks ?? []).contains(where: { $0.provider == provider }) { u.append(L10n.s("对话的备用", "Chat Fallback")) }
        if config.voice.cloudTTS?.provider == provider { u.append(L10n.s("云端语音", "Cloud Voice")) }
        return u
    }

    func addProvider(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return L10n.s("名字不能为空", "Name cannot be empty") }
        guard n.range(of: #"^[A-Za-z0-9_\-]+$"#, options: .regularExpression) != nil else {
            return L10n.s("名字只能用英文字母、数字、- 和 _", "Name may only contain letters, digits, - and _")
        }
        guard config.providers[n] == nil else {
            return L10n.s("已经有叫 \(n) 的服务了", "A provider named \(n) already exists")
        }
        config.providers[n] = ProviderConfig(type: .openaiChat, baseURL: "https://", supportsVision: true, supportsTools: true)
        return nil
    }

    func removeProvider(_ name: String) {
        guard usages(of: name).isEmpty else { return }
        config.providers[name] = nil
        KeyStore.setAPIKey("", for: name)
    }

    // MARK: Latency test

    /// One tiny request through the real role chain (fallbacks included): first token + total time.
    func testLatency(_ role: ModelRole) {
        saveNow()
        latency[role] = L10n.s("测试中…", "Testing…")
        let cfg = config
        Task { [weak self] in
            let result: String
            do {
                let r = try ProviderFactory.resolve(role, config: cfg)
                let req = LLMRequest(
                    model: r.model,
                    system: L10n.s("你是测速脚本。", "You are a latency test script."),
                    messages: [.user(L10n.s("只回复两个字：收到", "Reply with only one word: ok"))],
                    maxTokens: 64, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
                let t0 = Date()
                var first: Date?
                var text = ""
                for try await ev in r.provider.stream(req) {
                    if case .textDelta(let t) = ev { if first == nil { first = Date() }; text += t }
                }
                let ms = { (d: Date?) in d.map { "\(Int($0.timeIntervalSince(t0) * 1000))ms" } ?? "-" }
                result = text.isEmpty
                    ? L10n.s("没有返回文字（总耗时 \(ms(Date()))）", "No text returned (total \(ms(Date())))")
                    : L10n.s("首字 \(ms(first)) · 总计 \(ms(Date()))", "First token \(ms(first)) · Total \(ms(Date()))")
            } catch {
                result = L10n.s("失败：\(String(describing: error).prefix(120))", "Failed: \(String(describing: error).prefix(120))")
            }
            self?.latency[role] = result
        }
    }

    // MARK: Apps

    struct AppInfo: Identifiable, Hashable {
        let bundleID: String
        let name: String
        var id: String { bundleID }
    }

    static func appInfo(_ bundleID: String) -> AppInfo {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return AppInfo(bundleID: bundleID, name: name)
        }
        return AppInfo(bundleID: bundleID, name: bundleID)
    }

    static func icon(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// Running regular apps (for "add from running apps" menus), minus SideRay itself.
    static func runningApps() -> [AppInfo] {
        let me = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> AppInfo? in
                guard let id = app.bundleIdentifier, id != me, seen.insert(id).inserted else { return nil }
                return AppInfo(bundleID: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func openVoiceSettings() {
        for u in ["x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent",
                  "x-apple.systempreferences:com.apple.Accessibility-Settings.extension"] {
            if let url = URL(string: u), NSWorkspace.shared.open(url) { return }
        }
    }
}


// MARK: - Simplified model settings
//
// The UI shows one service (Base URL + API Key + model ID) used by both roles, a "no thinking for
// the watcher" switch, and an optional backup. These helpers map that onto providers/roles/fallbacks.

extension SettingsModel {
    static let noThinking: [String: JSONValue] = [
        "reasoning_effort": .string("none"),                 // OpenAI-style / localproxy
        "thinking": .object(["type": .string("disabled")]),  // DeepSeek / Anthropic-style
    ]
    static let backupName = "backup"

    var mainProvider: String { config.roles.chat.provider }
    var backupProvider: String? { config.roles.chat.fallbacks?.first?.provider }

    var mainType: ProviderType {
        get { config.providers[mainProvider]?.type ?? .openaiChat }
        set { editMain { $0.type = newValue } }
    }

    var mainURL: String {
        get { config.providers[mainProvider]?.baseURL ?? "" }
        set { editMain { $0.baseURL = newValue.isEmpty ? nil : newValue } }
    }

    var mainModel: String {
        get { config.roles.chat.model }
        set {
            let watcherFollows = watcherModelOverride.isEmpty
            config.roles.chat.model = newValue
            config.roles.watcher.provider = mainProvider
            if watcherFollows { config.roles.watcher.model = newValue }
        }
    }

    /// Empty = the watcher uses the same model as chat.
    var watcherModelOverride: String {
        get { config.roles.watcher.model == config.roles.chat.model ? "" : config.roles.watcher.model }
        set {
            config.roles.watcher.provider = mainProvider
            config.roles.watcher.model = newValue.isEmpty ? config.roles.chat.model : newValue
        }
    }

    var watcherThinkingOff: Bool {
        get {
            let e = config.roles.watcher.extraBody ?? [:]
            return e["reasoning_effort"] == .string("none") || e["thinking"] == .object(["type": .string("disabled")])
        }
        set { applyExtras(chat: extraParams, thinkingOff: newValue) }
    }

    /// Extra request fields for both roles (the no-thinking fields are managed by the switch).
    var extraParams: [String: JSONValue]? {
        get { config.roles.chat.extraBody }
        set { applyExtras(chat: newValue, thinkingOff: watcherThinkingOff) }
    }

    var backupURL: String {
        get { backupProvider.flatMap { config.providers[$0]?.baseURL } ?? "" }
        set { setBackup(url: newValue, model: backupModel) }
    }

    var backupModel: String {
        get { config.roles.chat.fallbacks?.first?.model ?? "" }
        set { setBackup(url: backupURL, model: newValue) }
    }

    private func editMain(_ f: (inout ProviderConfig) -> Void) {
        var p = config.providers[mainProvider] ?? ProviderConfig(type: .openaiChat, supportsVision: true, supportsTools: true)
        f(&p)
        config.providers[mainProvider] = p
        config.roles.watcher.provider = mainProvider
    }

    private func applyExtras(chat: [String: JSONValue]?, thinkingOff: Bool) {
        var cfg = config
        cfg.roles.chat.extraBody = (chat?.isEmpty ?? true) ? nil : chat
        var w = chat ?? [:]
        if thinkingOff { w.merge(Self.noThinking) { _, new in new } }
        cfg.roles.watcher.extraBody = w.isEmpty ? nil : w
        if var f = cfg.roles.watcher.fallbacks, !f.isEmpty {
            f[0].extraBody = thinkingOff ? Self.noThinking : nil
            cfg.roles.watcher.fallbacks = f
        }
        config = cfg
    }

    /// Empty URL removes the backup from both roles (the provider entry is kept in config).
    private func setBackup(url: String, model: String) {
        var cfg = config
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty else {
            cfg.roles.chat.fallbacks = nil
            cfg.roles.watcher.fallbacks = nil
            config = cfg
            return
        }
        let name = backupProvider ?? Self.backupName
        var p = cfg.providers[name] ?? ProviderConfig(type: .openaiChat, supportsVision: true, supportsTools: true)
        p.baseURL = u
        cfg.providers[name] = p
        cfg.roles.chat.fallbacks = [FallbackRef(provider: name, model: model)]
        cfg.roles.watcher.fallbacks = [FallbackRef(provider: name, model: model,
                                                   extraBody: watcherThinkingOff ? Self.noThinking : nil)]
        config = cfg
    }

    // MARK: Cloud voice (OpenAI-compatible /audio/speech)
    //
    // Uses its own provider entry ("tts") so editing its URL/key never touches the chat service. A config
    // that still shares a chat provider is forked on first edit (the key is copied along).

    static let ttsName = "tts"

    private var ttsShared: Bool {
        guard let p = config.voice.cloudTTS?.provider else { return true }
        return p == mainProvider || p == backupProvider || config.providers[p] == nil
    }

    /// Make sure cloud TTS has a dedicated provider; returns its name.
    @discardableResult
    func ensureDedicatedTTS() -> String {
        var cfg = config
        var tts = cfg.voice.cloudTTS ?? CloudTTSConfig(provider: Self.ttsName, model: "")
        if ttsShared {
            let old = tts.provider
            let template = cfg.providers[old]
            cfg.providers[Self.ttsName] = ProviderConfig(type: .openaiChat, baseURL: template?.baseURL,
                                                         headers: template?.headers)
            if !KeyStore.hasKey(for: Self.ttsName), let k = KeyStore.apiKey(for: old) { KeyStore.setAPIKey(k, for: Self.ttsName) }
            tts.provider = Self.ttsName
        }
        cfg.voice.cloudTTS = tts
        if cfg != config { config = cfg }
        return tts.provider
    }

    var ttsProvider: String { config.voice.cloudTTS?.provider ?? Self.ttsName }

    var ttsURL: String {
        get { config.voice.cloudTTS.flatMap { config.providers[$0.provider]?.baseURL } ?? "" }
        set {
            let name = ensureDedicatedTTS()
            config.providers[name]?.baseURL = newValue.isEmpty ? nil : newValue
        }
    }

    var ttsModel: String {
        get { config.voice.cloudTTS?.model ?? "" }
        set { ensureDedicatedTTS(); config.voice.cloudTTS?.model = newValue }
    }

    var ttsVoice: String {
        get { config.voice.cloudTTS?.voice ?? "alloy" }
        set { ensureDedicatedTTS(); config.voice.cloudTTS?.voice = newValue.isEmpty ? "alloy" : newValue }
    }

    func setTTSKey(_ key: String) {
        let name = ensureDedicatedTTS()
        setKey(key, for: name)
    }

    /// Synthesize one sentence with the current cloud settings and report the outcome.
    func testCloudVoice() {
        saveNow()
        ttsStatus = L10n.s("合成中…", "Synthesizing…")
        guard let cloud = Coordinator.cloudTTS(config) else {
            ttsStatus = L10n.s("还没填完：需要 Base URL 和模型", "Incomplete: Base URL and model are required")
            return
        }
        Task { [weak self] in
            let t0 = Date()
            let sample = L10n.s("你好，我是 SideRay。", "Hi, I'm SideRay.")
            let r = await SpeechOutput.fetchResult(sample, cloud)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            switch r {
            case .success: self?.ttsStatus = L10n.s("✓ 合成成功（\(ms) ms）", "✓ Success (\(ms) ms)")
            case .failure(let f): self?.ttsStatus = L10n.s("✗ 失败：\(f.message)（会改用本机声音）", "✗ Failed: \(f.message) (will fall back to local voice)")
            }
        }
    }

    // MARK: Proactive frequency preset

    enum Frequency: String, CaseIterable { case active, balanced, quiet }

    var frequency: Frequency {
        get {
            switch config.interrupt.minUrgency {
            case .low: .active
            case .medium: .balanced
            case .high: .quiet
            }
        }
        set {
            switch newValue {
            case .active: config.interrupt.minUrgency = .low; config.interrupt.cooldownSeconds = 60; config.interrupt.maxPerHour = 12
            case .balanced: config.interrupt.minUrgency = .medium; config.interrupt.cooldownSeconds = 180; config.interrupt.maxPerHour = 6
            case .quiet: config.interrupt.minUrgency = .high; config.interrupt.cooldownSeconds = 600; config.interrupt.maxPerHour = 3
            }
        }
    }
}

// MARK: - 实时（可选，默认关闭）

extension SettingsModel {
    static let realtimeName = "realtime"
    static let liveName = "gemini-live"

    // Realtime voice (OpenAI Realtime over WebSocket)

    var realtimeOn: Bool {
        get { config.roles.realtime?.isOn ?? false }
        set {
            if newValue {
                if config.roles.realtime == nil {
                    if config.providers[Self.realtimeName] == nil {
                        config.providers[Self.realtimeName] = ProviderConfig(type: .openaiChat, baseURL: "https://api.openai.com/v1")
                    }
                    config.roles.realtime = RoleConfig(provider: Self.realtimeName, model: "gpt-realtime")
                }
                config.roles.realtime?.enabled = true
            } else {
                config.roles.realtime?.enabled = false     // keep the settings for next time
            }
        }
    }

    var realtimeProvider: String { config.roles.realtime?.provider ?? Self.realtimeName }

    var realtimeURL: String {
        get { config.providers[realtimeProvider]?.baseURL ?? "" }
        set { config.providers[realtimeProvider]?.baseURL = newValue.isEmpty ? nil : newValue }
    }

    var realtimeModel: String {
        get { config.roles.realtime?.model ?? "" }
        set { config.roles.realtime?.model = newValue }
    }

    func testRealtime() {
        saveNow()
        realtimeStatus = L10n.s("连接中…", "Connecting…")
        let cfg = config
        Task { [weak self] in self?.realtimeStatus = await RealtimeFactory.probe(config: cfg) }
    }

    // AI drawing (OpenAI-compatible images API) for pictures in small talk

    static let imageName = "image"

    var imageOn: Bool {
        get { config.roles.image?.isOn ?? false }
        set {
            if newValue {
                if config.roles.image == nil {
                    if config.providers[Self.imageName] == nil {
                        config.providers[Self.imageName] = ProviderConfig(type: .openaiChat, baseURL: "https://api.openai.com/v1")
                    }
                    config.roles.image = RoleConfig(provider: Self.imageName, model: "gpt-image-1")
                }
                config.roles.image?.enabled = true
            } else {
                config.roles.image?.enabled = false
            }
        }
    }

    var imageProvider: String { config.roles.image?.provider ?? Self.imageName }

    var imageURL: String {
        get { config.providers[imageProvider]?.baseURL ?? "" }
        set { config.providers[imageProvider]?.baseURL = newValue.isEmpty ? nil : newValue }
    }

    var imageModel: String {
        get { config.roles.image?.model ?? "" }
        set { config.roles.image?.model = newValue }
    }

    /// `size` request field ("1024x1024"); empty = provider default (the field is then sent as 1024x1024).
    var imageSize: String {
        get { if case .string(let s)? = config.roles.image?.extraBody?["size"] { return s } else { return "" } }
        set {
            var extra = config.roles.image?.extraBody ?? [:]
            extra["size"] = newValue.isEmpty ? nil : .string(newValue)
            config.roles.image?.extraBody = extra.isEmpty ? nil : extra
        }
    }

    func testImage() {
        saveNow()
        imageStatus = L10n.s("画图中…（可能要几十秒）", "Generating… (may take a while)")
        imagePreview = nil
        let cfg = config
        Task { [weak self] in
            let t0 = Date()
            do {
                let prompt = L10n.s("一杯冒着热气的手冲咖啡，扁平插画风格，暖色调",
                                    "A steaming cup of pour-over coffee, flat illustration style, warm tones")
                let data = try await ChatImages.generate(prompt: prompt, config: cfg)
                let secs = String(format: "%.1f", Date().timeIntervalSince(t0))
                if let (w, h) = ChatImages.size(data) {
                    self?.imageStatus = L10n.s("成功：\(w)×\(h)，用时 \(secs) 秒", "Success: \(w)×\(h) in \(secs)s")
                    self?.imagePreview = data
                } else {
                    self?.imageStatus = L10n.s("返回的不是图片", "Response is not a valid image")
                }
            } catch {
                self?.imageStatus = L10n.s("失败：\(error)", "Failed: \(error)")
            }
        }
    }

    // Live screen stream (Gemini Live) for the proactive watcher

    var liveOn: Bool {
        get { config.roles.live?.isOn ?? false }
        set {
            if newValue {
                if config.roles.live == nil {
                    if config.providers[Self.liveName] == nil {
                        config.providers[Self.liveName] = ProviderConfig(type: .gemini)
                    }
                    config.roles.live = RoleConfig(provider: Self.liveName, model: LiveCodec.defaultModel)
                }
                config.roles.live?.enabled = true
            } else {
                config.roles.live?.enabled = false
            }
        }
    }

    var liveProvider: String { config.roles.live?.provider ?? Self.liveName }

    var liveModel: String {
        get { config.roles.live?.model ?? "" }
        set { config.roles.live?.model = newValue }
    }

    var liveURL: String {
        get { config.providers[liveProvider]?.baseURL ?? "" }
        set { config.providers[liveProvider]?.baseURL = newValue.isEmpty ? nil : newValue }
    }

    func testLive() {
        saveNow()
        liveStatus = L10n.s("连接中…", "Connecting…")
        let cfg = config
        let frame = latestFrame()
        Task { [weak self] in self?.liveStatus = await LiveFactory.probe(config: cfg, frame: frame) }
    }
}
