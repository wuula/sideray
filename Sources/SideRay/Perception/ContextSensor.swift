import AppKit
import ApplicationServices

/// Event-driven text context: app switches (NSWorkspace) + focus/title changes (AXObserver).
/// No polling — reads happen only after a notification, debounced.
@MainActor
final class ContextSensor {
    private(set) var current = ScreenContext()
    var onChange: ((ScreenContext) -> Void)?

    private var running = false
    private var observer: AXObserver?
    private var observedApp: AXUIElement?
    private var observedPid: pid_t = 0
    private var workspaceToken: NSObjectProtocol?
    private var pendingRead: DispatchWorkItem?
    private let debounce: TimeInterval = 0.25

    // Browser URL/mode cache, keyed by bundle + window title (re-query only when the title changes).
    private var browserCacheKey: String?
    private var browserCache: (url: String?, privateMode: Bool) = (nil, false)
    private var browserLookupKey: String?

    func start() {
        guard !running else { return }
        running = true
        workspaceToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.attach(to: app)
                self?.scheduleRead(delay: 0)
            }
        }
        attach(to: NSWorkspace.shared.frontmostApplication)
        scheduleRead(delay: 0)
    }

    func stop() {
        guard running else { return }
        running = false
        if let workspaceToken { NSWorkspace.shared.notificationCenter.removeObserver(workspaceToken) }
        workspaceToken = nil
        pendingRead?.cancel()
        detach()
    }

    /// Fresh read that waits (bounded) for an in-flight browser URL/incognito lookup, so a question asked
    /// right after navigating isn't needlessly treated as "privacy unknown → no screenshot".
    func refreshSettled(timeout: TimeInterval = 1.5) async -> ScreenContext {
        var ctx = refreshNow()
        let deadline = Date().addingTimeInterval(timeout)
        while ctx.browserLookupPending && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            ctx = refreshNow()
        }
        return ctx
    }

    /// Force a fresh read (e.g. right before a chat request).
    func refreshNow() -> ScreenContext {
        let ctx = read()
        if running { publishIfChanged(ctx) } else { current = ctx }
        return ctx
    }

    // MARK: AX observation

    private func attach(to app: NSRunningApplication?) {
        guard let app, app.processIdentifier != observedPid else { return }
        detach()
        observedPid = app.processIdentifier
        guard AXIsProcessTrusted(), app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }

        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.25) // never let a hung app stall us
        observedApp = appEl

        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let isValue = (notification as String) == "AXValueChanged"
            let sensor = Unmanaged<ContextSensor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                if isValue { sensor.scheduleThrottledRead() } else { sensor.scheduleRead(delay: sensor.debounce) }
            }
        }
        guard AXObserverCreate(app.processIdentifier, callback, &obs) == .success, let obs else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var notes = ["AXFocusedWindowChanged", "AXMainWindowChanged", "AXFocusedUIElementChanged",
                     "AXTitleChanged", "AXWindowMoved", "AXWindowResized"]
        // Text changes only where they feed a feature (error radar / pre-send check):
        // in browsers/Electron apps they can fire constantly.
        let bid = app.bundleIdentifier ?? ""
        if ErrorRadar.appliesTo(bid) || SendGuard.appliesTo(bid) { notes.append("AXValueChanged") }
        for n in notes { AXObserverAddNotification(obs, appEl, n as CFString, refcon) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedApp = nil
        observedPid = 0
    }

    private func scheduleRead(delay: TimeInterval) {
        guard running else { return }
        pendingRead?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                self.publishIfChanged(self.read())
            }
        }
        pendingRead = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private var lastThrottledRead: TimeInterval = 0
    private var throttledPending = false

    /// Value changes (typing, terminal output) can be continuous: read at most once per second.
    private func scheduleThrottledRead() {
        guard running, !throttledPending else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let wait = max(debounce, 1.0 - (now - lastThrottledRead))
        throttledPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.throttledPending = false
                self.lastThrottledRead = ProcessInfo.processInfo.systemUptime
                guard self.running else { return }
                self.publishIfChanged(self.read())
            }
        }
    }

    private func publishIfChanged(_ ctx: ScreenContext) {
        guard ctx != current else { return }
        current = ctx
        onChange?(ctx)
    }

    // MARK: Reading

    private func read() -> ScreenContext {
        var ctx = ScreenContext()
        guard let app = NSWorkspace.shared.frontmostApplication else { return ctx }
        ctx.appName = app.localizedName ?? ""
        ctx.bundleID = app.bundleIdentifier ?? ""
        ctx.pid = app.processIdentifier
        if app.processIdentifier != observedPid { attach(to: app) }

        if let appEl = observedApp, AXIsProcessTrusted() {
            if let win: AXUIElement = ax(appEl, "AXFocusedWindow") {
                ctx.windowTitle = ax(win, "AXTitle")
                ctx.isFullscreen = ax(win, "AXFullScreen") ?? false
                if let pos: CGPoint = axValue(win, "AXPosition", .cgPoint),
                   let size: CGSize = axValue(win, "AXSize", .cgSize) {
                    ctx.windowFrame = CGRect(origin: pos, size: size)
                }
            }
            if let el: AXUIElement = ax(appEl, "AXFocusedUIElement") {
                let role: String? = ax(el, "AXRole")
                let subrole: String? = ax(el, "AXSubrole")
                ctx.focusedRole = role
                let secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
                if !secure {
                    if ErrorRadar.wantsTail(ctx.bundleID) {
                        ctx.focusedValue = tail(el, maxChars: 3000)
                    } else {
                        ctx.focusedValue = ScreenContext.truncate(ax(el, "AXValue"), 2000)
                    }
                    ctx.selectedText = ScreenContext.truncate(ax(el, "AXSelectedText"), 1000)
                }
            }
        }

        if Browsers.supportsURLLookup(ctx.bundleID) {
            applyBrowserInfo(&ctx)
        }
        return ctx
    }

    /// URL + incognito come from AppleScript (one-time Automation prompt per browser).
    /// While a lookup is in flight the context is marked pending so the privacy filter blocks capture.
    private func applyBrowserInfo(_ ctx: inout ScreenContext) {
        let key = "\(ctx.bundleID)|\(ctx.windowTitle ?? "")"
        if key == browserCacheKey {
            ctx.url = browserCache.url
            ctx.browserPrivateMode = browserCache.privateMode
            return
        }
        ctx.browserLookupPending = true
        guard browserLookupKey != key else { return }
        browserLookupKey = key
        let bundleID = ctx.bundleID, pid = ctx.pid, title = ctx.windowTitle
        Task { [weak self] in
            let result = await BrowserInfo.lookup(bundleID: bundleID, pid: pid, axWindowTitle: title)
            guard let self else { return }
            self.browserLookupKey = nil
            // Failed lookups (denied Automation, no window) fall back to title-only privacy checks.
            self.browserCacheKey = key
            self.browserCache = (result?.url, result?.privateMode ?? false)
            if self.running { self.publishIfChanged(self.read()) }
        }
    }

    // MARK: AX helpers

    /// Last `maxChars` of a (possibly huge) text element without copying the whole scrollback.
    private func tail(_ el: AXUIElement, maxChars: Int) -> String? {
        guard let n: Int = ax(el, "AXNumberOfCharacters"), n > 0 else {
            return (ax(el, "AXValue") as String?).map { String($0.suffix(maxChars)) }
        }
        var range = CFRange(location: max(0, n - maxChars), length: min(n, maxChars))
        guard let rv = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, "AXStringForRange" as CFString, rv, &out) == .success
        else { return nil }
        return out as? String
    }

    private func ax<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! T)
        }
        return value as? T
    }

    private func axValue<T>(_ el: AXUIElement, _ attr: String, _ type: AXValueType) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axv = value as! AXValue
        switch type {
        case .cgPoint:
            var p = CGPoint.zero
            return AXValueGetValue(axv, .cgPoint, &p) ? p as? T : nil
        case .cgSize:
            var s = CGSize.zero
            return AXValueGetValue(axv, .cgSize, &s) ? s as? T : nil
        default:
            return nil
        }
    }
}

