import Combine
import Foundation
import Synchronization

/// User preference in config.json (`ui.language`).
enum AppLanguageSetting: String, Codable, CaseIterable, Sendable {
    case auto
    case zh
    case en
}

/// Resolved runtime language.
enum AppLanguage: String, Equatable, Sendable {
    case zh
    case en

    var defaultVoiceLocale: String { self == .en ? "en-US" : "zh-CN" }
    var dateLocale: Locale { Locale(identifier: self == .en ? "en_US" : "zh_CN") }
    var acceptLanguageHeader: String {
        self == .en ? "en-US,en;q=0.9,zh;q=0.5" : "zh-CN,zh;q=0.9,en;q=0.8"
    }

    static func resolve(
        setting: AppLanguageSetting,
        preferredLanguages: [String] = Locale.preferredLanguages,
        envOverride: String? = ProcessInfo.processInfo.environment["SIDERAY_LANG"]
    ) -> AppLanguage {
        if let env = envOverride?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !env.isEmpty {
            if env.hasPrefix("en") { return .en }
            if env.hasPrefix("zh") { return .zh }
        }
        switch setting {
        case .zh: return .zh
        case .en: return .en
        case .auto:
            guard let first = preferredLanguages.first?.lowercased() else { return .en }
            return first.hasPrefix("zh") ? .zh : .en
        }
    }
}

/// Thread-safe localization helper (zero third-party deps, Swift 6 strict-concurrency safe).
/// Uses a TaskLocal override so parallel Swift Testing suites can test both languages without races.
enum L10n {
    @TaskLocal static var testOverride: AppLanguage? = nil

    private static let storage = Mutex<AppLanguage>(
        Paths.isTestRun ? .zh : AppLanguage.resolve(setting: .auto)
    )

    static var current: AppLanguage {
        testOverride ?? storage.withLock { $0 }
    }

    static var isEnglish: Bool { current == .en }

    /// Inline bilingual string selector: Chinese first, English second.
    static func s(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    /// Apply `ui.language` from config (thread-safe; publishes on MainActor for live SwiftUI updates).
    static func apply(_ setting: AppLanguageSetting) {
        let resolved = AppLanguage.resolve(setting: setting)
        storage.withLock { $0 = resolved }
        if Thread.isMainThread {
            MainActor.assumeIsolated { L10nState.shared.sync(resolved) }
        } else {
            Task { @MainActor in L10nState.shared.sync(resolved) }
        }
    }

    /// Test helper: run a closure under a fixed language without affecting concurrent tests.
    static func withLanguage<T>(_ language: AppLanguage, _ body: () throws -> T) rethrows -> T {
        try $testOverride.withValue(language, operation: body)
    }
}

/// MainActor observable mirror of `L10n.current` so open SwiftUI views redraw immediately on language switch.
@MainActor
final class L10nState: ObservableObject {
    static let shared = L10nState()
    @Published private(set) var language: AppLanguage = L10n.current

    fileprivate func sync(_ newLanguage: AppLanguage) {
        if language != newLanguage { language = newLanguage }
    }
}
