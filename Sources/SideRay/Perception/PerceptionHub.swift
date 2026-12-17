import AppKit
import IOKit.ps

/// Wires the sensors together and owns their lifecycle:
/// runs only when not paused, screen unlocked and awake. Applies privacy, writes the journal,
/// adapts frame rate to power state.
@MainActor
final class PerceptionHub {
    let context = ContextSensor()
    private(set) var screen: ScreenSensor!
    private(set) var journal: Journal?

    private(set) var latestKeyframe: Keyframe?
    private(set) var privacy: PrivacyDecision = .allow
    private(set) var lastSkipReason: String?
    /// For the Watcher (P3).
    var onKeyframe: ((Keyframe, ScreenContext) -> Void)?
    var onContext: ((ScreenContext) -> Void)?
    var onStatusChange: (() -> Void)?
    /// Screen woke up or session unlocked (the user is probably back).
    var onWake: (() -> Void)?

    private var config: SideRayConfig
    private var paused = false
    private var locked = false
    private var asleep = false
    private var lastTimelineKey: String?
    private var lastDisplayID: CGDirectDisplayID?
    private var tokens: [NSObjectProtocol] = []
    private var maintenanceTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?

    init(config: SideRayConfig) {
        self.config = config
        screen = ScreenSensor(
            onKeyframe: { [weak self] kf in Task { @MainActor in self?.handleKeyframe(kf) } },
            onSkip: { [weak self] reason in Task { @MainActor in self?.handleSkip(reason) } },
            onStop: { [weak self] _ in Task { @MainActor in self?.scheduleRestart() } })
        do {
            journal = try Journal(url: Paths.journal)
        } catch {
            Log.app.error("journal unavailable: \(String(describing: error), privacy: .public)")
        }
        context.onChange = { [weak self] ctx in self?.handleContext(ctx) }
        observeSystem()
        startMaintenance()
    }

    var shouldRun: Bool { !paused && !locked && !asleep }
    var isCapturing: Bool { screen.isRunning }

    func setPaused(_ p: Bool) {
        paused = p
        reconcile()
    }

    func apply(config new: SideRayConfig) {
        config = new
        handleContext(context.current) // re-evaluate privacy with new rules
        Task { await screen.update(settings: screenSettings(), preferredFrame: context.current.windowFrame) }
    }

