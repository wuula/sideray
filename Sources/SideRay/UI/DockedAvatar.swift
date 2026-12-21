import AppKit
import SwiftUI

/// Her figure parked at the edge of the screen, so you can feel she's there without her saying anything.
/// What keeps it from being Clippy: it never moves from its spot or talks on its own — idle it's a still picture
/// apart from a small gesture in place every several seconds (a blink, one loop of a custom idle animation;
/// `AvatarFidget`, one-shot timers, none for a still custom picture,
/// skipped when hidden / covered / paused), it only really animates while she's listening / thinking / speaking, and it stays out of
/// full-screen spaces. Click → chat window; drag → move (position remembered); right-click → menu (incl. switching
/// looks); drop pictures / a folder on her → a new look.
/// She does react to your pointer — and only to it: her eyes follow it while it's on her, she squishes when
/// pressed, dangles and looks startled while dragged, lands with a squash, and rubbing the pointer back and
/// forth over her is petting (a smile and a heart). Each reaction ends and she goes still again.
/// A blue dot means something is waiting in the chat thread (not red: her body is coral); eyes closed means
/// observation is paused.
@MainActor
final class DockedAvatarPanel {
    @MainActor final class DockState: ObservableObject {
        @Published var unread = 0
        @Published var hovering = false
        /// Pointer position over her, -1…1 (y down), quantized so tiny moves don't redraw.
        @Published var gaze: CGSize = .zero
        /// Mouse held down on her, or just landed after a drag: squashed.
        @Published var squashed = false
        @Published var dragging = false
        /// Swing while dragged (degrees; she hangs from the pointer and lags behind it).
        @Published var tilt: Double = 0
        /// Petted: smile + a heart.
        @Published var petted = false
        /// The occasional idle gesture in progress (blink, breath, …).
        @Published var fidget: AvatarFidget?
    }

    private let panel: NSPanel
    private let host: DockHostView
    private let dock = DockState()
    private let avatar: AvatarModel
    var onClick: () -> Void = {}
    var makeMenu: () -> NSMenu = { NSMenu() }
    /// She moved (dragged, or put back on screen) — what she's saying should follow her.
    var onMove: () -> Void = {}
    /// Pictures / a folder dropped on her (→ a new look).
    var onDropFiles: ([URL]) -> Void = { _ in }

    private static let originKey = "SideRayDockOrigin"
    private static let margin: CGFloat = 12
    /// Window title so self-test screenshots can tell it apart from the caption / chat window.
    static let windowTitle = "SideRayDock"

