import Foundation
import os

enum Paths {
    static let home: URL = {
        if let override = ProcessInfo.processInfo.environment["SIDERAY_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        // Unit tests must never write into the real data dir (metrics, interventions, keys).
        if isTestRun {
            return FileManager.default.temporaryDirectory.appendingPathComponent("sideray-tests-\(getpid())", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".sideray", isDirectory: true)
    }()

    static let isTestRun: Bool = {
        let p = ProcessInfo.processInfo
        return p.processName.contains("xctest") || p.processName.contains("testing-helper")
            || p.arguments.contains { $0.hasSuffix(".xctest") || $0.contains(".xctest/") }
    }()

    static var config: URL { home.appendingPathComponent("config.json") }
    static var memoryDir: URL { home.appendingPathComponent("memory", isDirectory: true) }
    static var logsDir: URL { home.appendingPathComponent("logs", isDirectory: true) }
    /// Custom avatar pictures (idle.png, speaking.png, …).
    static var avatarDir: URL { home.appendingPathComponent("avatar", isDirectory: true) }
    static var journal: URL { home.appendingPathComponent("journal.sqlite") }

    static func ensureDirectories() {
        for dir in [home, memoryDir, logsDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

enum Log {
    static let app = Logger(subsystem: "com.sideray.app", category: "app")
    static let config = Logger(subsystem: "com.sideray.app", category: "config")
    static let perm = Logger(subsystem: "com.sideray.app", category: "permissions")
}
