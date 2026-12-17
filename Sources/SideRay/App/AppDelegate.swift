import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    private var configStore: ConfigStore!
    private var menuBar: MenuBarController!
    private var perception: PerceptionHub!
    private var coordinator: Coordinator!
    private var watcher: Watcher!
    private let activity = ActivityMonitor()
    let mcp = MCPHub()
    private lazy var memory = MemoryLearner(store: MemoryStore(), configStore: configStore)
    private lazy var shares = ShareCenter(configStore: configStore, memory: memory.store)
    private var sharePanel: SharePanelController?
    private var chatWindow: ChatWindowController?
    private var dock: DockedAvatarPanel!
    private var onboarding: OnboardingWindowController?
    private var settingsModel: SettingsModel?
    private var settings: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            Log.app.info("another SideRay instance is running; exiting")
            NSApp.terminate(nil)
            return
        }
        if !Permissions.runningFromAppBundle {
            Log.app.warning("not running from a .app bundle — TCC permissions will attach to the parent process")
        }

        Paths.ensureDirectories()
        installEditMenu()
        configStore = ConfigStore()
        L10n.apply(configStore.config.ui.language)
        perception = PerceptionHub(config: configStore.config)
        menuBar = MenuBarController(state: state, configStore: configStore, perception: perception) { [weak self] in
            self?.showOnboarding()
        }

        coordinator = Coordinator(configStore: configStore, perception: perception)
        activity.start()
        watcher = Watcher(configStore: configStore, perception: perception, activity: activity)
        coordinator.watcher = watcher
        watcher.situation = { [weak self] in
            guard let self else { return .init() }
            let ctx = self.perception.context.current
            return .init(isFullscreen: ctx.isFullscreen, inMeeting: MeetingDetector.inMeeting(ctx),
                         isTyping: self.activity.isTyping(), userBusy: self.coordinator.isUserBusy)
        }
        watcher.onRemark = { [weak self] r in
            self?.coordinator.present(r)
            if let img = r.image { self?.shares.addChatImage(line: r.decision.line, image: img) }
        }
        perception.onContext = { [weak self] ctx in
            self?.watcher.noteContext(ctx)
            self?.coordinator.maybeAskDailyGoal()
            self?.coordinator.maybeDebrief()
            self?.memory.maybeDaily()
            self?.shares.noteActivity()
        }
        perception.onKeyframe = { [weak self] _, _ in self?.watcher.noteKeyframe() }
        perception.onWake = { [weak self] in self?.watcher.noteWake() }
        watcher.start()
        coordinator.conversation.registry.mcp = mcp
        mcp.onChange = { [weak self] in self?.menuBar.refresh() }
        mcp.apply(configStore.config.mcpServers)
        menuBar.onSettings = { [weak self] in self?.showSettings() }
        menuBar.shareStatus = { [weak self] in
            guard let self else { return (false, 0, 0) }
            return (self.shares.enabled, self.shares.unread, self.shares.inbox.count)
        }
        menuBar.onShares = { [weak self] in self?.showShares() }
        shares.isPaused = { [weak self] in self?.state.paused ?? true }
        shares.onChange = { [weak self] in self?.menuBar.refresh() }
        shares.onDelivered = { [weak self] item in
            self?.coordinator.thread.add(.her, .share, text: item.line, kind: .card, card: item, notify: true)
        }
        menuBar.chatUnread = { [weak self] in self?.coordinator.thread.unread ?? 0 }
        menuBar.onChat = { [weak self] in self?.showChat() }
        dock = DockedAvatarPanel(avatar: coordinator.avatar)
        dock.onClick = { [weak self] in self?.showChat() }
        dock.makeMenu = { [weak self] in self?.dockMenu() ?? NSMenu() }
        coordinator.avatar.sleeping = state.paused
        applyAvatar(configStore.config)
        coordinator.thread.onChange = { [weak self] in
            guard let self else { return }
            self.menuBar.refresh()
            self.dock.setUnread(self.coordinator.thread.unread)
        }
        dock.setUnread(coordinator.thread.unread)
        menuBar.refresh()
        watcher.externalContext = { [weak self] in await self?.mcp.contextText() }
        memory.journal = { [weak self] in self?.perception.journal }
        watcher.memoryContext = { [weak self] q in self?.memory.context(for: q) }
        coordinator.conversation.memoryContext = { [weak self] q in self?.memory.context(for: q) }
        coordinator.conversation.onSessionEnd = { [weak self] turns in self?.memory.conversationEnded(turns) }

        registerHotkeys(configStore.config)
        configStore.onChange { [weak self] cfg in
            L10n.apply(cfg.ui.language)
            self?.registerHotkeys(cfg)
            self?.perception.apply(config: cfg)
            self?.coordinator.applyConfig(cfg)
            self?.watcher.apply(config: cfg)
            self?.mcp.apply(cfg.mcpServers)
            self?.menuBar.refresh()
            self?.dock.refreshTooltip()
            self?.settings?.refreshTitle()
            self?.sharePanel?.refreshTitle()
            self?.onboarding?.refreshTitle()
            self?.applyAvatar(cfg)
        }
        state.onChange { [weak self] in
            guard let self else { return }
            self.coordinator.avatar.sleeping = self.state.paused
            self.perception.setPaused(self.state.paused)
            self.watcher.setPaused(self.state.paused)
            self.coordinator.flash(self.state.paused ? L10n.s("⏸ 已暂停观察", "⏸ Watching paused") : L10n.s("▶︎ 已恢复观察", "▶︎ Watching resumed"))
            self.menuBar.refresh()
        }
        perception.onStatusChange = { [weak self] in self?.menuBar.refresh() }
        perception.start()

        if ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_CONFIRM"] != nil {
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            Task { await SelfTest.confirmPanel(outDir: out) }
            return
        }
        if ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_SETTINGS"] != nil {
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            Task { await SelfTest.settings(open: { [weak self] in self?.showSettings(); return self?.settingsModel }, outDir: out) }
            return
        }
        if let script = ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_DEMO"] {
            // README media: scripted moments on a desktop drawn in code, captured from SideRay's own windows only.
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            let hooks = DemoRecorder.Hooks(
                avatar: coordinator.avatar, caption: coordinator.caption, dock: dock, inputBar: coordinator.inputBar,
                imageBubble: coordinator.imageBubble, thread: coordinator.thread,
                showChat: { [weak self] in self?.showChat() },
                showSettings: { [weak self] in self?.showSettings(); return self?.settingsModel })
            Task { await DemoRecorder.run(scriptPath: script, outDir: out, hooks: hooks) }
            return
        }
        if ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_CHAT"] != nil {
            // Chat window over whatever chat.jsonl SIDERAY_HOME holds; mood via SIDERAY_SELFTEST_MOOD.
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            Task {
                self.showChat()
                if let q = ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_CHAT_SEND"] {
                    // Real round trip through the thread (uses the configured chat model), then snapshot.
                    try? await Task.sleep(for: .seconds(1))
                    self.coordinator.sendFromThread(q)
                    for _ in 0..<120 where self.coordinator.thread.pending != nil { try? await Task.sleep(for: .milliseconds(500)) }
                    print("SELFTEST answer: \(self.coordinator.thread.messages.last?.text ?? "-")")
                }
                switch ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_MOOD"] {
                case "thinking": self.coordinator.avatar.mood = .thinking; self.coordinator.thread.pending = ""
                case "speaking": self.coordinator.avatar.mood = .speaking
                default: break
                }
                try? await Task.sleep(for: .seconds(3))
                await SelfTest.snapshotOwnWindows(to: out.appendingPathComponent("chat.png"))
                exit(0)
            }
            return
        }
        if let mood = ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_AVATAR"] {
            // Docked figure only: idle | sleeping | listening | thinking | speaking | sharing | unread.
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            Task {
                self.dock.setVisible(true)
                switch mood {
                case "sleeping": self.coordinator.avatar.sleeping = true
                case "listening": self.coordinator.avatar.mood = .listening
                case "thinking": self.coordinator.avatar.mood = .thinking
                case "speaking": self.coordinator.avatar.mood = .speaking
                case "sharing": self.coordinator.avatar.mood = .sharing
                case "unread": self.dock.setUnread(3)
                default: break
                }
                try? await Task.sleep(for: .seconds(1.5))
                await SelfTest.snapshotOwnWindows(to: out.appendingPathComponent("avatar-\(mood).png"), onlyDock: true)
                exit(0)
            }
            return
        }
        if let line = ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_CAPTION"] {
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            let d = WatcherDecision(speak: true, urgency: .low, line: line, topic: "测试", reason: "", needsDeepLook: false)
            Task {
                try? await Task.sleep(for: .seconds(1))
                self.coordinator.present(Watcher.Remark(decision: d, logID: nil, isChat: true))
                try? await Task.sleep(for: .seconds(1))
                await SelfTest.snapshotOwnWindows(to: out.appendingPathComponent("caption.png"))
                exit(0)
            }
            return
        }
        if let path = ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_IMAGE"] {
            // Small-talk line + picture bubble, screenshot (set ui.speakRemarks=false in the test config to stay silent).
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            let d = WatcherDecision(speak: true, urgency: .low, line: "看到一张手冲的照片，想起你在调研磨度", topic: "手冲咖啡",
                                    reason: "", needsDeepLook: false, image: .web, imageQuery: "pour over coffee")
            let img = ChatImage(kind: .web, query: "pour over coffee", file: URL(fileURLWithPath: path),
                                credit: "Wikimedia Commons · Cerebral726 · CC BY-SA 4.0", pageURL: nil)
            Task {
                try? await Task.sleep(for: .seconds(1))
                self.coordinator.present(Watcher.Remark(decision: d, logID: nil, isChat: true, image: img))
                try? await Task.sleep(for: .seconds(1.5))
                await SelfTest.snapshotOwnWindows(to: out.appendingPathComponent("image-bubble.png"))
                exit(0)
            }
            return
        }
        if ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_SHARES"] != nil {
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_OUT"] ?? "/tmp")
            Task {
                self.showShares()
                try? await Task.sleep(for: .seconds(4))   // let the card images load
                await SelfTest.snapshotOwnWindows(to: out.appendingPathComponent("shares.png"))
                exit(0)
            }
            return
        }
        if let q = ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_UI"], !q.isEmpty {
            Task { await SelfTest.run(question: q, coordinator: coordinator) }
            return
        }
        if !Permissions.allRequiredGranted { showOnboarding() }
        Log.app.info("SideRay started")
    }

    func applicationWillTerminate(_ notification: Notification) { mcp.shutdown() }

    // MARK: Her figure

    private var loadedSkin: Bool?

    /// Load (or drop) the custom look and show / hide the docked figure.
    func applyAvatar(_ cfg: SideRayConfig, reloadSkin: Bool = false) {
        if reloadSkin || loadedSkin != cfg.ui.customAvatar {
            loadedSkin = cfg.ui.customAvatar
            let skin = cfg.ui.customAvatar ? AvatarSkin.load(from: Paths.avatarDir) : nil
            if cfg.ui.customAvatar && skin == nil { Log.app.error("custom avatar: no usable image in \(Paths.avatarDir.path, privacy: .public)") }
            coordinator.avatar.skin = skin
            if dock.isVisible { dock.layout() }
        }
        dock.setVisible(cfg.ui.showAvatar)
    }

    private func dockMenu() -> NSMenu {
        let menu = NSMenu()
        let unread = coordinator.thread.unread
        menu.addItem(item(unread > 0
                          ? L10n.s("和她聊天（\(unread) 条新消息）…", "Chat with her (\(unread) new)…")
                          : L10n.s("和她聊天…", "Chat with her…")) { [weak self] in self?.showChat() })
        menu.addItem(item(L10n.s("打字问她…", "Ask her by typing…")) { [weak self] in self?.coordinator.toggleInputBar() })
        menu.addItem(item(state.paused ? L10n.s("恢复观察", "Resume Watching") : L10n.s("暂停观察", "Pause Watching")) { [weak self] in self?.state.togglePause() })
        menu.addItem(.separator())
        menu.addItem(item(L10n.s("换个形象…", "Change Avatar…")) { [weak self] in self?.showSettings() })
        menu.addItem(item(L10n.s("先藏起来（设置里可以再打开）", "Hide for now (re-enable in Settings)")) { [weak self] in
            guard let self else { return }
            var cfg = self.configStore.config
            cfg.ui.showAvatar = false
            try? self.configStore.save(cfg)
        })
        return menu
    }

    private func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        ClosureMenuItem(title: title, run: run)
    }

    func showChat() {
        if chatWindow == nil {
            chatWindow = ChatWindowController(
                store: coordinator.thread, avatar: coordinator.avatar,
                status: { [weak self] in
                    guard let self else { return "" }
                    return self.state.paused ? L10n.s("已暂停观察", "Watching paused") : L10n.s("在你身边", "By your side")
                },
                actions: .init(
                    send: { [weak self] q in self?.coordinator.sendFromThread(q) },
                    speak: { [weak self] t in self?.coordinator.speakAloud(t) },
                    openShares: { [weak self] in self?.showShares() },
                    cardOpened: { [weak self] id in self?.shares.react(id, .opened) }),
                onClose: { [weak self] in self?.chatWindow = nil })
        }
        chatWindow?.show()
    }

    func showShares() {
        if sharePanel == nil {
            sharePanel = SharePanelController(center: shares, actions: .init(
                speak: { [weak self] t in self?.coordinator.speakAloud(t) },
                discuss: { [weak self] item in self?.coordinator.discuss(item) }
            ), onClose: { [weak self] in self?.sharePanel = nil })
        }
        sharePanel?.show()
    }

    func showSettings() {
        if settings == nil {
            let model = settingsModel ?? SettingsModel(store: configStore, state: state)
            settingsModel = model
            model.previewVoice = { [weak self] in self?.coordinator.previewVoice() }
            model.latestFrame = { [weak self] in self?.coordinator.latestFrameJPEG() }
            model.memory = memory.store
            model.avatar = coordinator.avatar
            model.reloadAvatar = { [weak self] in
                guard let self else { return }
                self.applyAvatar(self.configStore.config, reloadSkin: true)
            }
            model.actions = .init(
                debrief: { [weak self] in self?.coordinator.runDebrief(manual: true) },
                review: { [weak self] in self?.coordinator.runReview() },
                permissions: { [weak self] in self?.showOnboarding() },
                exportKeyframe: { [weak self] in self?.menuBar.exportKeyframe() })
            model.suspendHotkeys = { [weak self] off in
                guard let self else { return }
                if off { HotkeyCenter.shared.unregisterAll() } else { self.registerHotkeys(self.configStore.config) }
            }
            settings = SettingsWindowController(model: model) { [weak self] in self?.settings = nil }
        }
        settings?.show()
    }

    private func registerHotkeys(_ cfg: SideRayConfig) {
        let hotkeys = cfg.hotkeys
        let center = HotkeyCenter.shared
        center.unregisterAll()
        if let combo = KeyCombo.parse(hotkeys.togglePause) {
            center.register(combo) { [weak self] in self?.state.togglePause() }
        } else {
            Log.app.error("invalid hotkey togglePause: \(hotkeys.togglePause, privacy: .public)")
        }
        if let combo = KeyCombo.parse(hotkeys.inputBar) {
            center.register(combo) { [weak self] in self?.coordinator.toggleInputBar() }
        } else {
            Log.app.error("invalid hotkey inputBar: \(hotkeys.inputBar, privacy: .public)")
        }
        // Only grab ⌃⌥Space globally when realtime voice is actually switched on.
        if cfg.roles.realtime?.isOn == true, let combo = KeyCombo.parse(hotkeys.realtime) {
            center.register(combo) { [weak self] in self?.coordinator.toggleRealtime() }
        }
        // Push-to-talk (right ⌥) is a modifier gesture, handled by PushToTalk, not Carbon.
    }

    /// Accessory apps have no menu bar, but ⌘C/⌘V/⌘A/⌘Z are routed through the main menu's
    /// key equivalents — without this the input bar and transcript can't copy/paste.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func showOnboarding() {
        if onboarding == nil {
            onboarding = OnboardingWindowController { [weak self] in
                self?.onboarding = nil
                self?.menuBar.refresh()
            }
        }
        onboarding?.show()
    }
}