/// Asks the browser for the active tab URL (and Chromium incognito mode) with Apple Events sent to the
/// frontmost *process* (`NSAppleEventDescriptor(processIdentifier:)`). With several instances of the same
/// browser running (e.g. an automation Chrome with --remote-debugging-port next to the user's own),
/// `tell application id …` — and even JXA's `Application(pid)` — talk to an arbitrary instance and return
/// another window's URL. In-process, so no osascript launch either (~30–100 ms).
enum BrowserInfo {
    struct Result: Sendable, Equatable { let url: String?; let privateMode: Bool }

    static func lookup(bundleID: String, pid: pid_t, axWindowTitle: String?, timeout: TimeInterval = 1.5) async -> Result? {
        guard pid > 0 else { return nil }
        let codes: (tab: String, url: String, mode: String?)
        if Browsers.safari.contains(bundleID) { codes = ("cTab", "pURL", nil) }
        else if Browsers.chromium.contains(bundleID) { codes = ("acTa", "URL ", "mode") }
        else { return nil }
        let raw = await withCheckedContinuation { (cont: CheckedContinuation<(String?, String?, String?), Never>) in
            DispatchQueue.global(qos: .utility).async {
                let window = AE.spec(want: "cwin", from: .null(), form: "indx", seld: NSAppleEventDescriptor(int32: 1))
                let url = AE.get(pid, AE.prop(codes.url, of: AE.prop(codes.tab, of: window)), timeout: timeout)
                let name = AE.get(pid, AE.prop("pnam", of: window), timeout: timeout)
                let mode = codes.mode.flatMap { AE.get(pid, AE.prop($0, of: window), timeout: timeout) }
                cont.resume(returning: (url, mode, name))
            }
        }
        return parse(url: raw.0, mode: raw.1, windowName: raw.2, axWindowTitle: axWindowTitle)
    }

