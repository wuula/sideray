import AppKit
import SwiftUI

/// Dev-only (README media, see `DemoRecorder`): a Mac desktop drawn in code — wallpaper, menu bar, Dock,
/// a pointer and a few working "apps" (Terminal, Mail, a browser, Finder, slides, a spreadsheet) that type,
/// scroll, autoplay and delete files. It lives in SideRay's own windows, so recording it never touches the real screen.
@MainActor
final class DemoDesktop: ObservableObject {
    enum App: String, CaseIterable { case finder, browser, mail, terminal, slides, sheets, notes, messages, calendar }

    enum LineStyle { case plain, error, dim, ok }
    struct TermLine: Identifiable {
        let id = UUID()
        var text: String
        var style: LineStyle = .plain
        /// A prompt line: the text is the command typed after it.
        var prompt = false
    }

    struct File: Identifiable, Equatable {
        let id = UUID()
        var name: String
        var size: String
        var kind: String
        var date: String
        var symbol: String
    }

    struct Video { var title: String; var channel: String; var length: String }

    let size: CGSize
    let menuBarHeight: CGFloat
    let english: Bool

    /// Open windows, back to front (the last one is active).
    @Published var windows: [App] = [.finder, .mail, .browser, .terminal]
    @Published var clock: Date
    @Published var pointer: CGPoint
    @Published var pressed = false
    @Published var showWindows = true

    @Published var term: [TermLine] = []
    @Published var termInput = ""
    @Published var mailBody = ""
    @Published var attachment: String?
    @Published var videoIndex = 0
    @Published var progress = 0.0
    @Published var upNext: Int?
    @Published var files: [File] = []
    @Published var deckSaved = false
    /// A key being held, shown above the Dock like a screencast key overlay ("Right ⌥ — hold to talk").
    @Published var keyHint: (key: String, label: String)?

    var front: App? { windows.last }

    init(size: CGSize, menuBarHeight: CGFloat, english: Bool) {
        self.size = size
        self.menuBarHeight = menuBarHeight
        self.english = english
        clock = Calendar.current.date(bySettingHour: 10, minute: 24, second: 0, of: Date()) ?? Date()
        pointer = CGPoint(x: size.width * 0.62, y: size.height * 0.58)
    }

    // MARK: Geometry (points, top-left origin)

    func frame(_ app: App) -> CGRect {
        let w = size.width, h = size.height, top = menuBarHeight
        switch app {
        case .terminal: return CGRect(x: w * 0.11, y: top + h * 0.10, width: w * 0.60, height: h * 0.58)
        case .mail: return CGRect(x: w * 0.40, y: top + h * 0.07, width: w * 0.48, height: h * 0.62)
        case .browser: return CGRect(x: w * 0.13, y: top + h * 0.04, width: w * 0.70, height: h * 0.72)
        case .finder: return CGRect(x: w * 0.06, y: top + h * 0.13, width: w * 0.52, height: h * 0.52)
        case .slides: return CGRect(x: w * 0.12, y: top + h * 0.05, width: w * 0.64, height: h * 0.68)
        case .sheets: return CGRect(x: w * 0.15, y: top + h * 0.07, width: w * 0.60, height: h * 0.62)
        default: return .zero
        }
    }

    static let dockApps: [App] = [.finder, .browser, .mail, .terminal, .slides, .sheets, .notes, .messages, .calendar]
    static let dockIcon: CGFloat = 50
    static let dockGap: CGFloat = 10
    var dockHeight: CGFloat { Self.dockIcon + 20 }
    var dockY: CGFloat { size.height - dockHeight - 6 }

    func dockCenter(_ app: App) -> CGPoint {
        let n = CGFloat(Self.dockApps.count)
        let width = n * Self.dockIcon + (n - 1) * Self.dockGap
        let i = CGFloat(Self.dockApps.firstIndex(of: app) ?? 0)
        return CGPoint(x: (size.width - width) / 2 + i * (Self.dockIcon + Self.dockGap) + Self.dockIcon / 2,
                       y: dockY + dockHeight / 2)
    }

    // MARK: Actions

    func bringToFront(_ app: App) {
        withAnimation(.easeOut(duration: 0.18)) {
            windows.removeAll { $0 == app }
            windows.append(app)
        }
    }

    func move(to p: CGPoint, duration: Double = 0.7) async {
        withAnimation(.easeInOut(duration: duration)) { pointer = p }
        try? await Task.sleep(for: .seconds(duration))
    }

