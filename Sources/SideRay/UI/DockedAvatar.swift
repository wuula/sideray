import AppKit
import SwiftUI

/// Her figure parked at the edge of the screen, so you can feel she's there without her saying anything.
/// What keeps it from being Clippy: it never moves or talks on its own — idle it's a still picture (no timer,
/// no CPU), it only animates while she's actually listening / thinking / speaking, and it stays out of
/// full-screen spaces. Click → chat window; drag → move (position remembered); right-click → menu.
/// A blue dot means something is waiting in the chat thread (not red: her body is coral); eyes closed means
/// observation is paused.
@MainActor
final class DockedAvatarPanel {
    @MainActor final class DockState: ObservableObject {
        @Published var unread = 0
        @Published var hovering = false
    }

    private let panel: NSPanel
    private let host: DockHostView
    private let dock = DockState()
    private let avatar: AvatarModel
    var onClick: () -> Void = {}
    var makeMenu: () -> NSMenu = { NSMenu() }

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
        host.onHover = { [weak self] in self?.dock.hovering = $0 }
        host.onMenu = { [weak self] in self?.makeMenu() ?? NSMenu() }
        host.onDragEnd = { [weak self] in self?.settle() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
        updateTooltip()
    }

    var isVisible: Bool { panel.isVisible }

    func setVisible(_ on: Bool) {
        if on {
            guard !panel.isVisible else { return }
            layout()
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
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
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        return NSPoint(x: v.maxX - side - Self.margin, y: v.minY + v.height * 0.22)
    }

    /// Keep her fully on a screen (after a drag, a resolution change, or a monitor being unplugged) and
    /// remember where she is.
    private func settle() {
        var f = panel.frame
        let center = NSPoint(x: f.midX, y: f.midY)
        let screen = NSScreen.screens.first { NSMouseInRect(center, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        f.origin.x = min(max(f.origin.x, v.minX + 2), v.maxX - f.width - 2)
        f.origin.y = min(max(f.origin.y, v.minY + 2), v.maxY - f.height - 2)
        if f != panel.frame { panel.setFrame(f, display: true) }
        UserDefaults.standard.set(NSStringFromPoint(f.origin), forKey: Self.originKey)
    }

    func refreshTooltip() { updateTooltip() }

    private func updateTooltip() {
        let lead = dock.unread > 0
            ? L10n.s("SideRay 给你留了 \(dock.unread) 条", "SideRay left you \(dock.unread) \(dock.unread == 1 ? "item" : "items")")
            : "SideRay"
        host.toolTip = "\(lead)\n" + L10n.s("点一下聊天，拖动换位置，右键更多", "Click to chat, drag to move, right-click for menu")
    }
}

private struct DockedAvatarView: View {
    @ObservedObject var avatar: AvatarModel
    @ObservedObject var dock: DockedAvatarPanel.DockState

    var body: some View {
        let size = DockedAvatarPanel.avatarSize(custom: avatar.skin != nil)
        ZStack(alignment: .topTrailing) {
            RayAvatar(model: avatar, size: size, playIdle: dock.hovering)
                .opacity(dock.hovering || avatar.mood != .idle ? 1 : 0.88)
                .scaleEffect(dock.hovering ? 1.07 : 1)
                .animation(.easeOut(duration: 0.15), value: dock.hovering)
            if dock.unread > 0 {
                Circle().fill(Color(red: 0.20, green: 0.55, blue: 1.0))
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    .padding(4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Takes every mouse event itself (the SwiftUI content is just a picture) so a click and a drag can be told apart.
private final class DockHostView: NSView {
    var onClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    var onMenu: () -> NSMenu = { NSMenu() }
    var onDragEnd: () -> Void = {}
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var dragging = false

    init<V: View>(root: V) {
        super.init(frame: .zero)
        let hosting = NSHostingView(rootView: root)
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        subviews.forEach { $0.frame = bounds }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { showMenu(event); return }
        dragStart = (NSEvent.mouseLocation, window?.frame.origin ?? .zero)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let window else { return }
        let p = NSEvent.mouseLocation
        let dx = p.x - start.mouse.x, dy = p.y - start.mouse.y
        if !dragging && hypot(dx, dy) < 3 { return }
        dragging = true
        window.setFrameOrigin(NSPoint(x: start.origin.x + dx, y: start.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; dragging = false }
        guard dragStart != nil else { return }
        if dragging { onDragEnd() } else { onClick() }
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
