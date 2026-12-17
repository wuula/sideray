import AppKit
import AVFoundation
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Dev-only UI self-test, enabled with env `SIDERAY_SELFTEST_UI="<question>"`.
/// Drives the real typed-chat path (input bar → conversation → transcript), then the caption,
/// and screenshots *only SideRay's own windows* to $SIDERAY_SELFTEST_OUT (default /tmp). No synthetic
/// keystrokes are sent to other apps.
@MainActor
enum SelfTest {
    static func run(question: String, coordinator: Coordinator) async {
        let outDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
        try? await Task.sleep(for: .seconds(2.5))        // let perception produce a first keyframe
        coordinator.inputBar.show()
        coordinator.inputBar.holdOpen = true   // a bare binary isn't the active app: losing focus would close it and cancel the reply
        let done = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            coordinator.onTypedReplyFinished = { c.resume(returning: $0) }
            coordinator.inputBar.onSubmit?(question)
        }
        coordinator.onTypedReplyFinished = nil
        coordinator.inputBar.holdOpen = false
        print("SELFTEST reply: \(done)")
        try? await Task.sleep(for: .milliseconds(400))
        await snapshotOwnWindows(to: outDir.appendingPathComponent("sideray-transcript.png"))

        coordinator.inputBar.close()
        coordinator.caption.show(done)
        try? await Task.sleep(for: .milliseconds(500))
        await snapshotOwnWindows(to: outDir.appendingPathComponent("sideray-caption.png"))
        coordinator.caption.hide(animated: false)
        exit(0)
    }

    /// Shows the high-risk confirmation panel, snapshots it, then cancels it.
    static func confirmPanel(outDir: URL) async {
        let panel = ConfirmPanel()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            await snapshotOwnWindows(to: outDir.appendingPathComponent("sideray-confirm.png"))
            panel.cancel()
        }
        let ok = await panel.ask("运行命令：rm -rf ~/Downloads/old-builds && git push origin main", timeout: 10)
        print("SELFTEST confirm result (expected false after auto-cancel): \(ok)")
        exit(0)
    }

    /// TTS → in-memory buffers → SpeechInput (same pipeline as the mic, minus the mic). Nothing is played.
    static func voiceRoundTrip(text: String, locale: String) async -> Int32 {
        let synth = AVSpeechSynthesizer()
        let u = AVSpeechUtterance(string: text)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == locale }
        u.voice = voices.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: locale)
        print("VOICE tts voice: \(u.voice?.name ?? "nil") (\(u.voice?.quality.rawValue ?? -1)), \(voices.count) \(locale) voices installed")

        /// Callback-only accumulator (the synthesizer calls back serially).
        final class Acc: @unchecked Sendable { var buffers: [AVAudioPCMBuffer] = []; var resumed = false }
        let acc = Acc()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            synth.write(u) { buf in
                guard let pcm = buf as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    if !acc.resumed { acc.resumed = true; c.resume() }
                } else {
                    acc.buffers.append(pcm)
                }
            }
        }
        let buffers = acc.buffers
        guard let fmt = buffers.first?.format else { print("VOICE ✗ TTS produced no audio"); return 1 }
        let frames = buffers.reduce(0) { $0 + Int($1.frameLength) }
        print("VOICE tts audio: \(String(format: "%.1f", Double(frames) / fmt.sampleRate))s @ \(Int(fmt.sampleRate))Hz")

        let stt = SpeechInput()
        stt.onStatus = { print("VOICE status: \($0)") }
        let t0 = Date()
        do {
            try await stt.start(locale: locale, source: .external(fmt))
        } catch {
            print("VOICE ✗ STT start: \(error)"); return 1
        }
        print("VOICE stt ready in \(Int(Date().timeIntervalSince(t0) * 1000))ms")
        for b in buffers { stt.feed(b) }
        let t1 = Date()
        let result = await stt.stop()
        print("VOICE stt final in \(Int(Date().timeIntervalSince(t1) * 1000))ms after end of audio")
        print("VOICE in : \(text)")
        print("VOICE out: \(result)")
        return result.isEmpty ? 1 : 0
    }

    static func snapshotOwnWindows(to url: URL, onlyDock: Bool = false) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            print("SELFTEST no shareable content"); return
        }
        let mine = content.windows.filter {
            $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier && $0.frame.height > 20
                && ($0.title == DockedAvatarPanel.windowTitle) == onlyDock
        }
        guard let w = mine.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            print("SELFTEST no own window on screen"); return
        }
        let cfg = SCStreamConfiguration()
        cfg.width = Int(w.frame.width * 2)
        cfg.height = Int(w.frame.height * 2)
        cfg.showsCursor = false
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w),
                                                                    configuration: cfg),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { print("SELFTEST capture failed"); return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        print("SELFTEST saved \(url.path) (\(Int(w.frame.width))×\(Int(w.frame.height)))")
    }

    /// SIDERAY_SELFTEST_SETTINGS=1: open the settings window, screenshot every tab, quit.
    static func settings(open: () -> SettingsModel?, outDir: URL) async {
        guard let model = open() else { print("SELFTEST no settings model"); exit(1) }
        try? await Task.sleep(for: .seconds(1))
        for i in 0..<SettingsPage.allCases.count {
            model.tab = i
            try? await Task.sleep(for: .milliseconds(700))
            await snapshotOwnWindows(to: outDir.appendingPathComponent("settings-\(i).png"))
        }
        exit(0)
    }
}
