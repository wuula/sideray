import AppKit

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let state: AppState
    private let configStore: ConfigStore
    private let perception: PerceptionHub
    private let showOnboarding: () -> Void
    var onSettings: (() -> Void)?
    /// Share inbox: whether the feature is on, and how many cards are unread (→ dot on the icon).
    var shareStatus: () -> (enabled: Bool, unread: Int, total: Int) = { (false, 0, 0) }
    var onShares: (() -> Void)?
    /// Unread messages in the chat thread, and how to open it.
    var chatUnread: () -> Int = { 0 }
    var onChat: (() -> Void)?
    /// Non-nil when proactive watching is paused by today's budget cap.
    var budgetPaused: () -> String? = { nil }
    /// Newer GitHub Release available, if any.
    var availableUpdate: () -> UpdateChecker.UpdateInfo? = { nil }

    init(state: AppState, configStore: ConfigStore, perception: PerceptionHub, showOnboarding: @escaping () -> Void) {
        self.state = state
        self.configStore = configStore
        self.perception = perception
        self.showOnboarding = showOnboarding
        super.init()
        let menu = NSMenu()
        menu.delegate = self // rebuilt lazily on open; nothing runs while closed
        item.menu = menu
        refresh()
    }

    func refresh() {
        let missing = !Permissions.allRequiredGranted
        let image: NSImage? = missing && !state.paused
            ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "SideRay")
            : Self.orbGlyph(sleeping: state.paused)
        image?.isTemplate = true
        let unread = chatUnread()   // delivered cards are in the thread too — count them once
        item.button?.image = unread > 0 ? image.map(Self.withDot) : image
        item.button?.appearsDisabled = state.paused
        item.button?.toolTip = state.paused ? L10n.s("SideRay：已暂停", "SideRay: Paused")
            : (unread > 0
               ? L10n.s("SideRay：给你留了 \(unread) 条", "SideRay: \(unread) new \(unread == 1 ? "message" : "messages")")
               : L10n.s("SideRay：观察中", "SideRay: Watching"))
    }

    /// Her face as a menu-bar glyph: a filled disc with the eyes cut out (template, follows the menu bar's colour).
    /// Paused → eyes closed.
    static func orbGlyph(sleeping: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let disc = NSRect(x: 2, y: 2, width: 14, height: 14)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: disc).fill()
            NSGraphicsContext.current?.compositingOperation = .clear
            for x in [7.0, 11.0] {   // eye centres
                if sleeping {
                    NSBezierPath(roundedRect: NSRect(x: x - 1.2, y: 8.7, width: 2.4, height: 1.1), xRadius: 0.55, yRadius: 0.55).fill()
                } else {
                    NSBezierPath(ovalIn: NSRect(x: x - 1.15, y: 8.1, width: 2.3, height: 2.3)).fill()
                }
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "SideRay"
        return img
    }

    /// The icon plus a small unread dot (still a template image, so it follows the menu bar's colour).
    static func withDot(_ base: NSImage) -> NSImage {
        let size = NSSize(width: max(base.size.width, 18) + 4, height: max(base.size.height, 16))
        let out = NSImage(size: size, flipped: false) { rect in
            base.draw(in: NSRect(x: 0, y: (rect.height - base.size.height) / 2, width: base.size.width, height: base.size.height))
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.width - 6, y: rect.height - 6, width: 6, height: 6)).fill()
            return true
        }
        out.isTemplate = true
        return out
    }

    // MARK: NSMenuDelegate

    /// Kept short on purpose: status, pause, settings, quit. Warnings appear only when something is wrong;
    /// everything else lives in the settings window.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = configStore.config

        let status: String
        if state.paused {
            status = state.resumeAt.map {
                let t = $0.formatted(date: .omitted, time: .shortened)
                return L10n.s("已暂停（\(t) 恢复）", "Paused (resumes at \(t))")
            } ?? L10n.s("已暂停", "Paused")
        } else {
            status = L10n.s("观察中", "Watching")
        }
        menu.addItem(disabled("SideRay — \(status)"))

        // Only when something needs attention.
        if !Permissions.allRequiredGranted {
            menu.addItem(action(L10n.s("⚠︎ 权限未完成，点此处理…", "⚠︎ Permissions Needed…"), #selector(openOnboarding)))
        } else if !state.paused && !perception.isCapturing {
            menu.addItem(action(L10n.s("⚠︎ 屏幕采集未运行，检查权限…", "⚠︎ Screen Capture Not Running, Check Permissions…"), #selector(openOnboarding)))
        }
        if configStore.lastError != nil {
            menu.addItem(disabled(L10n.s("⚠︎ config.json 解析失败，沿用上次的配置", "⚠︎ Failed to parse config.json, using previous config")))
        }
        if let budget = budgetPaused() {
            menu.addItem(action(L10n.s("⚠︎ \(budget)，点此调整上限…", "⚠︎ \(budget) — adjust limit…"), #selector(openSettings)))
        }
        for (name, reason) in ProviderHealth.shared.outages().sorted(by: { $0.key < $1.key }) {
            menu.addItem(disabled(L10n.s("⚠︎ \(name) 暂不可用（\(reason)），正在用备用", "⚠︎ \(name) unavailable (\(reason)), using fallback")))
        }
        if let upd = availableUpdate() {
            menu.addItem(action(L10n.s("↑ 有新版本 v\(upd.version)，前往下载…", "↑ Update available: v\(upd.version)…"), #selector(openUpdate)))
        }
        menu.addItem(.separator())

        let toggle = action(state.paused ? L10n.s("恢复观察", "Resume Watching") : L10n.s("暂停观察", "Pause Watching"), #selector(togglePause))
        if let combo = KeyCombo.parse(cfg.hotkeys.togglePause) {
            toggle.keyEquivalent = combo.keyEquivalent
            toggle.keyEquivalentModifierMask = combo.modifierFlags
        }
        let chat = chatUnread()
        let chatItem = action(chat > 0
                              ? L10n.s("和 SideRay 聊天（\(chat) 条新消息）…", "Chat with SideRay (\(chat) new)…")
                              : L10n.s("和 SideRay 聊天…", "Chat with SideRay…"), #selector(openChat))
        menu.insertItem(chatItem, at: 1)
        menu.insertItem(.separator(), at: 2)
        menu.addItem(toggle)
        let settingsItem = action(L10n.s("设置…", "Settings…"), #selector(openSettings))
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quit = action(L10n.s("退出 SideRay", "Quit SideRay"), #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    // MARK: Actions

    @objc private func togglePause() { state.togglePause() }
    @objc private func openOnboarding() { showOnboarding() }
    @objc private func openSettings() { onSettings?() }
    @objc private func openShares() { onShares?() }
    @objc private func openChat() { onChat?() }
    @objc private func openUpdate() { if let url = availableUpdate()?.url { NSWorkspace.shared.open(url) } }
    @objc private func quit() { NSApp.terminate(nil) }

    /// Reveal the latest keyframe in Finder (debug aid; called from the settings window).
    func exportKeyframe() {
        if let url = perception.exportLatestKeyframe() {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSSound.beep()
        }
    }

    // MARK: Helpers

    private func action(_ title: String, _ sel: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        it.target = self
        return it
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }
}