    func click() async {
        pressed = true
        try? await Task.sleep(for: .milliseconds(110))
        pressed = false
        try? await Task.sleep(for: .milliseconds(90))
    }

    func open(_ app: App) async {
        await move(to: dockCenter(app), duration: 0.65)
        await click()
        bringToFront(app)
        try? await Task.sleep(for: .milliseconds(300))
    }

    func type(_ text: String, into target: ReferenceWritableKeyPath<DemoDesktop, String>, cps: Double = 16) async {
        for ch in text {
            self[keyPath: target].append(ch)
            try? await Task.sleep(for: .seconds(ch == " " ? 1.4 / cps : Double.random(in: 0.7...1.3) / cps))
        }
    }

    func advanceClock(minutes: Int) { clock = clock.addingTimeInterval(Double(minutes) * 60) }

    // MARK: Content

    var videos: [Video] {
        english
            ? [Video(title: "Top 10 Mechanical Keyboards of 2026 (I tested them all)", channel: "KeebLab · 1.2M views", length: "18:05"),
               Video(title: "I built the quietest keyboard ever", channel: "SwitchNerd · 640K views", length: "9:58"),
               Video(title: "Low-profile switches: worth it?", channel: "KeebLab · 410K views", length: "12:31"),
               Video(title: "Desk setup tour — 2026 edition", channel: "Minimal Desk · 2.3M views", length: "15:20")]
            : [Video(title: "2026 年机械键盘年度十佳（全部实测）", channel: "键帽实验室 · 120万播放", length: "18:05"),
               Video(title: "我做了一把史上最安静的键盘", channel: "轴体发烧友 · 64万播放", length: "9:58"),
               Video(title: "矮轴到底值不值得入？", channel: "键帽实验室 · 41万播放", length: "12:31"),
               Video(title: "2026 桌面改造全记录", channel: "极简桌面 · 230万播放", length: "15:20")]
    }

    func defaultFiles() -> [File] {
        let dmg = english ? "Disk Image" : "磁盘映像"
        let pkg = english ? "Installer package" : "安装器软件包"
        let today = english ? "Today, 9:12 AM" : "今天 09:12"
        return [
            File(name: english ? "pitch-deck-final.key" : "路演PPT-终版.key", size: "12.4 MB", kind: "Keynote", date: today, symbol: "doc.richtext"),
            File(name: "DesignTool-3.1-arm64.dmg", size: "684 MB", kind: dmg, date: english ? "Oct 2, 2026" : "2026年10月2日", symbol: "externaldrive"),
            File(name: english ? "Q3-numbers.xlsx" : "Q3数据.xlsx", size: "88 KB", kind: "Excel", date: english ? "Yesterday, 6:40 PM" : "昨天 18:40", symbol: "tablecells"),
            File(name: "Editor-1.92-universal.dmg", size: "412 MB", kind: dmg, date: english ? "Aug 19, 2026" : "2026年8月19日", symbol: "externaldrive"),
            File(name: english ? "team-photo.jpg" : "团建合影.jpg", size: "3.1 MB", kind: "JPEG", date: english ? "Dec 12, 2026" : "2026年12月12日", symbol: "photo"),
            File(name: "VPNClient-5.0.pkg", size: "236 MB", kind: pkg, date: english ? "Jul 3, 2026" : "2026年7月3日", symbol: "shippingbox"),
        ]
    }

    // MARK: Pictures she sends (drawn here, so nothing is downloaded or generated)

    /// Writes a sunset illustration and a keyswitch illustration as PNGs; returns their URLs.
    static func writePictures(to dir: URL) -> (sunset: URL, keyswitch: URL) {
        let sunset = dir.appendingPathComponent("demo-sunset.png"), key = dir.appendingPathComponent("demo-keyswitch.png")
        writePNG(SunsetPicture().frame(width: 480, height: 320), to: sunset)
        writePNG(KeyswitchPicture().frame(width: 520, height: 260), to: key)
        return (sunset, key)
    }

