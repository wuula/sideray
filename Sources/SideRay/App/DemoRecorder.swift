import AppKit
import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// Dev-only README media, enabled with env `SIDERAY_SELFTEST_DEMO=<script.json>` (see scripts/make-demo.sh).
///
/// Privacy by construction: SideRay covers the screen with a desktop drawn in code (`DemoDesktop`: menu bar,
/// Dock, a pointer, working app windows) and plays scripted moments on it through her real UI — caption,
/// avatar, input bar, confirmation panel, picture bubble, chat window — and every capture uses a filter that
/// includes **only SideRay's own windows** — other apps, the real menu bar and the wallpaper are never in a
/// frame. Her translucent panels blur the drawn desktop, not the real one. Nothing calls a model.
///
/// Two GIFs: the assistant (`work`: an error, a missing attachment, drifting off the goal, cleaning up files)
/// and the friend (`friend`: small talk with a picture, a share in the chat, voice about what's on screen).
/// Writes to $SIDERAY_SELFTEST_OUT: frames-work/ and frames-friend/ (PNG + ffmpeg concat list.txt), plus
/// screenshots chat.png, settings.png, confirm.png.
@MainActor
enum DemoRecorder {
    struct Script: Decodable {
        /// GIF width in pixels (default 1280).
        var width: Int?
        var fps: Double?
        /// Settings page shown in settings.png (`SettingsPage` raw name, default "models").
        var settingsPage: String?
    }

    struct Hooks {
        var avatar: AvatarModel
        var caption: CaptionPanel
        var dock: DockedAvatarPanel
        var inputBar: InputBar
        var imageBubble: ImageBubble
        var thread: ChatThreadStore
        var showChat: () -> Void
        var showSettings: () -> SettingsModel?
    }

    static func run(scriptPath: String, outDir: URL, hooks: Hooks) async {
        let script = FileManager.default.contents(atPath: scriptPath).flatMap { try? JSONDecoder().decode(Script.self, from: $0) }
            ?? Script()
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        // One screen for everything: env SIDERAY_DEMO_SCREEN=<index> (default 0, the main screen); her panels are
        // pinned to it, so the real pointer can be anywhere.
        let index = ProcessInfo.processInfo.environment["SIDERAY_DEMO_SCREEN"].flatMap(Int.init) ?? 0
        let screen = NSScreen.screens.indices.contains(index) ? NSScreen.screens[index] : NSScreen.screens[0]
        HUDGeometry.pinnedScreen = screen
        let menuBar = screen.frame.maxY - HUDGeometry.top(of: screen) - 6
        let d = DemoDesktop(size: screen.frame.size, menuBarHeight: menuBar, english: L10n.isEnglish)
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)

        // 1) The animated demo.
        let desktop = d.present(on: screen, level: .floating)
        hooks.dock.setVisible(true)
        hooks.dock.placeForDemo(on: screen)          // on top of the desktop
        hooks.caption.hide(animated: false)
        hooks.avatar.mood = .idle
        try? await Task.sleep(for: .milliseconds(600))

        guard let rec = await Recorder(screen: screen, width: script.width ?? 1280, fps: script.fps ?? 12) else { exit(1) }
        rec.start()
        await terminalScene(d, hooks)
        await mailScene(d, hooks)
        await videoScene(d, hooks)
        await actScene(d, hooks, rec: rec, screen: screen, out: outDir)
        await rec.stop()
        rec.writeFrames(to: outDir.appendingPathComponent("frames-work"))

        rec.reset()
        rec.start()
        await smallTalkScene(d, hooks)
        await shareScene(d, hooks)
        await voiceScene(d, hooks)
        await rec.stop()
        rec.writeFrames(to: outDir.appendingPathComponent("frames-friend"))

        // 2) Screenshots of her own windows over the empty desktop.
        hooks.dock.setVisible(false)
        d.setPointerVisible(false)
        d.showWindows = false
        desktop.level = .normal
        desktop.orderFrontRegardless()

        hooks.showChat()
        await shoot(rec, desktop: desktop, to: outDir.appendingPathComponent("chat.png"))
        NSApp.windows.filter { $0.isVisible && $0 !== desktop && $0.level == .normal }.forEach { $0.orderOut(nil) }

