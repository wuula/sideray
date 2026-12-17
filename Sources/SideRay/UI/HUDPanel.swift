import AppKit
import SwiftUI

/// Where HUD elements live: horizontally centered on the screen under the mouse, just below the
/// notch / menu bar.
@MainActor
enum HUDGeometry {
    /// README demo: pin her panels to one screen instead of following the pointer.
    static var pinnedScreen: NSScreen?

    static func screen() -> NSScreen {
        if let s = pinnedScreen { return s }
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Top edge (AppKit coordinates) for a HUD on `screen`.
    static func top(of screen: NSScreen) -> CGFloat {
        let inset = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : NSStatusBar.system.thickness
        return screen.frame.maxY - inset - 6
    }

    static func makeBackground(radius: CGFloat) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = radius
        v.layer?.masksToBounds = true
        return v
    }
}

/// `caption` mode: one line (two when needed), click-through, fades out after a linger. Used for voice replies,
/// proactive remarks (P3) and short status flashes.
@MainActor
final class CaptionPanel {
    private let panel: NSPanel
    private let background = HUDGeometry.makeBackground(radius: 17)
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private let maxWidth: CGFloat = 680
    private let height: CGFloat = 34
    private let lineHeight: CGFloat = 18

    private(set) var isVisible = false
    /// Her face on the left of the line (nil = text only).
    private let face: NSView?
    private static let faceWidth: CGFloat = 26
    var onHide: () -> Void = {}

    init(avatar: AvatarModel? = nil) {
        face = avatar.map { NSHostingView(rootView: RayAvatar(model: $0, size: 18)) }
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 2
        label.cell?.usesSingleLineMode = false
        label.cell?.wraps = true
        background.addSubview(label)
        if let face { background.addSubview(face) }
        panel.contentView = background
    }

    func show(_ text: String) {
        hideWork?.cancel()
        let oneLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let lead: CGFloat = face == nil ? 16 : 10 + Self.faceWidth
        let fullLabel = maxWidth - 16 - lead
        label.stringValue = oneLine
        let textWidth = ceil(label.attributedStringValue.size().width)
        let twoLines = textWidth + 8 > fullLabel
        if twoLines { label.stringValue = Self.tail(oneLine, fittingLines: 2, lineHeight: lineHeight, in: label, width: fullLabel) }
        let width = twoLines ? maxWidth : max(120, textWidth + 24 + lead)   // +8: the text field's own inset
        let h = twoLines ? height + lineHeight : height
        let textH = twoLines ? 2 * lineHeight : lineHeight
        let screen = HUDGeometry.screen()
        let frame = NSRect(x: screen.frame.midX - width / 2, y: HUDGeometry.top(of: screen) - h, width: width, height: h)
        panel.setFrame(frame, display: true)
        background.frame = NSRect(origin: .zero, size: frame.size)
        label.frame = NSRect(x: lead, y: (h - textH) / 2, width: width - 16 - lead, height: textH)
        face?.frame = NSRect(x: 8, y: (h - Self.faceWidth) / 2, width: Self.faceWidth, height: Self.faceWidth)
        if !isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
            isVisible = true
        } else {
            panel.alphaValue = 1
        }
    }

    /// The whole text if it fits in `lines` lines, else "…" + the longest ending that does (streaming text
    /// keeps its newest words visible).
    static func tail(_ text: String, fittingLines lines: Int, lineHeight: CGFloat, in label: NSTextField, width: CGFloat) -> String {
        func fits(_ s: String) -> Bool {
            label.stringValue = s
            let size = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)) ?? .zero
            return size.height <= CGFloat(lines) * lineHeight + 4
        }
        if fits(text) { return text }
        let chars = Array(text)
        var lo = 1, hi = chars.count               // smallest number of dropped characters that fits
        while lo < hi {
            let mid = (lo + hi) / 2
            if fits("…" + String(chars[mid...])) { hi = mid } else { lo = mid + 1 }
        }
        return "…" + String(chars[lo...]).trimmingCharacters(in: .whitespaces)
    }

    func scheduleHide(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide(animated: Bool = true) {
        hideWork?.cancel()
        guard isVisible else { return }
        isVisible = false
        onHide()
        guard animated else { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    func flash(_ text: String, duration: TimeInterval = 1.3) {
        show(text)
        scheduleHide(after: duration)
    }
}