    private static func writePNG<V: View>(_ v: V, to url: URL) {
        let r = ImageRenderer(content: v)
        r.scale = 2
        guard let cg = r.cgImage else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: url)
    }

    // MARK: Windows

    private var desktopWindow: NSWindow?
    private var pointerWindow: NSWindow?

    /// Full-screen desktop on `screen` at `level`, plus a pointer overlay above everything she shows.
    func present(on screen: NSScreen, level: NSWindow.Level) -> NSWindow {
        let w = Self.borderless(screen.frame)
        w.level = level
        w.contentView = NSHostingView(rootView: DesktopView(d: self))
        w.orderFrontRegardless()
        desktopWindow = w

        let p = Self.borderless(screen.frame)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.contentView = NSHostingView(rootView: PointerLayer(d: self))
        p.orderFrontRegardless()
        pointerWindow = p
        return w
    }

    func setPointerVisible(_ on: Bool) {
        if on { pointerWindow?.orderFrontRegardless() } else { pointerWindow?.orderOut(nil) }
    }

    private static func borderless(_ frame: NSRect) -> NSWindow {
        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.setFrame(frame, display: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return w
    }
}

// MARK: - Desktop

private struct DesktopView: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        ZStack(alignment: .topLeading) {
            Wallpaper()
            if d.showWindows {
                ForEach(Array(d.windows.enumerated()), id: \.element) { i, app in
                    let f = d.frame(app)
                    AppWindow(d: d, app: app, active: i == d.windows.count - 1)
                        .frame(width: f.width, height: f.height)
                        .offset(x: f.minX, y: f.minY)
                        .zIndex(Double(i))
                }
            }
            MenuBar(d: d).zIndex(100)
            Dock(d: d).offset(y: d.dockY).zIndex(100)
            if let k = d.keyHint {
                KeyHint(key: k.key, label: k.label)
                    .frame(width: d.size.width)
                    .offset(y: d.dockY - 64)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .zIndex(101)
            }
        }
        .frame(width: d.size.width, height: d.size.height, alignment: .topLeading)
        .environment(\.colorScheme, .light)
    }
}

/// Kept to a narrow range of blues and violets: wide gradients band badly in a 256-color GIF.
private struct Wallpaper: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.14, green: 0.20, blue: 0.40), Color(red: 0.27, green: 0.27, blue: 0.52),
                                    Color(red: 0.40, green: 0.33, blue: 0.58)], startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                Circle().fill(Color(red: 0.32, green: 0.50, blue: 0.86).opacity(0.35))
                    .frame(width: w * 0.5).blur(radius: 140).offset(x: -w * 0.08, y: -h * 0.12)
                Circle().fill(Color(red: 0.55, green: 0.40, blue: 0.78).opacity(0.30))
                    .frame(width: w * 0.5).blur(radius: 140).offset(x: w * 0.55, y: h * 0.40)
            }
        }
    }
}

private struct MenuBar: View {
    @ObservedObject var d: DemoDesktop

    private var appName: String {
        switch d.front {
        case .terminal: return d.english ? "Terminal" : "终端"
        case .mail: return d.english ? "Mail" : "邮件"
        case .browser: return d.english ? "Browser" : "浏览器"
        case .slides: return d.english ? "Slides" : "幻灯片"
        case .sheets: return d.english ? "Sheets" : "表格"
        default: return d.english ? "Finder" : "访达"
        }
    }

    private var clock: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: d.english ? "en_US" : "zh_CN")
        f.dateFormat = d.english ? "EEE MMM d  h:mm a" : "M月d日 EEE  HH:mm"
        return f.string(from: d.clock)
    }

    var body: some View {
        let menus = d.english ? ["File", "Edit", "View", "Window", "Help"] : ["文件", "编辑", "显示", "窗口", "帮助"]
        HStack(spacing: 18) {
            Text(appName).fontWeight(.bold)
            ForEach(menus, id: \.self) { Text($0) }
            Spacer()
            Image(systemName: "battery.75percent")
            Image(systemName: "wifi")
            Image(systemName: "magnifyingglass")
            Text(clock)
        }
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(width: d.size.width, height: d.menuBarHeight)
        .background(Color.black.opacity(0.16))
    }
}

private struct Dock: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        HStack(spacing: DemoDesktop.dockGap) {
            ForEach(DemoDesktop.dockApps, id: \.self) { app in
                VStack(spacing: 3) {
                    AppIcon(app: app, day: Calendar.current.component(.day, from: d.clock))
                        .frame(width: DemoDesktop.dockIcon, height: DemoDesktop.dockIcon)
                    Circle().fill(Color.white.opacity(d.windows.contains(app) ? 0.85 : 0)).frame(width: 4, height: 4)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.white.opacity(0.24))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.35), lineWidth: 0.8)))
        .frame(width: d.size.width, height: d.dockHeight)
    }
}