    init(avatar: AvatarModel) {
        self.avatar = avatar
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.title = Self.windowTitle
        panel.level = .floating
        // No .fullScreenAuxiliary: she stays out of full-screen videos, games and presentations.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        host = DockHostView(root: DockedAvatarView(avatar: avatar, dock: dock))
        panel.contentView = host
        host.onClick = { [weak self] in self?.onClick() }
        host.onHover = { [weak self] on in
            guard let self else { return }
            dock.hovering = on
            if !on { dock.gaze = .zero; dock.squashed = false }
        }
        host.onMenu = { [weak self] in self?.makeMenu() ?? NSMenu() }
        host.onPress = { [weak self] down in self?.dock.squashed = down }
        host.onGaze = { [weak self] g in if self?.dock.gaze != g { self?.dock.gaze = g } }
        host.onPet = { [weak self] in self?.pet() }
        host.onDropHover = { [weak self] on in
            guard let self else { return }
            dock.hovering = on
            dock.squashed = false
        }
        host.onDropFiles = { [weak self] urls in self?.onDropFiles(urls) }
        host.onDragStart = { [weak self] in
            self?.dock.squashed = false
            self?.dock.dragging = true
        }
        host.onDragEnd = { [weak self] in
            guard let self else { return }
            dock.dragging = false
            dock.tilt = 0
            land()
            settle()
        }
        host.onDragMove = { [weak self] dx in
            guard let self else { return }
            swing(dx)
            onMove()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
        updateTooltip()
    }

    var isVisible: Bool { panel.isVisible }

    /// Where she is, when she's actually on the current space (not in full-screen spaces, not hidden): captions
    /// then come out of her as a speech bubble.
    var anchor: DockAnchor? {
        guard panel.isVisible, panel.isOnActiveSpace else { return nil }
        let f = panel.frame
        let screen = NSScreen.screens.first { NSMouseInRect(NSPoint(x: f.midX, y: f.midY), $0.frame, false) } ?? NSScreen.main
        guard let screen else { return nil }
        return DockAnchor(figure: f, area: screen.visibleFrame)
    }

    func setVisible(_ on: Bool) {
        if on {
            guard !panel.isVisible else { return }
            layout()
            panel.orderFrontRegardless()
            scheduleFidget()
        } else {
            panel.orderOut(nil)
            stopFidgets()
        }
    }

    func setUnread(_ n: Int) {
        if dock.unread != n { dock.unread = n }
        updateTooltip()
    }

    /// Size depends on the look (a custom picture gets more room than the built-in character). Call after changing the skin.
    func layout() {
        let side = Self.side(custom: avatar.skin != nil)
        let saved = UserDefaults.standard.string(forKey: Self.originKey).map(NSPointFromString)
        let origin = saved ?? defaultOrigin(side: side)
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: side, height: side)), display: true)
        host.frame = NSRect(x: 0, y: 0, width: side, height: side)
        settle()
    }

    static func avatarSize(custom: Bool) -> CGFloat { custom ? 60 : 36 }
    private static func side(custom: Bool) -> CGFloat { (avatarSize(custom: custom) * 1.3 + 14).rounded() }

    /// README demo only: put her at the default spot on `screen` without remembering it.
    func placeForDemo(on screen: NSScreen) {
        let side = Self.side(custom: avatar.skin != nil)
        let v = screen.visibleFrame
        panel.setFrame(NSRect(x: v.maxX - side - Self.margin, y: v.minY + v.height * 0.22, width: side, height: side),
                       display: true)
        host.frame = NSRect(x: 0, y: 0, width: side, height: side)
        panel.orderFrontRegardless()
    }

    private func defaultOrigin(side: CGFloat) -> NSPoint {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return NSPoint(x: 100, y: 100) }
        let v = screen.visibleFrame
        return NSPoint(x: v.maxX - side - Self.margin, y: v.minY + v.height * 0.22)
    }

    /// Keep her fully on a screen (after a drag, a resolution change, or a monitor being unplugged) and
    /// remember where she is.
    private func settle() {
        var f = panel.frame
        let center = NSPoint(x: f.midX, y: f.midY)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let v = screen.visibleFrame
        f.origin.x = min(max(f.origin.x, v.minX + 2), v.maxX - f.width - 2)
        f.origin.y = min(max(f.origin.y, v.minY + 2), v.maxY - f.height - 2)
        if f != panel.frame { panel.setFrame(f, display: true) }
        UserDefaults.standard.set(NSStringFromPoint(f.origin), forKey: Self.originKey)
        onMove()
    }

    func refreshTooltip() { updateTooltip() }

    // MARK: Reactions (each is triggered by the pointer and clears itself with a one-shot timer, no polling)

    private var unpet: DispatchWorkItem?
    private var unswing: DispatchWorkItem?

    private func pet() {
        dock.petted = true
        unpet?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.dock.petted = false }
        unpet = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
    }

    private func land() {
        dock.squashed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in self?.dock.squashed = false }
    }

    /// Moving right → she swings left behind the pointer (and vice versa); settles when the pointer stops.
    private func swing(_ dx: CGFloat) {
        let target = Double(min(max(dx * 1.6, -16), 16))
        dock.tilt = (dock.tilt * 0.6 + target * 0.4).rounded()
        unswing?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.dock.tilt = 0 }
        unswing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    // MARK: Idle gestures (one-shot timers: one wake-up every 4–10 s, a second or so of animation, then still)

    private var fidgetTimer: DispatchWorkItem?

    /// `ui.avatarIdleMotion`: off = no gestures, no timer at all.
    var idleMotion = true {
        didSet {
            guard idleMotion != oldValue else { return }
            if idleMotion { if panel.isVisible { scheduleFidget() } } else { stopFidgets() }
        }
    }

    private func stopFidgets() {
        fidgetTimer?.cancel(); fidgetTimer = nil
        dock.fidget = nil
    }

    /// The look changed: a still custom picture has no gestures (so no timer); others start / keep theirs.
    func refreshIdleMotion() {
        stopFidgets()
        if panel.isVisible { scheduleFidget() }
    }

    private var hasGestures: Bool {
        !AvatarFidget.kinds(builtIn: avatar.skin == nil, idleAnimation: avatar.skin?.animations["idle"]?.duration).isEmpty
    }

    private func scheduleFidget(after extra: Double = 0) {
        fidgetTimer?.cancel()
        guard idleMotion, hasGestures else { return }
        let w = DispatchWorkItem { [weak self] in self?.fidget() }
        fidgetTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + extra + .random(in: AvatarFidget.gap), execute: w)
    }

    private func fidget() {
        guard panel.isVisible, idleMotion else { return }
        // Only when someone could see it and nothing else is going on: not while she's talking, paused, or
        // under the pointer (those have their own motion), not on another space, not with the screen covered.
        guard panel.isOnActiveSpace, panel.occlusionState.contains(.visible), avatar.mood == .idle, !avatar.sleeping,
              !dock.hovering, !dock.dragging, !dock.petted else {
            Log.app.debug("fidget skipped (space \(self.panel.isOnActiveSpace), visible \(self.panel.occlusionState.contains(.visible)), mood idle \(self.avatar.mood == .idle), asleep \(self.avatar.sleeping))")
            scheduleFidget(); return
        }
        guard let f = AvatarFidget.random(builtIn: avatar.skin == nil, idleAnimation: avatar.skin?.animations["idle"]?.duration,
                                          at: Date().timeIntervalSinceReferenceDate) else { return }
        dock.fidget = f
        Log.app.debug("fidget \(f.kind.rawValue, privacy: .public)")
        DispatchQueue.main.asyncAfter(deadline: .now() + f.duration + 0.05) { [weak self] in
            if self?.dock.fidget == f { self?.dock.fidget = nil }
        }
        scheduleFidget(after: f.duration)
    }

    /// Self-test only (SIDERAY_SELFTEST_AVATAR): hold a reaction so it can be screenshotted.
    func holdForSelfTest(_ name: String) {
        if let kind = AvatarFidget.Kind(rawValue: name) {
            // Freeze mid-gesture: a very long gesture started half-way back.
            fidgetTimer?.cancel()
            dock.fidget = AvatarFidget(kind: kind, start: Date().timeIntervalSinceReferenceDate - 500, duration: 1000)
            return
        }
        switch name {
        case "petted": dock.hovering = true; dock.petted = true
        case "dragging": dock.dragging = true; dock.tilt = 12
        case "hover": dock.hovering = true; dock.gaze = CGSize(width: -1, height: 0.6)
        case "pressed": dock.hovering = true; dock.squashed = true
        default: break
        }
    }

    private func updateTooltip() {
        let lead = dock.unread > 0
            ? L10n.s("SideRay 给你留了 \(dock.unread) 条", "SideRay left you \(dock.unread) \(dock.unread == 1 ? "item" : "items")")
            : "SideRay"
        host.toolTip = "\(lead)\n" + L10n.s("点一下聊天，拖动换位置，右键更多\n鼠标在她身上来回蹭蹭 = 摸摸头", "Click to chat, drag to move, right-click for menu\nRub the pointer back and forth over her to pet her")
    }
}

