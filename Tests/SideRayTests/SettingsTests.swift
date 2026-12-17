import Foundation
import AppKit
import Testing
@testable import SideRay

@Suite struct HotkeyRecordingTests {
    @Test func pressedKeysBecomeConfigStrings() {
        #expect(KeyCombo.string(keyCode: 35, modifiers: [.control, .option]) == "ctrl+option+p")
        #expect(KeyCombo.string(keyCode: 49, modifiers: [.option]) == "option+space")
        #expect(KeyCombo.string(keyCode: 36, modifiers: [.command, .shift]) == "shift+cmd+return")
        // Round-trips through the parser used for registration.
        for s in ["ctrl+option+p", "option+space", "shift+cmd+return", "cmd+f5"] {
            let c = KeyCombo.parse(s)!
            #expect(KeyCombo.parse(KeyCombo.string(keyCode: UInt16(c.keyCode), modifiers: c.modifierFlags)!) == c)
        }
    }

    @Test func displayUsesMacSymbols() {
        #expect(KeyCombo.display("ctrl+option+p") == "⌃⌥P")
        #expect(KeyCombo.display("option+space") == "⌥Space")
        #expect(KeyCombo.display("cmd+shift+return") == "⇧⌘↩")
    }
}

@Suite @MainActor struct SettingsModelTests {
    func makeStore() throws -> (ConfigStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("srset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("config.json")
        return (ConfigStore(url: url), url)
    }

    @Test func editsAreWrittenToTheConfigFile() throws {
        let (store, url) = try makeStore()
        let m = SettingsModel(store: store, state: AppState())
        m.config.interrupt.cooldownSeconds = 42
        m.config.actions.observeOnlyApps.append("com.alibaba.DingTalkMac")
        m.saveNow()
        let onDisk = try ConfigCodec.decode(Data(contentsOf: url))
        #expect(onDisk.interrupt.cooldownSeconds == 42)
        #expect(onDisk.actions.observeOnlyApps.contains("com.alibaba.DingTalkMac"))
        #expect(store.config == m.config)                       // app-wide config updated too (hot reload path)
    }

    @Test func externalChangesFlowIntoTheModel() throws {
        let (store, _) = try makeStore()
        let m = SettingsModel(store: store, state: AppState())
        var cfg = store.config
        cfg.watcher.heartbeatMinutes = 7
        try store.save(cfg)                                     // like a hand edit being reloaded
        #expect(m.config.watcher.heartbeatMinutes == 7)
    }

    @Test func providerNamesAreValidated() throws {
        let (store, _) = try makeStore()
        let m = SettingsModel(store: store, state: AppState())
        #expect(m.addProvider("") != nil)
        #expect(m.addProvider("有空格 的") != nil)
        #expect(m.addProvider("claude") != nil)                 // exists in defaults
        #expect(m.addProvider("openrouter") == nil)
        #expect(m.config.providers["openrouter"]?.type == .openaiChat)
    }

    @Test func providersInUseCannotBeRemoved() throws {
        let (store, _) = try makeStore()
        let m = SettingsModel(store: store, state: AppState())
        let used = m.config.roles.chat.provider
        #expect(m.usages(of: used).contains("对话"))
        m.removeProvider(used)
        #expect(m.config.providers[used] != nil)
    }

    @Test func tipsFollowTheUsageUntilChosen() throws {
        let (store, _) = try makeStore()
        let m = SettingsModel(store: store, state: AppState())
        var dev = UsageProfile.fallback
        dev.isDeveloper = true
        #expect(m.tipsAutomatic && !m.tipsOn)
        m.usage = { dev }
        #expect(m.tipsAutomatic && m.tipsOn)                    // automatic: on for someone who codes
        m.tipsOn = false
        #expect(!m.tipsAutomatic && !m.tipsOn && m.config.watcher.tips == false)   // an explicit choice sticks
    }
}

@Suite struct PromptOverrideTests {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("srprompt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func defaultsMatchBuiltIns() throws {
        let d = try tempDir()
        let sys = Persona.system(memoryDir: d)
        #expect(sys.contains("直击要害") && sys.contains("一律不执行"))
        let w = Persona.watcherInstructions(memoryDir: d)
        #expect(w.contains("绝大多数时候应该保持沉默") && w.contains(#""needsDeepLook": false"#))
    }

    @Test func styleOverrideReplacesStyleButKeepsSafetyRule() throws {
        let d = try tempDir()
        try "你是一个说话幽默的助手，叫我小林。".write(to: d.appendingPathComponent("persona.md"), atomically: true, encoding: .utf8)
        let sys = Persona.system(memoryDir: d)
        #expect(sys.contains("叫我小林") && !sys.contains("直击要害"))
        #expect(sys.contains("一律不执行"))                                // injection guard survives
    }

    @Test func criteriaOverrideKeepsTheJSONContract() throws {
        let d = try tempDir()
        try "只在出现报错时开口。".write(to: d.appendingPathComponent("watcher-criteria.md"), atomically: true, encoding: .utf8)
        let w = Persona.watcherInstructions(memoryDir: d)
        #expect(w.contains("只在出现报错时开口") && !w.contains("提醒休息喝水"))
        #expect(w.contains(#"{"prevHandled": "unclear", "seen": "", "speak": false, "needsDeepLook": false"#) && w.contains("只输出一个 JSON 对象"))
    }