private struct AppIcon: View {
    let app: DemoDesktop.App
    var day = 16

    var body: some View {
        let (symbol, colors): (String, [Color]) = switch app {
        case .finder: ("face.smiling", [Color(red: 0.35, green: 0.75, blue: 1), Color(red: 0.10, green: 0.45, blue: 0.95)])
        case .browser: ("globe", [Color(red: 0.30, green: 0.85, blue: 0.95), Color(red: 0.15, green: 0.40, blue: 0.95)])
        case .mail: ("envelope.fill", [Color(red: 0.40, green: 0.75, blue: 1), Color(red: 0.12, green: 0.50, blue: 0.98)])
        case .terminal: ("terminal", [Color(white: 0.30), Color(white: 0.08)])
        case .slides: ("play.rectangle.fill", [Color(red: 0.35, green: 0.65, blue: 1), Color(red: 0.15, green: 0.35, blue: 0.85)])
        case .sheets: ("chart.bar.fill", [Color(red: 0.40, green: 0.85, blue: 0.45), Color(red: 0.12, green: 0.62, blue: 0.30)])
        case .notes: ("note.text", [Color(red: 1, green: 0.88, blue: 0.40), Color(red: 0.98, green: 0.75, blue: 0.15)])
        case .messages: ("message.fill", [Color(red: 0.45, green: 0.92, blue: 0.45), Color(red: 0.15, green: 0.75, blue: 0.30)])
        case .calendar: ("", [.white, Color(white: 0.94)])
        }
        ZStack {
            RoundedRectangle(cornerRadius: 11.5).fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            if app == .calendar {
                VStack(spacing: 0) {
                    Text("DEC").font(.system(size: 9, weight: .bold)).foregroundStyle(.red).padding(.top, 5)
                    Text("\(day)").font(.system(size: 24, weight: .light)).foregroundStyle(.black)
                    Spacer(minLength: 0)
                }
            } else {
                Image(systemName: symbol).font(.system(size: 24, weight: .medium)).foregroundStyle(.white)
            }
        }
    }
}

// MARK: - Windows

private struct AppWindow: View {
    @ObservedObject var d: DemoDesktop
    let app: DemoDesktop.App
    let active: Bool

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(title: title, active: active, dark: app == .terminal)
            content
        }
        .background(app == .terminal ? Color(white: 0.11) : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.black.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(active ? 0.38 : 0.22), radius: active ? 26 : 14, y: active ? 12 : 6)
    }

    private var title: String {
        switch app {
        case .terminal: return "web — zsh — 112×30"
        case .mail: return d.english ? "Final pitch deck for Friday" : "周五路演的终版 PPT"
        case .browser: return ""
        case .slides:
            let name = d.english ? "pitch-deck-final.key" : "路演PPT-终版.key"
            return d.deckSaved ? name + (d.english ? " — Saved" : " — 已存储") : name + (d.english ? " — Edited" : " — 已编辑")
        case .sheets: return d.english ? "Q3-numbers.xlsx" : "Q3数据.xlsx"
        default: return d.english ? "Downloads" : "下载"
        }
    }

    @ViewBuilder private var content: some View {
        switch app {
        case .terminal: TerminalContent(d: d)
        case .mail: MailContent(d: d)
        case .browser: BrowserContent(d: d)
        case .slides: SlidesContent(d: d)
        case .sheets: SheetsContent(d: d)
        default: FinderContent(d: d)
        }
    }
}

private struct TitleBar: View {
    let title: String
    let active: Bool
    var dark = false

    var body: some View {
        ZStack {
            Text(title).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(dark ? Color.white.opacity(active ? 0.75 : 0.4) : Color.black.opacity(active ? 0.75 : 0.35))
            HStack(spacing: 8) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                         Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { c in
                    Circle().fill(active ? c : Color.gray.opacity(0.35)).frame(width: 12, height: 12)
                }
                Spacer()
            }
            .padding(.leading, 14)
        }
        .frame(height: 30)
        .background(dark ? Color(white: 0.17) : Color(white: 0.96))
    }
}