private struct DockedAvatarView: View {
    @ObservedObject var avatar: AvatarModel
    @ObservedObject var dock: DockedAvatarPanel.DockState

    var body: some View {
        let size = DockedAvatarPanel.avatarSize(custom: avatar.skin != nil)
        let pose = AvatarPose(gaze: dock.gaze, happy: dock.petted, surprised: dock.dragging,
                              peek: dock.hovering && avatar.sleeping, fidget: dock.fidget)
        let squash = DockedAvatarPanel.squash(pressed: dock.squashed, dragging: dock.dragging, hovering: dock.hovering)
        ZStack(alignment: .topTrailing) {
            ZStack(alignment: .top) {
                RayAvatar(model: avatar, size: size, playIdle: dock.hovering, pose: pose)
                    .animation(.easeOut(duration: 0.12), value: dock.gaze)
                if dock.petted {
                    Image(systemName: "heart.fill")
                        .font(.system(size: size * 0.32, weight: .bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.55))
                        .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                        .offset(x: size * 0.42, y: -size * 0.02)
                        .transition(.asymmetric(insertion: .scale(scale: 0.2).combined(with: .opacity),
                                                removal: .offset(y: -size * 0.3).combined(with: .opacity)))
                }
            }
            .opacity(dock.hovering || dock.dragging || avatar.mood != .idle ? 1 : 0.88)
            .scaleEffect(x: squash.width, y: squash.height, anchor: .bottom)
            .rotationEffect(.degrees(dock.tilt), anchor: .top)
            .animation(.spring(response: 0.3, dampingFraction: 0.45), value: squash)
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: dock.tilt)
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: dock.petted)
            if avatar.mood == .thinking {
                // Working on an answer: a little "…" bubble so a slow reply doesn't look like no reaction.
                ThinkingBubble(size: size)
                    .transition(.scale(scale: 0.3, anchor: .bottomLeading).combined(with: .opacity))
            } else if dock.unread > 0 {
                Circle().fill(Color(red: 0.20, green: 0.55, blue: 1.0))
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    .padding(4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: avatar.mood == .thinking)
    }
}