    /// The window name must match the AX title of the window we're describing; otherwise the answer is about
    /// some other window and is dropped (privacy then falls back to title-only checks).
    static func parse(url: String?, mode: String?, windowName: String?, axWindowTitle: String?) -> Result? {
        guard consistent(axTitle: axWindowTitle ?? "", windowName: windowName ?? "") else { return nil }
        let u = url.flatMap { $0.isEmpty || $0 == "missing value" ? nil : $0 }
        return Result(url: u, privateMode: mode?.lowercased().contains("incognito") ?? false)
    }

    /// Chromium AX titles look like "<tab title> - 内存用量高 - 1.0 GB - Google Chrome - <profile>";
    /// the scripting window name is the tab title.
    static func consistent(axTitle: String, windowName: String) -> Bool {
        let a = axTitle.trimmingCharacters(in: .whitespaces), n = windowName.trimmingCharacters(in: .whitespaces)
        if a.isEmpty || n.isEmpty { return true }
        return a == n || a.hasPrefix(n) || n.hasPrefix(a)
    }
}

/// Minimal Apple Event "get" with a hand-built object specifier, targeted at one process.
enum AE {
    static func code(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    static func spec(want: String, from: NSAppleEventDescriptor, form: String, seld: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let d = NSAppleEventDescriptor.record().coerce(toDescriptorType: DescType(typeObjectSpecifier))!
        d.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: AEKeyword(keyAEDesiredClass))
        d.setDescriptor(from, forKeyword: AEKeyword(keyAEContainer))
        d.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: AEKeyword(keyAEKeyForm))
        d.setDescriptor(seld, forKeyword: AEKeyword(keyAEKeyData))
        return d
    }

    static func prop(_ p: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        spec(want: "prop", from: container, form: "prop", seld: NSAppleEventDescriptor(typeCode: code(p)))
    }

    /// Blocking; call off the main thread. nil on any error (no permission, no window, timeout).
    static func get(_ pid: pid_t, _ object: NSAppleEventDescriptor, timeout: TimeInterval) -> String? {
        let ev = NSAppleEventDescriptor.appleEvent(
            withEventClass: code("core"), eventID: code("getd"),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        ev.setParam(object, forKeyword: AEKeyword(keyDirectObject))
        guard let reply = try? ev.sendEvent(options: [.waitForReply], timeout: timeout),
              reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)) == nil else { return nil }
        return reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue
    }
}