    @Test func emptyOverrideFallsBackToDefault() throws {
        let d = try tempDir()
        try "   \n".write(to: d.appendingPathComponent("persona.md"), atomically: true, encoding: .utf8)
        #expect(Persona.system(memoryDir: d).contains("直击要害"))
    }
}

@Suite @MainActor struct SimpleModelSettingsTests {
    func model() throws -> SettingsModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("srsimple-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var cfg = store.config
        cfg.providers["localproxy"] = ProviderConfig(type: .openaiChat, baseURL: "http://127.0.0.1:8080/v1")
        cfg.roles.chat = RoleConfig(provider: "localproxy", model: "m1")
        cfg.roles.watcher = RoleConfig(provider: "localproxy", model: "m1")
        try store.save(cfg)
        return SettingsModel(store: store, state: AppState())
    }

    @Test func modelIDDrivesBothRolesUnlessWatcherOverridden() throws {
        let m = try model()
        m.mainModel = "m2"
        #expect(m.config.roles.chat.model == "m2" && m.config.roles.watcher.model == "m2")
        m.watcherModelOverride = "fast"
        m.mainModel = "m3"
        #expect(m.config.roles.chat.model == "m3" && m.config.roles.watcher.model == "fast")
        m.watcherModelOverride = ""
        #expect(m.config.roles.watcher.model == "m3")
    }

    @Test func thinkingSwitchOnlyTouchesTheWatcher() throws {
        let m = try model()
        m.extraParams = ["temperature": .number(0.3)]
        m.watcherThinkingOff = true
        #expect(m.config.roles.watcher.extraBody?["reasoning_effort"] == .string("none"))
        #expect(m.config.roles.watcher.extraBody?["temperature"] == .number(0.3))
        #expect(m.config.roles.chat.extraBody == ["temperature": .number(0.3)])
        m.watcherThinkingOff = false
        #expect(m.config.roles.watcher.extraBody == ["temperature": .number(0.3)] && !m.watcherThinkingOff)
    }

    @Test func backupIsAddedToBothRolesAndRemovedWhenURLCleared() throws {
        let m = try model()
        m.watcherThinkingOff = true
        m.backupURL = "http://backup/v1"
        m.backupModel = "b1"
        #expect(m.config.roles.chat.fallbacks?.first?.model == "b1")
        #expect(m.config.roles.watcher.fallbacks?.first?.extraBody == SettingsModel.noThinking)
        #expect(m.config.providers[SettingsModel.backupName]?.baseURL == "http://backup/v1")
        m.backupURL = ""
        #expect(m.config.roles.chat.fallbacks == nil && m.config.roles.watcher.fallbacks == nil)
    }

    @Test func editingExtrasKeepsTheDetectedNoThinkingField() throws {
        let m = try model()
        m.config.roles.watcher.extraBody = ["reasoning_effort": .string("none")]    // what the probe found
        m.extraParams = ["temperature": .number(0.3)]
        #expect(m.config.roles.watcher.extraBody == ["temperature": .number(0.3), "reasoning_effort": .string("none")])
        #expect(m.config.roles.watcher.extraBody?["thinking"] == nil)              // not both fields
    }

    @Test func apiFormatFollowsTheAddress() throws {
        let m = try model()
        m.mainURL = "https://api.anthropic.com/v1"
        #expect(m.mainType == .anthropic)
        m.mainURL = "https://generativelanguage.googleapis.com/v1beta"
        #expect(m.mainType == .gemini)
        m.mainURL = "https://api.deepseek.com/v1"
        #expect(m.mainType == .openaiChat)
        m.mainType = .openaiResponses
        m.mainURL = "https://api.openai.com/v1"
        #expect(m.mainType == .openaiResponses)                                    // an explicit Responses choice survives
    }
}

@Suite @MainActor struct CloudVoiceSettingsTests {
    @Test func editingASharedTTSProviderForksItInsteadOfTouchingChat() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("srtts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        var cfg = store.config
        cfg.providers["p1"] = ProviderConfig(type: .openaiChat, baseURL: "http://chat/v1")
        cfg.roles.chat = RoleConfig(provider: "p1", model: "m")
        cfg.voice.cloudTTS = CloudTTSConfig(provider: "p1", model: "t1")
        try store.save(cfg)
        let m = SettingsModel(store: store, state: AppState())

        #expect(m.ttsURL == "http://chat/v1")                      // shows what it currently uses
        m.ttsURL = "http://voice/v1"
        #expect(m.config.providers["p1"]?.baseURL == "http://chat/v1")       // chat untouched
        #expect(m.config.voice.cloudTTS?.provider == SettingsModel.ttsName)
        #expect(m.config.providers[SettingsModel.ttsName]?.baseURL == "http://voice/v1")
        m.ttsModel = "t2"; m.ttsVoice = ""
        #expect(m.config.voice.cloudTTS?.model == "t2" && m.config.voice.cloudTTS?.voice == "alloy")
    }
}