/// Three dots rippling in a small white bubble at her shoulder while she's thinking. Only exists in that mood,
/// so its timeline never runs while she's idle.
struct ThinkingBubble: View {
    var size: CGFloat

    var body: some View {
        let dot = max(3.5, size * 0.1)
        TimelineView(.animation(minimumInterval: 1 / 24)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: dot * 0.6) {
                ForEach(0..<3, id: \.self) { i in
                    let w = Self.wave(t: t, index: i)
                    Circle().fill(RayAvatar.ink.opacity(0.35 + 0.6 * w))
                        .frame(width: dot, height: dot)
                        .offset(y: -dot * 0.45 * w)
                }
            }
            .padding(.horizontal, dot * 0.9)
            .padding(.vertical, dot * 0.75)
            .background(Capsule().fill(.white))
            .overlay(alignment: .bottomLeading) {
                Circle().fill(.white).frame(width: dot * 0.9, height: dot * 0.9).offset(x: -dot * 0.2, y: dot * 0.7)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.22), radius: 1.5, y: 0.5)
        }
        .padding(.top, 2)
        .padding(.trailing, 1)
        .accessibilityLabel(L10n.s("正在想", "Thinking"))
    }

    /// 0…1 lift of dot `index` at time `t`: one ripple left to right every 1.2 s. Pure; tested.
    nonisolated static func wave(t: Double, index: Int) -> Double {
        let phase = (t / 1.2 - Double(index) * 0.18).truncatingRemainder(dividingBy: 1)
        let p = phase < 0 ? phase + 1 : phase
        return p < 0.4 ? sin(p / 0.4 * .pi) : 0
    }
}

extension DockedAvatarPanel {
    /// Horizontal / vertical scale of the figure for the pointer state (pure; tested). Pressed or landing →
    /// squashed flat; dragged → stretched (hanging); hovered → perks up a little.
    nonisolated static func squash(pressed: Bool, dragging: Bool, hovering: Bool) -> CGSize {
        if pressed { return CGSize(width: 1.12, height: 0.86) }
        if dragging { return CGSize(width: 0.95, height: 1.07) }
        return hovering ? CGSize(width: 1.06, height: 1.06) : CGSize(width: 1, height: 1)
    }
}

/// Tells petting (rubbing the pointer back and forth over her) from just passing over: a few quick direction
/// changes in a row, each a real stroke rather than jitter. Pure; tested.
struct PetDetector {
    static let minStroke: CGFloat = 5
    static let strokesNeeded = 3
    static let window: TimeInterval = 1.2