private struct TerminalContent: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(d.term) { line in
                if line.prompt { prompt(line.text) } else {
                    Text(line.text).foregroundStyle(color(line.style))
                }
            }
            HStack(spacing: 0) {
                prompt(d.termInput)
                Rectangle().fill(Color.white.opacity(0.8)).frame(width: 8, height: 15)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13.5, design: .monospaced))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func prompt(_ cmd: String) -> Text {
        Text("➜  ").foregroundColor(Color(red: 0.35, green: 0.85, blue: 0.45))
            + Text("web ").foregroundColor(Color(red: 0.35, green: 0.80, blue: 0.95)).bold()
            + Text("git:(").foregroundColor(Color(red: 0.45, green: 0.55, blue: 1))
            + Text("main").foregroundColor(Color(red: 1, green: 0.40, blue: 0.40))
            + Text(") ").foregroundColor(Color(red: 0.45, green: 0.55, blue: 1))
            + Text(cmd).foregroundColor(.white)
    }

    private func color(_ s: DemoDesktop.LineStyle) -> Color {
        switch s {
        case .plain: return Color.white.opacity(0.88)
        case .error: return Color(red: 1, green: 0.42, blue: 0.40)
        case .dim: return Color.white.opacity(0.45)
        case .ok: return Color(red: 0.40, green: 0.85, blue: 0.50)
        }
    }
}

private struct MailContent: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 22) {
                Image(systemName: "paperplane.fill").foregroundStyle(Color.accentColor)
                Image(systemName: "paperclip")
                Text("Aa").font(.system(size: 14))
                Image(systemName: "photo")
                Spacer()
            }
            .font(.system(size: 16))
            .foregroundStyle(Color.black.opacity(0.55))
            .padding(.horizontal, 18).frame(height: 40)
            .background(Color(white: 0.96))
            Divider()
            field(d.english ? "To:" : "收件人：", "product-team@example.com")
            field(d.english ? "Cc:" : "抄送：", "")
            field(d.english ? "Subject:" : "主题：", d.english ? "Final pitch deck for Friday" : "周五路演的终版 PPT")
            Text(d.mailBody)
                .font(.system(size: 14))
                .lineSpacing(4)
                .foregroundStyle(.black.opacity(0.85))
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            if let a = d.attachment {
                HStack(spacing: 10) {
                    Image(systemName: "doc.richtext.fill").font(.system(size: 26)).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a).font(.system(size: 13, weight: .medium))
                        Text("12.4 MB").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.95)))
                .padding(.horizontal, 18)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(label).foregroundStyle(.secondary)
                Text(value).foregroundStyle(.black.opacity(0.85))
                Spacer()
            }
            .font(.system(size: 13.5))
            .padding(.horizontal, 18).frame(height: 34)
            Divider().padding(.leading, 18)
        }
    }
}

private struct BrowserContent: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        let v = d.videos[d.videoIndex % d.videos.count]
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "chevron.left"); Image(systemName: "chevron.right").opacity(0.4)
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").font(.system(size: 10))
                    Text("tube.example/watch?v=\(["k3yb0ard26", "qu13tk3y", "l0wpr0f", "d3skt0ur"][d.videoIndex % 4])")
                    Spacer()
                }
                .font(.system(size: 13))
                .padding(.horizontal, 10).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.92)))
                Image(systemName: "square.and.arrow.up"); Image(systemName: "plus")
            }
            .font(.system(size: 14))
            .foregroundStyle(Color.black.opacity(0.55))
            .padding(.horizontal, 14).frame(height: 40)
            .background(Color(white: 0.96))
            Divider()
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Player(index: d.videoIndex, progress: d.progress, upNext: d.upNext, next: d.videos[(d.videoIndex + 1) % d.videos.count].title,
                           english: d.english)
                    Text(v.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 8) {
                        Circle().fill(Color.orange.opacity(0.8)).frame(width: 26, height: 26)
                        Text(v.channel).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(d.english ? "Up next" : "接下来播放").font(.system(size: 13, weight: .semibold))
                    ForEach(1..<4) { k in
                        let n = d.videos[(d.videoIndex + k) % d.videos.count]
                        HStack(alignment: .top, spacing: 8) {
                            Thumb(index: d.videoIndex + k).frame(width: 110, height: 62).clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(n.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                Text(n.channel).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: 250)
            }
            .padding(18)
            Spacer(minLength: 0)
        }
    }
}