        if let model = hooks.showSettings() {
            let name = script.settingsPage ?? "models"
            model.tab = SettingsPage.allCases.first { "\($0)" == name }?.rawValue ?? 0
            await shoot(rec, desktop: desktop, to: outDir.appendingPathComponent("settings.png"))
        }
        print("DEMO done → \(outDir.path)")
        exit(0)
    }

    // MARK: Scenes

    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// Her remark: a beat of thinking, then the line while she "speaks", then it lingers.
    private static func remark(_ line: String, _ h: Hooks, think: Double = 1.0, speak: Double = 2.6, linger: Double = 1.4) async {
        h.avatar.mood = .thinking
        await pause(think)
        h.caption.show(line)
        h.avatar.mood = .speaking
        await pause(speak)
        h.avatar.mood = .idle
        await pause(linger)
    }

    /// 1) `npm install` fails; she says what to do without being asked.
    private static func terminalScene(_ d: DemoDesktop, _ h: Hooks) async {
        d.term = [
            .init(text: "git pull", prompt: true),
            .init(text: "Already up to date."),
            .init(text: "git checkout -b board-drag-drop", prompt: true),
            .init(text: "Switched to a new branch 'board-drag-drop'"),
        ]
        await pause(0.5)
        await d.type("npm install react-beautiful-dnd", into: \.termInput, cps: 20)
        await pause(0.35)
        d.term.append(.init(text: d.termInput, prompt: true))
        d.termInput = ""
        for s in ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴"] {
            if d.term.last?.style == .dim { d.term.removeLast() }
            d.term.append(.init(text: "\(s) idealTree: timing idealTree:#root", style: .dim))
            await pause(0.13)
        }
        d.term.removeLast()
        let error: [DemoDesktop.TermLine] = [
            .init(text: "npm error code ERESOLVE", style: .error),
            .init(text: "npm error ERESOLVE unable to resolve dependency tree", style: .error),
            .init(text: "npm error"),
            .init(text: "npm error While resolving: web@0.4.0"),
            .init(text: "npm error Found: react@19.2.1"),
            .init(text: "npm error node_modules/react"),
            .init(text: "npm error   react@\"^19.2.0\" from the root project"),
            .init(text: "npm error"),
            .init(text: "npm error Could not resolve dependency:"),
            .init(text: "npm error peer react@\"^16.8.5 || ^17.0.0 || ^18.0.0\" from react-beautiful-dnd@13.1.1"),
            .init(text: "npm error node_modules/react-beautiful-dnd"),
            .init(text: "npm error   react-beautiful-dnd@\"*\" from the root project"),
            .init(text: "npm error"),
            .init(text: "npm error Fix the upstream dependency conflict, or retry this command"),
            .init(text: "npm error with --force or --legacy-peer-deps to accept an incorrect (and"),
            .init(text: "npm error potentially broken) dependency resolution."),
        ]
        for chunk in stride(from: 0, to: error.count, by: 4) {
            d.term.append(contentsOf: error[chunk..<min(chunk + 4, error.count)])
            await pause(0.08)
        }
        await pause(0.6)
        await remark(L10n.s("react-beautiful-dnd 不支持 React 19，换成 @hello-pangea/dnd，API 一样。",
                            "react-beautiful-dnd doesn't support React 19 — use @hello-pangea/dnd instead, same API."), h)
        h.caption.hide()
        await pause(0.5)
    }

    /// 2) "Attached" — but nothing is. She speaks before the click on Send.
    private static func mailScene(_ d: DemoDesktop, _ h: Hooks) async {
        d.mailBody = L10n.s("大家好，\n\n附件是周五投资人会议要用的终版路演 PPT，",
                            "Hi all,\n\nAttached is the final pitch deck for Friday's investor meeting. ")
        await d.open(.mail)
        d.advanceClock(minutes: 38)
        await d.type(L10n.s("请在周四中午前把最后的意见发给我。\n\n谢谢，\n小林",
                            "Please send any last comments by Thursday noon.\n\nThanks,\nSam"), into: \.mailBody, cps: 30)
        await pause(0.4)
        let f = d.frame(.mail)
        let send = MailButtons.send(in: f)
        await d.move(to: CGPoint(x: send.x + 120, y: send.y + 140), duration: 0.6)
        await d.move(to: CGPoint(x: send.x + 18, y: send.y + 14), duration: 0.7)   // heading for Send…
        await remark(L10n.s("你写了“附件是终版 PPT”，但还没加附件。", "You wrote \"attached\", but there's no attachment yet."), h,
                     think: 0.7, speak: 2.4, linger: 0.4)
        await d.move(to: MailButtons.attach(in: f), duration: 0.5)
        await d.click()
        withAnimation(.spring(duration: 0.35)) { d.attachment = L10n.s("路演PPT-终版.key", "pitch-deck-final.key") }
        await pause(1.2)
        h.caption.hide()
        await pause(0.5)
    }

    /// 3) The morning's goal vs. the third video in a row.
    private static func videoScene(_ d: DemoDesktop, _ h: Hooks) async {
        d.videoIndex = 0
        d.progress = 0.93
        await d.open(.browser)
        d.advanceClock(minutes: 196)
        withAnimation(.linear(duration: 1.0)) { d.progress = 1 }
        await pause(1.1)
        for n in [3, 2, 1] {
            d.upNext = n
            await pause(0.45)
        }
        d.upNext = nil
        d.videoIndex = 1
        d.progress = 0
        withAnimation(.linear(duration: 9)) { d.progress = 0.16 }
        await pause(0.7)
        await remark(L10n.s("早上你说今天先把路演 PPT 做完，这已经是连着第三个视频了。",
                            "This morning you said the pitch deck comes first — that's the third video in a row."), h,
                     think: 0.9, speak: 2.8, linger: 1.4)
        h.caption.hide()
        await pause(0.5)
    }

    /// 4) Asked to clean up Downloads: she looks, asks before deleting, then does it.
    private static func actScene(_ d: DemoDesktop, _ h: Hooks, rec: Recorder, screen: NSScreen, out: URL) async {
        d.files = d.defaultFiles()
        await d.open(.finder)
        d.advanceClock(minutes: 52)
        await d.move(to: CGPoint(x: d.size.width * 0.70, y: d.size.height * 0.62), duration: 0.5)
        await pause(0.2)

        let bar = h.inputBar
        bar.show()
        bar.holdOpen = true
        await pause(0.5)
        var typed = ""
        for ch in L10n.s("把下载里的旧安装包清掉", "Clean up the old installers in Downloads") {
            typed.append(ch)
            bar.setFieldText(typed)
            try? await Task.sleep(for: .milliseconds(Int.random(in: 45...85)))
        }
        await pause(0.4)
        bar.setFieldText("")
        bar.beginReply(question: typed)
        h.avatar.mood = .thinking
        await pause(1.0)
        bar.noteStatus("⚙︎ " + L10n.s("运行命令：ls -lh ~/Downloads", "Run command: ls -lh ~/Downloads"))
        await pause(0.9)

        let installers = d.files.filter { $0.symbol == "externaldrive" || $0.symbol == "shippingbox" }
        let cmd = "rm " + installers.map { "~/Downloads/" + $0.name }.joined(separator: " ")
        let summary = L10n.s("运行命令：\(cmd)", "Run command: \(cmd)")
        let panel = ConfirmPanel()
        let below = bar.frame
        Task { _ = await panel.ask(summary, timeout: 20, below: below) }
        await pause(0.9)
        if let pf = panel.frame {
            await rec.crop(rect: pf.insetBy(dx: -36, dy: -30), to: out.appendingPathComponent("confirm.png"))
            let c = ConfirmPanel.runButtonCenter
            let target = CGPoint(x: pf.minX + c.x - screen.frame.minX, y: screen.frame.maxY - (pf.minY + c.y))
            await d.move(to: CGPoint(x: target.x - 4, y: target.y - 6), duration: 0.9)
            await pause(0.25)
            await d.click()
        }
        panel.confirmNow()
        bar.noteStatus("⚙︎ " + summary)
        await pause(0.3)
        for f in installers {
            withAnimation(.easeOut(duration: 0.3)) { d.files.removeAll { $0.id == f.id } }
            await pause(0.22)
        }
        await d.move(to: CGPoint(x: d.size.width * 0.72, y: d.size.height * 0.66), duration: 0.5)
        h.avatar.mood = .speaking
        let reply = L10n.s("清好了：删掉 3 个旧安装包（DesignTool、Editor、VPNClient），腾出 1.3 GB。PPT 和表格没动。",
                           "Done — deleted 3 old installers (DesignTool, Editor, VPNClient) and freed 1.3 GB. Your deck and spreadsheet are untouched.")
        // Stream it in like a real reply: words in English, a few characters at a time in Chinese.
        let pieces: [String] = L10n.isEnglish
            ? reply.split(separator: " ").map { String($0) + " " }
            : stride(from: 0, to: reply.count, by: 3).map { i in
                let a = reply.index(reply.startIndex, offsetBy: i)
                return String(reply[a..<(reply.index(a, offsetBy: 3, limitedBy: reply.endIndex) ?? reply.endIndex)])
            }
        var shown = ""
        for p in pieces {
            shown += p
            bar.updateReply(shown)
            try? await Task.sleep(for: .milliseconds(60))
        }
        bar.finishReply(reply)
        h.avatar.mood = .idle
        await pause(2.6)
        bar.holdOpen = false
        bar.close()
        await pause(0.8)
    }

    // MARK: Friend scenes

    /// 5) The deck is done; a break — she chats, with a picture.
    private static func smallTalkScene(_ d: DemoDesktop, _ h: Hooks) async {
        d.advanceClock(minutes: 152)
        d.deckSaved = false
        d.windows = [.finder, .browser, .mail, .slides]
        d.pointer = CGPoint(x: d.size.width * 0.55, y: d.size.height * 0.55)
        await pause(0.8)
        withAnimation(.easeOut(duration: 0.15)) { d.keyHint = ("⌘ S", L10n.s("存储", "Save")) }
        await pause(0.5)
        d.deckSaved = true
        await pause(0.7)
        withAnimation(.easeOut(duration: 0.2)) { d.keyHint = nil }
        await d.move(to: CGPoint(x: d.size.width * 0.86, y: d.size.height * 0.80), duration: 0.9)
        await pause(1.0)

        let pics = DemoDesktop.writePictures(to: Paths.home)
        let line = L10n.s("PPT 做完啦，连着干了两个多小时。起来走走，外面这会儿大概是这样的天色。",
                          "Deck's done — two hours straight. Go stretch; it probably looks like this outside right now.")
        h.avatar.mood = .thinking
        await pause(0.8)
        h.caption.show(line)
        h.avatar.mood = .sharing
        h.imageBubble.show(ChatImage(kind: .generate, query: "sunset", file: pics.sunset, credit: L10n.s("插画", "Illustration")), linger: 6,
                           beside: h.caption.placement)
        _ = h.thread.add(.her, .chat, text: line, kind: .image, imagePath: pics.sunset.path,
                         credit: L10n.s("插画", "Illustration"), at: d.clock)
        await pause(3.6)
        h.avatar.mood = .idle
        await pause(1.0)
        h.caption.hide()
        h.imageBubble.hide()
        await pause(0.6)
    }

    /// 6) Something she found for you lands quietly — a dot on her figure — and waits in the chat.
    private static func shareScene(_ d: DemoDesktop, _ h: Hooks) async {
        d.advanceClock(minutes: 9)
        let pics = DemoDesktop.writePictures(to: Paths.home)
        let card = ShareItem(
            id: "demo-share", kind: .link,
            title: L10n.s("一颗机械轴是怎么造出来的：从模具到弹簧", "How a mechanical keyswitch is made, from mold to spring"),
            summary: "", url: "https://example.com/keyswitch", embedURL: nil, imageURL: pics.keyswitch.absoluteString,
            why: L10n.s("因为你最近在研究键盘", "Because you've been into keyboards lately"),
            line: L10n.s("你今天看了三个键盘视频，这篇讲轴体到底是怎么造出来的，有空看看。",
                         "You watched three keyboard videos today — this one shows how switches are actually made."),
            topic: "keyboards", source: "example.com", factID: nil, createdAt: d.clock, expiresAt: d.clock.addingTimeInterval(3 * 86400),
            deliveredAt: d.clock, reaction: nil)
        _ = h.thread.add(.her, .share, text: card.line, kind: .card, card: card, notify: true, at: d.clock)
        await pause(1.6)                                   // the red dot on her figure
        guard let dockWin = NSApp.windows.first(where: { $0.title == DockedAvatarPanel.windowTitle && $0.isVisible }),
              let screen = HUDGeometry.pinnedScreen else { return }
        let f = dockWin.frame
        await d.move(to: CGPoint(x: f.midX - screen.frame.minX - 4, y: screen.frame.maxY - f.midY - 6), duration: 0.9)
        await pause(0.3)
        await d.click()
        h.showChat()
        // The drawn desktop floats above normal windows: lift the chat window over it for the scene.
        let chat = NSApp.windows.first { $0.isVisible && $0.title == "SideRay" }
        chat?.level = .floating
        chat?.orderFrontRegardless()
        await pause(0.6)
        if let c = chat?.frame {
            await d.move(to: CGPoint(x: c.midX - screen.frame.minX + 60, y: screen.frame.maxY - c.minY - 150), duration: 0.8)
        }
        await pause(3.4)
        chat?.orderOut(nil)
        chat?.level = .normal
        await pause(0.5)
    }

    /// 7) Voice + vision: hold right ⌥, ask about the chart on screen, she answers out loud.
    private static func voiceScene(_ d: DemoDesktop, _ h: Hooks) async {
        d.advanceClock(minutes: 6)
        await d.open(.sheets)
        await d.move(to: CGPoint(x: d.size.width * 0.62, y: d.size.height * 0.52), duration: 0.6)
        await pause(0.6)
        withAnimation(.easeOut(duration: 0.15)) { d.keyHint = (L10n.s("右 ⌥", "Right ⌥"), L10n.s("按住说话", "hold to talk")) }
        h.avatar.mood = .listening
        h.caption.show(L10n.s("🎙 在听…", "🎙 Listening…"))
        await pause(2.2)
        withAnimation(.easeOut(duration: 0.2)) { d.keyHint = nil }
        let q = L10n.s("哪个月掉得最厉害？", "Which month dropped the most?")
        h.caption.show("💭 " + q)
        h.avatar.mood = .thinking
        await pause(1.2)
        h.avatar.mood = .speaking
        let answer = L10n.s("8 月，从 7 月的 142 掉到 109，降了 23%；9 月回到 131。",
                            "August — down from 142 to 109, about 23% below July. September bounced back to 131.")
        var shown = ""
        for ch in answer {
            shown.append(ch)
            if shown.count % 4 == 0 || shown.count == answer.count { h.caption.show(shown) }
            try? await Task.sleep(for: .milliseconds(L10n.isEnglish ? 22 : 45))
        }
        _ = h.thread.add(.me, .question, text: q, at: d.clock)
        _ = h.thread.add(.her, .answer, text: answer, at: d.clock)
        await pause(2.6)
        h.avatar.mood = .idle
        await pause(1.2)
        h.caption.hide()
        await pause(0.6)
    }

    private enum MailButtons {
        static func send(in f: CGRect) -> CGPoint { CGPoint(x: f.minX + 27, y: f.minY + 30 + 20) }
        static func attach(in f: CGRect) -> CGPoint { CGPoint(x: f.minX + 27 + 38, y: f.minY + 30 + 20) }
    }

    // MARK: Screenshots

    private static func shoot(_ rec: Recorder, desktop: NSWindow, to url: URL) async {
        try? await Task.sleep(for: .milliseconds(1200))
        guard let w = largestOwnWindow(excluding: desktop) else { print("DEMO ✗ no window for \(url.lastPathComponent)"); return }
        let v = desktop.frame                       // windows that remember another screen: bring them over
        if !v.contains(w.frame) {
            w.setFrameOrigin(NSPoint(x: v.midX - w.frame.width / 2, y: v.midY - w.frame.height / 2 + v.height / 12))
        }
        w.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(400))
        print("DEMO shooting \(w.title.isEmpty ? "untitled" : w.title) at \(w.frame)")
        await rec.crop(rect: w.frame.insetBy(dx: -48, dy: -48), to: url)
    }

    private static func largestOwnWindow(excluding desktop: NSWindow) -> NSWindow? {
        NSApp.windows.filter { $0.isVisible && $0 !== desktop && $0.level == .normal && $0.frame.height > 60 }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    // MARK: Recorder

    /// Captures the display with a filter that includes only this process's windows.
    @MainActor final class Recorder {
        private let filter: SCContentFilter
        private let screen: NSScreen
        private let gifWidth: Int
        private let interval: Double
        /// Distinct frames as PNG (raw frames would need gigabytes), each with how long it stays up.
        private var frames: [(png: Data, delay: Double)] = []
        private var lastRaw: Data?
        private var lastAt: Date?
        private var loop: Task<Void, Never>?

        init?(screen: NSScreen, width: Int, fps: Double) async {
            self.screen = screen
            gifWidth = width
            interval = 1 / max(1, fps)
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let display = content.displays.first(where: { $0.displayID == id }),
                  let me = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier })
            else { print("DEMO ✗ no shareable content (Screen Recording permission?)"); return nil }
            filter = SCContentFilter(display: display, including: [me], exceptingWindows: [])
        }

        private func capture(_ rect: CGRect? = nil, width: Int) async -> CGImage? {
            let r = rect ?? CGRect(origin: .zero, size: screen.frame.size)
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = r
            cfg.width = width
            cfg.height = Int((Double(width) * r.height / r.width).rounded())
            cfg.showsCursor = false
            return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        }

        func start() {
            loop = Task { @MainActor [weak self] in
                while let self, !Task.isCancelled {
                    let t = Date()
                    if let img = await self.capture(width: self.gifWidth) { self.add(img) }
                    let wait = self.interval - Date().timeIntervalSince(t)
                    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                }
            }
        }

        private func add(_ img: CGImage) {
            let now = Date()
            if let last = lastAt, !frames.isEmpty { frames[frames.count - 1].delay += now.timeIntervalSince(last) }
            lastAt = now
            let raw = img.dataProvider?.data as Data?
            if raw == nil || raw != lastRaw || frames.isEmpty, let png = Self.png(img) {
                frames.append((png, 0))
                lastRaw = raw
            }
        }

        func reset() {
            frames = []
            lastRaw = nil
            lastAt = nil
        }

        func stop() async {
            loop?.cancel()
            _ = await loop?.value
            loop = nil
            if let last = lastAt, !frames.isEmpty { frames[frames.count - 1].delay += Date().timeIntervalSince(last) }
        }

        /// PNG frames plus an ffmpeg concat list with each frame's duration (scripts/make-demo.sh makes the GIF).
        func writeFrames(to dir: URL) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var list = "ffconcat version 1.0\n"
            var total = 0.0
            for (i, f) in frames.enumerated() {
                let name = String(format: "f%05d.png", i)
                try? f.png.write(to: dir.appendingPathComponent(name))
                let d = max(0.05, f.delay)
                list += "file \(name)\nduration \(String(format: "%.3f", d))\n"
                total += d
            }
            if let last = frames.indices.last { list += "file \(String(format: "f%05d.png", last))\n" }   // concat quirk
            try? list.write(to: dir.appendingPathComponent("list.txt"), atomically: true, encoding: .utf8)
            print("DEMO saved \(frames.count) frames, \(String(format: "%.1f", total)) s")
        }

        /// `rect` (screen coordinates, bottom-left origin) at full resolution.
        func crop(rect: NSRect, to url: URL) async {
            let f = rect.intersection(screen.frame)
            guard f.width > 10, f.height > 10 else { print("DEMO ✗ \(url.lastPathComponent): \(rect) is off \(screen.frame)"); return }
            let local = CGRect(x: f.minX - screen.frame.minX, y: screen.frame.maxY - f.maxY, width: f.width, height: f.height)
            guard let img = await capture(local, width: Int(f.width * screen.backingScaleFactor)), let data = Self.png(img)
            else { print("DEMO ✗ capture \(url.lastPathComponent)"); return }
            try? data.write(to: url)
            print("DEMO saved \(url.lastPathComponent) (\(img.width)×\(img.height))")
        }

        static func png(_ img: CGImage) -> Data? {
            let d = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, img, nil)
            return CGImageDestinationFinalize(dest) ? d as Data : nil
        }
    }
}