    private var anchorX: CGFloat?
    private var direction = 0
    private var turns: [TimeInterval] = []

    /// Feed the pointer's x; returns true when this move completes a petting gesture.
    mutating func move(x: CGFloat, at t: TimeInterval) -> Bool {
        guard let a = anchorX else { anchorX = x; return false }
        let dx = x - a
        if direction == 0 {
            if abs(dx) >= Self.minStroke { direction = dx > 0 ? 1 : -1; anchorX = x }
            return false
        }
        if (dx > 0) == (direction > 0) {
            anchorX = x                                     // still going the same way: follow the tip
            return false
        }
        guard abs(dx) >= Self.minStroke else { return false }
        direction = -direction
        anchorX = x
        turns = turns.filter { t - $0 < Self.window } + [t]
        if turns.count >= Self.strokesNeeded { turns = []; return true }
        return false
    }

    mutating func reset() { self = PetDetector() }
}

/// Takes every mouse event itself (the SwiftUI content is just a picture) so a click and a drag can be told apart.
private final class DockHostView: NSView {
    var onClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    var onMenu: () -> NSMenu = { NSMenu() }
    var onDragStart: () -> Void = {}
    var onDragEnd: () -> Void = {}
    /// Horizontal pointer movement since the last drag event.
    var onDragMove: (CGFloat) -> Void = { _ in }
    var onPress: (Bool) -> Void = { _ in }
    var onGaze: (CGSize) -> Void = { _ in }
    var onPet: () -> Void = {}
    /// Files are being dragged over her (she perks up) / were dropped.
    var onDropHover: (Bool) -> Void = { _ in }
    var onDropFiles: ([URL]) -> Void = { _ in }
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var lastDragX: CGFloat = 0
    private var dragging = false
    private var petting = PetDetector()

    init<V: View>(root: V) {
        super.init(frame: .zero)
        let hosting = NSHostingView(rootView: root)
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Dropping pictures on her

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(AvatarLibrary.isUsable)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !droppedURLs(sender).isEmpty else { return [] }
        onDropHover(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onDropHover(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDropHover(false)
        let urls = droppedURLs(sender)
        guard !urls.isEmpty else { return false }
        onDropFiles(urls)
        return true
    }

    override func layout() {
        super.layout()
        subviews.forEach { $0.frame = bounds }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways,
                                                              .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { petting.reset(); onHover(true) }
    override func mouseExited(with event: NSEvent) { petting.reset(); onHover(false) }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0, bounds.height > 0 else { return }
        // -1…1 from her centre, y flipped to SwiftUI's downwards; quantized to tenths.
        func q(_ v: CGFloat) -> CGFloat { (min(max(v, -1), 1) * 10).rounded() / 10 }
        onGaze(CGSize(width: q((p.x - bounds.midX) / (bounds.width / 2)),
                      height: q((bounds.midY - p.y) / (bounds.height / 2))))
        if petting.move(x: p.x, at: event.timestamp) { onPet() }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { showMenu(event); return }
        dragStart = (NSEvent.mouseLocation, window?.frame.origin ?? .zero)
        lastDragX = NSEvent.mouseLocation.x
        dragging = false
        onPress(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let window else { return }
        let p = NSEvent.mouseLocation
        let dx = p.x - start.mouse.x, dy = p.y - start.mouse.y
        if !dragging && hypot(dx, dy) < 3 { return }
        if !dragging { dragging = true; onDragStart() }
        window.setFrameOrigin(NSPoint(x: start.origin.x + dx, y: start.origin.y + dy))
        onDragMove(p.x - lastDragX)
        lastDragX = p.x
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; dragging = false }
        guard dragStart != nil else { return }
        if dragging { onDragEnd() } else { onPress(false); onClick() }
    }

    override func rightMouseDown(with event: NSEvent) { showMenu(event) }

    private func showMenu(_ event: NSEvent) {
        NSMenu.popUpContextMenu(onMenu(), with: event, for: self)
    }
}

/// A menu item that runs a closure (keeps the context menu's actions next to where they're built).
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