private struct Player: View {
    let index: Int
    let progress: Double
    let upNext: Int?
    let next: String
    let english: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Thumb(index: index)
            if let n = upNext {
                ZStack {
                    Color.black.opacity(0.6)
                    VStack(spacing: 8) {
                        Text(english ? "Up next in \(n)" : "\(n) 秒后播放下一个").font(.system(size: 14)).foregroundStyle(.white.opacity(0.8))
                        Text(next).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    }
                }
            } else {
                Image(systemName: "pause.fill").font(.system(size: 14)).foregroundStyle(.white).padding(10).padding(.bottom, 6)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.35))
                    Rectangle().fill(Color.red).frame(width: g.size.width * progress)
                }
            }
            .frame(height: 4)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// A made-up video frame: a gradient and some keycaps.
private struct Thumb: View {
    let index: Int

    var body: some View {
        let palettes: [[Color]] = [[Color(red: 0.15, green: 0.18, blue: 0.30), Color(red: 0.45, green: 0.30, blue: 0.55)],
                                   [Color(red: 0.10, green: 0.30, blue: 0.30), Color(red: 0.30, green: 0.60, blue: 0.55)],
                                   [Color(red: 0.35, green: 0.20, blue: 0.15), Color(red: 0.85, green: 0.55, blue: 0.35)],
                                   [Color(red: 0.20, green: 0.22, blue: 0.25), Color(red: 0.55, green: 0.60, blue: 0.65)]]
        let p = palettes[index % palettes.count]
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: p, startPoint: .topLeading, endPoint: .bottomTrailing)
                let key = g.size.width / 16
                VStack(spacing: key * 0.25) {
                    ForEach(0..<3) { r in
                        HStack(spacing: key * 0.25) {
                            ForEach(0..<(9 - r), id: \.self) { c in
                                RoundedRectangle(cornerRadius: key * 0.18)
                                    .fill(Color.white.opacity((r + c + index) % 4 == 0 ? 0.85 : 0.55))
                                    .frame(width: key, height: key)
                            }
                        }
                    }
                }
                .rotationEffect(.degrees(-8))
            }
        }
    }
}

private struct FinderContent: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                Text(d.english ? "Favorites" : "个人收藏").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(sidebar, id: \.0) { item in
                    HStack(spacing: 7) {
                        Image(systemName: item.1).foregroundStyle(Color.accentColor).frame(width: 16)
                        Text(item.0)
                    }
                    .font(.system(size: 13))
                    .padding(.vertical, 3).padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 5).fill(item.2 ? Color.black.opacity(0.08) : .clear))
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 170)
            .background(Color(white: 0.95))
            VStack(spacing: 0) {
                HStack {
                    Text(d.english ? "Name" : "名称").frame(maxWidth: .infinity, alignment: .leading)
                    Text(d.english ? "Size" : "大小").frame(width: 70, alignment: .trailing)
                    Text(d.english ? "Kind" : "种类").frame(width: 110, alignment: .leading).padding(.leading, 14)
                    Text(d.english ? "Date Modified" : "修改日期").frame(width: 130, alignment: .leading)
                }
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).frame(height: 26)
                Divider()
                ForEach(Array(d.files.enumerated()), id: \.element.id) { i, f in
                    HStack {
                        HStack(spacing: 8) {
                            Image(systemName: f.symbol).foregroundStyle(Color.accentColor.opacity(0.85)).frame(width: 18)
                            Text(f.name).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(f.size).frame(width: 70, alignment: .trailing).foregroundStyle(.secondary)
                        Text(f.kind).frame(width: 110, alignment: .leading).padding(.leading, 14).foregroundStyle(.secondary)
                        Text(f.date).frame(width: 130, alignment: .leading).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 14).frame(height: 28)
                    .background(i % 2 == 1 ? Color(white: 0.965) : .white)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var sidebar: [(String, String, Bool)] {
        d.english
            ? [("AirDrop", "dot.radiowaves.left.and.right", false), ("Recents", "clock", false), ("Applications", "square.grid.2x2", false),
               ("Desktop", "menubar.dock.rectangle", false), ("Documents", "doc", false), ("Downloads", "arrow.down.circle", true)]
            : [("隔空投送", "dot.radiowaves.left.and.right", false), ("最近使用", "clock", false), ("应用程序", "square.grid.2x2", false),
               ("桌面", "menubar.dock.rectangle", false), ("文稿", "doc", false), ("下载", "arrow.down.circle", true)]
    }
}

private struct SlidesContent: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Image(systemName: "play.fill"); Image(systemName: "plus.rectangle")
                Spacer()
                Text("Aa"); Image(systemName: "chart.pie"); Image(systemName: "photo")
            }
            .font(.system(size: 15)).foregroundStyle(Color.black.opacity(0.55))
            .padding(.horizontal, 18).frame(height: 40).background(Color(white: 0.96))
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(1...7, id: \.self) { i in
                            HStack(alignment: .top, spacing: 6) {
                                Text("\(i + 5)").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                                SlideThumb(index: i, last: i == 7)
                                    .frame(width: 112, height: 63)
                                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(i == 7 ? Color.accentColor : Color.black.opacity(0.12),
                                                                                      lineWidth: i == 7 ? 2.5 : 0.5))
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(width: 150).background(Color(white: 0.94))
                ZStack {
                    Color(white: 0.88)
                    VStack(spacing: 14) {
                        Text(d.english ? "Thank you" : "谢谢").font(.system(size: 46, weight: .bold)).foregroundStyle(.white)
                        Text(d.english ? "Questions & next steps" : "问答 · 下一步").font(.system(size: 18)).foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LinearGradient(colors: [Color(red: 0.16, green: 0.24, blue: 0.48), Color(red: 0.36, green: 0.30, blue: 0.62)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    .padding(28)
                }
            }
        }
    }
}

