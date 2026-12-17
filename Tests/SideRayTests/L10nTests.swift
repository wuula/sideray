import Foundation
import Testing
@testable import SideRay

@Suite struct L10nTests {
    @Test func resolvesAutoFromPreferredLanguages() {
        #expect(AppLanguage.resolve(setting: .auto, preferredLanguages: ["en-US", "zh-Hans"], envOverride: nil) == .en)
        #expect(AppLanguage.resolve(setting: .auto, preferredLanguages: ["zh-Hans-CN", "en-US"], envOverride: nil) == .zh)
        #expect(AppLanguage.resolve(setting: .auto, preferredLanguages: ["ja-JP"], envOverride: nil) == .en)
        #expect(AppLanguage.resolve(setting: .auto, preferredLanguages: [], envOverride: nil) == .en)
    }

    @Test func explicitSettingAndEnvOverrideWin() {
        #expect(AppLanguage.resolve(setting: .en, preferredLanguages: ["zh-Hans"], envOverride: nil) == .en)
        #expect(AppLanguage.resolve(setting: .zh, preferredLanguages: ["en-US"], envOverride: nil) == .zh)
        #expect(AppLanguage.resolve(setting: .zh, preferredLanguages: ["zh-Hans"], envOverride: "en") == .en)
        #expect(AppLanguage.resolve(setting: .en, preferredLanguages: ["en-US"], envOverride: "zh-CN") == .zh)
    }

    @Test func languageConfigRoundTripsAndDefaultsToAuto() throws {
        let empty = try ConfigCodec.decode(Data("{}".utf8))
        #expect(empty.ui.language == .auto)
        #expect(empty.voice.locale == nil)

        var cfg = SideRayConfig.default
        cfg.ui.language = .en
        cfg.voice.locale = "en-GB"
        let back = try ConfigCodec.decode(try ConfigCodec.encode(cfg))
        #expect(back.ui.language == .en)
        #expect(back.voice.locale == "en-GB")
    }

    @Test func voiceLocaleFollowsAppLanguageWhenUnset() {
        let cfg = VoiceConfig()
        L10n.withLanguage(.en) {
            #expect(cfg.resolvedLocale == "en-US")
        }
        L10n.withLanguage(.zh) {
            #expect(cfg.resolvedLocale == "zh-CN")
        }
        var explicit = VoiceConfig()
        explicit.locale = "en-GB"
        L10n.withLanguage(.zh) {
            #expect(explicit.resolvedLocale == "en-GB")
        }
    }

    @MainActor @Test func englishPromptsAndUIHaveNoChineseLeakage() {
        L10n.withLanguage(.en) {
            #expect(Persona.defaultStyle.contains("Speak English"))
            #expect(Persona.safetyRules.contains("untrusted context"))
            #expect(Persona.watcherFormat.contains("Output a single JSON object"))
            #expect(Persona.companionFormat.contains("one casual English sentence"))
            #expect(Persona.companionImageRules(web: true, generate: true).contains("Never draw the user"))
            #expect(Prompting.explainQuestion.contains("noteworthy"))
            #expect(SettingsPage.general.title == "General")
            #expect(SettingsPage.privacy.title == "Privacy & Actions")
            #expect(SettingsHelp.companion.title == "What is Friend Mode?")
            #expect(PermissionKind.screenRecording.title == "Screen Recording")
            #expect(MemoryFact.Kind.plan.label == "Plans")
            #expect(MemoryExtractor.rules.contains("NEVER store"))
            #expect(VoiceCatalog.languages.first == "en-US")
            #expect(VoiceCatalog.languageLabel("en-US") == "English (US)")
            #expect(WatcherDecision.silent().topic == "other")

            // Spot-check that English prompts don't contain leftover CJK characters.
            let englishTexts = [
                Persona.defaultStyle,
                Persona.safetyRules,
                Persona.defaultCriteria,
                Persona.watcherFormat,
                Persona.watcherExamples,
                Persona.defaultCompanionCriteria,
                Persona.companionRules,
                Persona.companionExamples,
                Persona.companionFormat,
                Persona.companionImageRules(web: true, generate: true),
                ToolRegistry.guidance,
                MemoryExtractor.rules,
                SettingsHelp.realtimeVoice.text,
                SettingsHelp.avatar.text,
                SettingsHelp.companion.text,
                SettingsHelp.memory.text,
                SettingsHelp.shares.text,
                SettingsHelp.chatImages.text,
                SettingsHelp.imageGen.text,
                SettingsHelp.liveScreen.text,
            ]
            for text in englishTexts {
                let hasCJK = text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
                #expect(!hasCJK, "Unexpected CJK characters found in English text: \(text.prefix(80))")
            }
        }
    }

    @Test func englishContextAndWatcherMessagesFormatCleanly() {
        L10n.withLanguage(.en) {
            let ctx = ScreenContext(appName: "Terminal", bundleID: "com.apple.Terminal", pid: 1, windowTitle: "zsh")
            let block = Prompting.contextBlock(ctx, journal: [], privacy: .allow, hasImage: true)
            #expect(block.hasPrefix("<screen_context>") && block.contains("[Frontmost] Terminal — zsh"))

            let msg = WatcherPolicy.userMessage(trigger: .keyframe, context: block)
            #expect(msg.contains("[Trigger]") && msg.hasSuffix("Output JSON only as instructed."))

            let cand = WatcherDecision(speak: true, urgency: .medium, line: "Check that flag", topic: "typo",
                                       reason: "Wrong flag", needsDeepLook: false, seen: "Terminal command")
            let verify = WatcherPolicy.verifyMessage(user: msg, candidate: cand)
            #expect(verify.contains("[Needs verification]") && verify.components(separatedBy: "Output JSON only as instructed.").count == 2)
        }
    }
}