    func exportLatestKeyframe() -> URL? {
        guard let kf = latestKeyframe else { return nil }
        let dir = Paths.home.appendingPathComponent("debug", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("last-keyframe.jpg")
        return (try? kf.jpeg.write(to: url)) != nil ? url : nil
    }

    // MARK: Lifecycle

    private func reconcile() {
        if shouldRun {
            context.start()
            guard !screen.isRunning, CGPreflightScreenCaptureAccess() else { return }
            Task {
                do {
                    try await screen.start(settings: screenSettings(), preferredFrame: context.current.windowFrame)
                } catch {
                    Log.app.error("screen start failed: \(String(describing: error), privacy: .public)")
                }
                onStatusChange?()
            }
        } else {
            context.stop()
            Task { await screen.stop(); onStatusChange?() }
        }
        onStatusChange?()
    }

    func start() { reconcile() }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, self.shouldRun else { return }
            self.reconcile()
        }
    }

    private func screenSettings() -> ScreenSensor.Settings {
        let p = config.perception
        return .init(fps: currentFps(), settle: p.settleSeconds, threshold: p.changeThreshold,
                     maxLongSide: p.maxLongSide, maxBytes: p.maxJPEGBytes,
                     excludedBundleIDs: config.privacy.excludedBundleIDs)
    }

    private func currentFps() -> Double {
        let p = config.perception
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return p.lowPowerFps }
        if Self.onBattery() { return p.batteryFps }
        return p.fps
    }

    private static func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPMBatteryPowerKey
    }

    // MARK: Events

    private func handleContext(_ ctx: ScreenContext) {
        let decision = PrivacyFilter.evaluate(ctx, config: config.privacy)
        if decision != privacy {
            privacy = decision
            screen.setPrivacy(decision)
            onStatusChange?()
        }

        // Timeline: one row per app/title/URL change. Pending browser lookups wait for the URL.
        if !ctx.browserLookupPending, !ctx.bundleID.isEmpty, !ctx.isTransient, ctx.timelineKey != lastTimelineKey {
            lastTimelineKey = ctx.timelineKey
            let isPrivate = decision.isBlocked
            Task { [journal] in await journal?.record(ctx, isPrivate: isPrivate) }
        }

        // Follow the focused window across displays.
        if let f = ctx.windowFrame, let id = Self.displayID(at: CGPoint(x: f.midX, y: f.midY)), id != lastDisplayID {
            lastDisplayID = id
            Task { await screen.retarget(preferredFrame: f) }
        }
        onContext?(ctx)
    }

    private func handleKeyframe(_ kf: Keyframe) {
        latestKeyframe = kf
        lastSkipReason = nil
        Metrics.log("keyframe", ["bytes": kf.jpeg.count, "w": kf.width, "h": kf.height,
                                 "quality": (kf.quality * 100).rounded() / 100, "app": context.current.bundleID])
        onKeyframe?(kf, context.current)
        onStatusChange?()
    }

    private func handleSkip(_ reason: String) {
        lastSkipReason = reason
        Metrics.log("frame_skipped", ["reason": "privacy: \(reason)"])
        onStatusChange?()
    }

    private static func displayID(at p: CGPoint) -> CGDirectDisplayID? {
        var id = CGDirectDisplayID()
        var count: UInt32 = 0
        return CGGetDisplaysWithPoint(p, 1, &id, &count) == .success && count > 0 ? id : nil
    }

    // MARK: System notifications

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        let dnc = DistributedNotificationCenter.default()
        // Handlers receive only the app (if any) — Notification itself isn't Sendable.
        func on(_ center: NotificationCenter, _ name: Notification.Name,
                _ body: @escaping @MainActor (NSRunningApplication?) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { body(app) }
            })
        }
        on(dnc, .init("com.apple.screenIsLocked")) { [weak self] _ in self?.locked = true; self?.reconcile() }
        on(dnc, .init("com.apple.screenIsUnlocked")) { [weak self] _ in self?.locked = false; self?.reconcile(); self?.onWake?() }
        on(ws, NSWorkspace.screensDidSleepNotification) { [weak self] _ in self?.asleep = true; self?.reconcile() }
        on(ws, NSWorkspace.screensDidWakeNotification) { [weak self] _ in self?.asleep = false; self?.reconcile(); self?.onWake?() }
        on(ws, NSWorkspace.didLaunchApplicationNotification) { [weak self] app in
            guard let self, let id = app?.bundleIdentifier, self.config.privacy.excludedBundleIDs.contains(id) else { return }
            Task { await self.screen.retarget(preferredFrame: self.context.current.windowFrame, force: true) }
        }
        on(NotificationCenter.default, .NSProcessInfoPowerStateDidChange) { [weak self] _ in
            guard let self else { return }
            Task { await self.screen.update(settings: self.screenSettings(), preferredFrame: self.context.current.windowFrame) }
        }
        on(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            guard let self else { return }
            Task { await self.screen.retarget(preferredFrame: self.context.current.windowFrame, force: true) }
        }
    }

    /// Journal pruning now and daily; also re-checks battery state (no cheap notification for AC↔battery).
    private func startMaintenance() {
        maintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let days = self.config.privacy.journalRetentionDays
                if let n = await self.journal?.prune(olderThanDays: days), n > 0 {
                    Log.app.info("journal pruned \(n) rows")
                }
                try? await Task.sleep(for: .seconds(600))
                await self.screen.update(settings: self.screenSettings(), preferredFrame: self.context.current.windowFrame)
            }
        }
    }
}