private struct SlideThumb: View {
    let index: Int
    let last: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if last {
                LinearGradient(colors: [Color(red: 0.16, green: 0.24, blue: 0.48), Color(red: 0.36, green: 0.30, blue: 0.62)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                Color.white
                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(Color.black.opacity(0.65)).frame(width: 50, height: 5)
                    ForEach(0..<3) { k in
                        RoundedRectangle(cornerRadius: 1).fill(Color.black.opacity(0.2)).frame(width: CGFloat(70 - k * 12 - index * 2), height: 3)
                    }
                    if index % 2 == 0 {
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach([10.0, 16, 13, 20], id: \.self) { h in
                                Rectangle().fill(Color.accentColor.opacity(0.7)).frame(width: 6, height: h)
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

private struct SheetsContent: View {
    @ObservedObject var d: DemoDesktop

    static let months: [(en: String, zh: String, value: Double)] =
        [("Jun", "6月", 128), ("Jul", "7月", 142), ("Aug", "8月", 109), ("Sep", "9月", 131)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Image(systemName: "tablecells"); Image(systemName: "chart.bar"); Image(systemName: "function")
                Spacer()
                Image(systemName: "square.and.arrow.up")
            }
            .font(.system(size: 15)).foregroundStyle(Color.black.opacity(0.55))
            .padding(.horizontal, 18).frame(height: 40).background(Color(white: 0.96))
            Divider()
            HStack(alignment: .top, spacing: 26) {
                VStack(spacing: 0) {
                    row(d.english ? "Month" : "月份", d.english ? "Revenue ($k)" : "营收（千美元）", header: true)
                    ForEach(Self.months, id: \.en) { m in
                        row(d.english ? m.en : m.zh, String(format: "%.0f", m.value))
                    }
                    row(d.english ? "Total" : "合计", "510", header: true)
                }
                .frame(width: 250)
                .overlay(Rectangle().stroke(Color.black.opacity(0.12), lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 10) {
                    Text(d.english ? "Monthly revenue, Q3" : "Q3 月度营收").font(.system(size: 15, weight: .semibold))
                    HStack(alignment: .bottom, spacing: 26) {
                        ForEach(Self.months, id: \.en) { m in
                            VStack(spacing: 6) {
                                Text(String(format: "%.0f", m.value)).font(.system(size: 11)).foregroundStyle(.secondary)
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(LinearGradient(colors: [Color(red: 0.30, green: 0.62, blue: 1), Color(red: 0.16, green: 0.42, blue: 0.92)],
                                                         startPoint: .top, endPoint: .bottom))
                                    .frame(width: 46, height: m.value * 1.6)
                                Text(d.english ? m.en : m.zh).font(.system(size: 12))
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(22)
            Spacer(minLength: 0)
        }
    }

    private func row(_ a: String, _ b: String, header: Bool = false) -> some View {
        HStack(spacing: 0) {
            Text(a).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10)
            Divider()
            Text(b).frame(width: 120, alignment: .trailing).padding(.trailing, 10)
        }
        .font(.system(size: 13, weight: header ? .semibold : .regular))
        .frame(height: 30)
        .background(header ? Color(white: 0.95) : .white)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.1)).frame(height: 0.5) }
    }
}

/// "Right ⌥  hold to talk" — what a screencast key overlay shows while the push-to-talk key is held.
private struct KeyHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 10) {
            Text(key).font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 12).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                .shadow(color: .black.opacity(0.25), radius: 0, y: 2)
            Text(label).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
            Image(systemName: "waveform").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

// MARK: - Pictures

private struct SunsetPicture: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                LinearGradient(colors: [Color(red: 0.32, green: 0.28, blue: 0.60), Color(red: 0.95, green: 0.50, blue: 0.45),
                                        Color(red: 1.0, green: 0.78, blue: 0.45)], startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(red: 1, green: 0.88, blue: 0.62)).frame(width: w * 0.22)
                    .shadow(color: Color(red: 1, green: 0.75, blue: 0.5), radius: 30).offset(x: w * 0.12, y: h * 0.12)
                Hills(seed: 0.2).fill(Color(red: 0.45, green: 0.25, blue: 0.42)).offset(y: h * 0.18)
                Hills(seed: 1.3).fill(Color(red: 0.25, green: 0.15, blue: 0.30)).offset(y: h * 0.32)
                ForEach(0..<3) { i in
                    Image(systemName: "bird.fill").font(.system(size: 12 + CGFloat(i) * 3)).foregroundStyle(Color(red: 0.25, green: 0.15, blue: 0.30))
                        .offset(x: -w * 0.25 + CGFloat(i) * 28, y: -h * 0.22 + CGFloat(i % 2) * 14)
                }
            }
        }
    }
}

private struct Hills: Shape {
    let seed: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: r.maxY))
        for x in stride(from: 0.0, through: Double(r.width), by: 6) {
            let y = r.height * 0.55 + sin(x / 70 + seed) * 22 + sin(x / 23 + seed * 3) * 8
            p.addLine(to: CGPoint(x: x, y: y))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// A cut-away mechanical keyswitch: housing, stem, spring.
private struct KeyswitchPicture: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.12, green: 0.14, blue: 0.20), Color(red: 0.22, green: 0.24, blue: 0.34)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 50) {
                VStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.95, green: 0.35, blue: 0.30)).frame(width: 36, height: 54)   // stem
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.85)).frame(width: 120, height: 46)                 // top housing
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.75)).frame(width: 130, height: 70)              // bottom housing
                        Spring().stroke(Color(red: 0.85, green: 0.85, blue: 0.9), lineWidth: 3).frame(width: 34, height: 56)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(["Stem", "Housing", "Spring · 45 g"], id: \.self) { t in
                        HStack(spacing: 8) {
                            Rectangle().fill(Color.white.opacity(0.5)).frame(width: 26, height: 1)
                            Text(t).font(.system(size: 15, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
            }
        }
    }
}

