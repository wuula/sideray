import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics

enum PermissionKind: CaseIterable, Sendable {
    case screenRecording, accessibility, microphone

    var title: String {
        switch self {
        case .screenRecording: L10n.s("屏幕录制", "Screen Recording")
        case .accessibility: L10n.s("辅助功能", "Accessibility")
        case .microphone: L10n.s("麦克风", "Microphone")
        }
    }

    var purpose: String {
        switch self {
        case .screenRecording: L10n.s("看到你的屏幕（只在内存中处理，不保存截图）", "See your screen (processed in memory only, never saved to disk)")
        case .accessibility: L10n.s("读取窗口标题、焦点文字，并在你要求时执行操作", "Read window titles and focused text, and perform actions when you ask")
        case .microphone: L10n.s("按住快捷键说话时听你说什么", "Hear you when you hold the push-to-talk key")
        }
    }

    /// Screen recording + accessibility are needed for the core loop; mic only for voice.
    var required: Bool { self != .microphone }

    fileprivate var settingsAnchor: String {
        switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .microphone: "Privacy_Microphone"
        }
    }
}

@MainActor
enum Permissions {
    static func isGranted(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .accessibility: AXIsProcessTrusted()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    static var allRequiredGranted: Bool {
        PermissionKind.allCases.filter(\.required).allSatisfy(isGranted)
    }

    /// Triggers the system prompt where one exists; otherwise (or if already denied) opens System Settings.
    static func request(_ kind: PermissionKind) {
        switch kind {
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings(kind) }
        case .accessibility:
            let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(opts) { openSettings(kind) }
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }
            case .authorized: break
            default: openSettings(kind)
            }
        }
    }

    static func openSettings(_ kind: PermissionKind) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.settingsAnchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    static var runningFromAppBundle: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    /// Screen-recording grants only take effect after a relaunch.
    static func relaunch() {
        guard runningFromAppBundle else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.8; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}
