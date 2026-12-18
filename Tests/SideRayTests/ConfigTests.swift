import Carbon.HIToolbox
import Foundation
import Testing
@testable import SideRay

@Suite struct ConfigDecodingTests {
    @Test func emptyObjectYieldsDefaults() throws {
        let cfg = try ConfigCodec.decode(Data("{}".utf8))
        #expect(cfg == .default)
    }

    @Test func partialOverrideKeepsOtherDefaults() throws {
        let json = #"{"interrupt": {"cooldownSeconds": 0}, "ui": {"speakAnswers": false}}"#
        let cfg = try ConfigCodec.decode(Data(json.utf8))
        #expect(cfg.interrupt.cooldownSeconds == 0)
        #expect(cfg.interrupt.maxPerHour == 4)
        #expect(cfg.interrupt.minUrgency == .medium)
        #expect(cfg.ui.speakAnswers == false)
        #expect(cfg.ui.captionLingerSeconds == 4)
        #expect(cfg.roles == RolesConfig())
    }

    @Test func legacySpeakTypedRepliesIsIgnored() throws {
        // Old configs saved the old default (false) without anyone choosing it: answers are spoken now.
        let cfg = try ConfigCodec.decode(Data(#"{"ui": {"speakTypedReplies": false}}"#.utf8))
        #expect(cfg.ui.speakAnswers == true)
    }

    @Test func nullMaxPerHourMeansUnlimited() throws {
        let cfg = try ConfigCodec.decode(Data(#"{"interrupt": {"maxPerHour": null}}"#.utf8))
        #expect(cfg.interrupt.maxPerHour == nil)
    }

    @Test func unlimitedSurvivesRoundTrip() throws {
        var cfg = SideRayConfig.default
        cfg.interrupt.maxPerHour = nil
        let data = try ConfigCodec.encode(cfg)
        #expect(String(decoding: data, as: UTF8.self).contains(#""maxPerHour" : null"#))
        #expect(try ConfigCodec.decode(data) == cfg)
    }

    @Test func openAICompatibleProvider() throws {
        let json = #"""
        {"providers": {"deepseek": {"type": "openai_chat", "baseURL": "https://api.deepseek.com/v1", "model": "deepseek-chat"}},
         "roles": {"chat": {"provider": "deepseek", "model": "deepseek-chat"}}}
        """#
        let cfg = try ConfigCodec.decode(Data(json.utf8))
        #expect(cfg.providers["deepseek"]?.type == .openaiChat)
        #expect(cfg.providers["claude"] == nil) // providers map replaces, not merges
        #expect(cfg.roles.chat.provider == "deepseek")
        #expect(cfg.roles.watcher.model == "claude-haiku-5-5")
    }

    @Test func invalidJSONThrows() {
        #expect(throws: (any Error).self) { try ConfigCodec.decode(Data("{".utf8)) }
    }
}

@Suite @MainActor struct ConfigStoreTests {
    private func tempConfigURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sideray-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    @Test func createsDefaultFileWhenMissing() throws {
        let url = tempConfigURL()
        let store = ConfigStore(url: url)
        #expect(store.config == .default)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try ConfigCodec.decode(Data(contentsOf: url)) == .default)
    }

    @Test func hotReloadsOnAtomicSave() async throws {
        let url = tempConfigURL()
        let store = ConfigStore(url: url)
        var seen: SideRayConfig?
        store.onChange { seen = $0 }

        // Atomic write = temp file + rename, like most editors.
        try Data(#"{"interrupt": {"maxPerHour": null}}"#.utf8).write(to: url, options: .atomic)

        for _ in 0..<40 where seen == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen?.interrupt.maxPerHour == nil)
        #expect(store.config.interrupt.maxPerHour == nil)

        // Watcher must be re-armed after the rename: a second save is also picked up.
        seen = nil
        try Data(#"{"interrupt": {"maxPerHour": 9}}"#.utf8).write(to: url, options: .atomic)
        for _ in 0..<40 where seen == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(store.config.interrupt.maxPerHour == 9)
    }

    @Test func brokenFileKeepsPreviousConfig() async throws {
        let url = tempConfigURL()
        try Data(#"{"ui": {"transcriptMaxLines": 7}}"#.utf8).write(to: url)
        let store = ConfigStore(url: url)
        #expect(store.config.ui.transcriptMaxLines == 7)

        try Data("{ not json".utf8).write(to: url, options: .atomic)
        for _ in 0..<40 where store.lastError == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(store.lastError != nil)
        #expect(store.config.ui.transcriptMaxLines == 7)
    }
}

@Suite struct KeyComboTests {
    @Test func parsesPauseDefault() throws {
        let c = try #require(KeyCombo.parse("ctrl+option+p"))
        #expect(c.keyCode == UInt32(kVK_ANSI_P))
        #expect(c.carbonModifiers == UInt32(controlKey | optionKey))
        #expect(c.keyEquivalent == "p")
    }

    @Test func parsesSpaceAndIsCaseInsensitive() throws {
        let c = try #require(KeyCombo.parse("Option+Space"))
        #expect(c.keyCode == UInt32(kVK_Space))
        #expect(c.carbonModifiers == UInt32(optionKey))
        let k = try #require(KeyCombo.parse("Cmd + Shift + K"))
        #expect(k.carbonModifiers == UInt32(cmdKey | shiftKey))
    }

    @Test func parsesStopSpeechDefaultAndModifiedEscape() throws {
        let def = try #require(KeyCombo.parse(HotkeyConfig().stopSpeech))
        #expect(def.keyCode == UInt32(kVK_ANSI_S))
        #expect(def.carbonModifiers == UInt32(controlKey | optionKey))

        let esc = try #require(KeyCombo.parse("option+escape"))
        #expect(esc.keyCode == UInt32(kVK_Escape))
        #expect(esc.carbonModifiers == UInt32(optionKey))
        #expect(KeyCombo.display("option+escape") == "⌥⎋")
    }

    @Test func stopSpeechHotkeyDefaultsForOlderConfigs() throws {
        let cfg = try ConfigCodec.decode(Data(#"{"hotkeys":{"inputBar":"cmd+k"}}"#.utf8))
        #expect(cfg.hotkeys.inputBar == "cmd+k")
        #expect(cfg.hotkeys.stopSpeech == "ctrl+option+s")
    }

    @Test func rejectsGarbage() {
        #expect(KeyCombo.parse("hyper+p") == nil)
        #expect(KeyCombo.parse("ctrl+") == nil)
        #expect(KeyCombo.parse("ctrl+nosuchkey") == nil)
    }
}

@Suite struct VoiceSelectionTests {
    @Test func engineDefaultsToCloudWhenConfigured() throws {
        let cloud = try ConfigCodec.decode(Data(#"{"voice":{"cloudTTS":{"provider":"localproxy","model":"t"}}}"#.utf8))
        #expect(cloud.voice.usesCloud)
        let local = try ConfigCodec.decode(Data(#"{"voice":{"engine":"local","cloudTTS":{"provider":"localproxy","model":"t"}}}"#.utf8))
        #expect(!local.voice.usesCloud && local.voice.cloudTTS != nil)     // cloud settings kept for switching back
        #expect(!SideRayConfig.default.voice.usesCloud)
    }

    @Test func engineSurvivesRoundTrip() throws {
        var cfg = SideRayConfig.default
        cfg.voice.engine = "local"
        cfg.voice.ttsVoiceIdentifier = "com.apple.voice.premium.zh-CN.Lili"
        let back = try ConfigCodec.decode(try ConfigCodec.encode(cfg))
        #expect(back.voice.engine == "local" && back.voice.ttsVoiceIdentifier == cfg.voice.ttsVoiceIdentifier)
    }

    @Test func menuOrderIsLanguageThenBestQuality() {
        let e = { (n: String, l: String, q: Int) in VoiceCatalog.Entry(identifier: n, name: n, language: l, quality: q) }
        let sorted = [e("Samantha", "en-US", 1), e("Tingting", "zh-CN", 1), e("Ava", "en-US", 3), e("Lili", "zh-CN", 3)]
            .sorted(by: VoiceCatalog.menuOrder).map(\.name)
        #expect(sorted == ["Lili", "Tingting", "Ava", "Samantha"])
    }

    @Test func dedupeKeepsTheFullerVoice() {
        let a = VoiceCatalog.Entry(identifier: "com.apple.voice.super-compact.zh-CN.Tingting", name: "Tingting", language: "zh-CN", quality: 1)
        let b = VoiceCatalog.Entry(identifier: "com.apple.voice.compact.zh-CN.Tingting", name: "Tingting", language: "zh-CN", quality: 1)
        #expect(VoiceCatalog.dedupe([a, b].sorted(by: VoiceCatalog.menuOrder)).map(\.identifier) == [b.identifier])
    }
}