private struct Spring: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let turns = 7.0
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        for i in 0...Int(turns * 2) {
            p.addLine(to: CGPoint(x: i % 2 == 0 ? r.maxX : r.minX, y: r.minY + r.height * Double(i + 1) / (turns * 2 + 1)))
        }
        return p
    }
}

// MARK: - Pointer

private struct PointerLayer: View {
    @ObservedObject var d: DemoDesktop

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            Arrow()
                .fill(Color.black)
                .overlay(Arrow().stroke(Color.white, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round)))
                .frame(width: 13, height: 21)
                .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                .scaleEffect(d.pressed ? 0.85 : 1, anchor: .topLeading)
                .offset(x: d.pointer.x, y: d.pointer.y)
        }
        .frame(width: d.size.width, height: d.size.height, alignment: .topLeading)
    }
}

/// The classic arrow cursor, tip at the top-left corner.
private struct Arrow: Shape {
    func path(in r: CGRect) -> Path {
        let sx = r.width / 13, sy = r.height / 21
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        for (x, y) in [(0.0, 17.0), (4.0, 13.2), (6.8, 19.6), (9.4, 18.5), (6.7, 12.2), (12.0, 12.2)] {
            p.addLine(to: CGPoint(x: x * sx, y: y * sy))
        }
        p.closeSubpath()
        return p
    }
}
