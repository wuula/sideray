import AppKit
import SwiftUI

/// Where HUD elements live: horizontally centered on the screen under the mouse, just below the
/// notch / menu bar.
@MainActor
enum HUDGeometry {
    /// README demo: pin her panels to one screen instead of following the pointer.
    static var pinnedScreen: NSScreen?

    static func screen() -> NSScreen? {
        if let s = pinnedScreen { return s }
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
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

/// Where her docked figure is, so what she says comes out of her instead of the top of the screen.
struct DockAnchor: Equatable {
    /// The docked figure's window (it has some padding around the picture).
    var figure: NSRect
    /// Visible frame of the screen she's on.
    var area: NSRect
}

/// Speech-bubble placement next to the docked figure (pure geometry, unit-tested).
enum BubbleGeometry {
    /// Length of the little tail pointing at her.
    static let tail: CGFloat = 8
    static let gap: CGFloat = -5   // the figure window has ~12pt padding around her

    struct Placement: Equatable {
        /// Whole window frame (body + tail).
        var frame: NSRect
        /// True when the bubble sits to her right, so the tail is on its left edge.
        var tailOnLeft: Bool
        /// Tail tip height inside the window (from the bottom).
        var tailY: CGFloat
        /// The bubble body in screen coordinates (without the tail).
        var body: NSRect {
            NSRect(x: tailOnLeft ? frame.minX + BubbleGeometry.tail : frame.minX, y: frame.minY,
                   width: frame.width - BubbleGeometry.tail, height: frame.height)
        }
    }

    /// Bubble of `body` size beside the figure: on the side with more room (her right when she's on the left half
    /// of the screen), vertically centred on her, kept on screen; the tail keeps pointing at her middle.
    static func place(body: NSSize, anchor a: DockAnchor, radius: CGFloat) -> Placement {
        let h = body.height
        var y = a.figure.midY - h / 2
        y = min(max(y, a.area.minY + 4), a.area.maxY - h - 4)
        return finish(width: body.width, y: y, height: h, anchor: a, radius: radius)
    }

    /// A bubble whose first row (the input field) sits level with her and whose extra content (the reply
    /// transcript) grows into the screen: upward when she's on the lower half, downward otherwise, never past
    /// the screen edge. Returns the body height that actually fits.
    struct Growing: Equatable {
        var placement: Placement
        var growsUp: Bool
        var extra: CGFloat
    }

    static func placeGrowing(width: CGFloat, row: CGFloat, extra wanted: CGFloat, spacing: CGFloat,
                             anchor a: DockAnchor, radius: CGFloat) -> Growing {
        let growsUp = a.figure.midY < a.area.midY
        var rowY = a.figure.midY - row / 2
        rowY = min(max(rowY, a.area.minY + 4), a.area.maxY - row - 4)
        let room = growsUp ? a.area.maxY - 4 - (rowY + row) - spacing : rowY - (a.area.minY + 4) - spacing
        let extra = wanted > 0 ? max(0, min(wanted, room)) : 0
        let h = row + (extra > 0 ? extra + spacing : 0)
        let y = growsUp ? rowY : rowY + row - h
        return Growing(placement: finish(width: width, y: y, height: h, anchor: a, radius: radius),
                       growsUp: growsUp, extra: extra)
    }

    private static func finish(width: CGFloat, y: CGFloat, height h: CGFloat, anchor a: DockAnchor, radius: CGFloat) -> Placement {
        let w = width + tail
        let roomRight = a.area.maxX - a.figure.maxX, roomLeft = a.figure.minX - a.area.minX
        let right = roomRight >= w + gap || roomRight >= roomLeft
        var x = right ? a.figure.maxX + gap : a.figure.minX - gap - w
        x = min(max(x, a.area.minX + 4), a.area.maxX - w - 4)
        let lo = min(radius, h / 2), hi = max(lo, h - min(radius, h / 2))
        let tailY = min(max(a.figure.midY - y, lo), hi)
        return Placement(frame: NSRect(x: x, y: y, width: w, height: h), tailOnLeft: right, tailY: tailY)
    }

    /// Something shown together with the bubble (the small-talk picture): under the bubble, flush with the edge
    /// nearest her; above it when there's no room below.
    static func stack(_ size: NSSize, under p: Placement, area: NSRect, spacing: CGFloat = 8) -> NSRect {
        let body = p.body
        var x = p.tailOnLeft ? body.minX : body.maxX - size.width
        x = min(max(x, area.minX + 4), area.maxX - size.width - 4)
        var y = body.minY - spacing - size.height
        if y < area.minY + 4 { y = body.maxY + spacing }
        y = min(max(y, area.minY + 4), area.maxY - size.height - 4)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    /// When the bubble would overlap `other` (the open input bubble beside her), move it just past `other`
    /// vertically — on whichever side fits — and drop the tail (it no longer comes out of her).
    static func avoiding(_ p: Placement, _ other: NSRect, area: NSRect, spacing: CGFloat = 8) -> (Placement, tail: Bool) {
        guard p.frame.intersects(other) else { return (p, true) }
        var f = p.frame
        let below = other.minY - spacing - f.height, above = other.maxY + spacing
        let belowFits = below >= area.minY + 4, aboveFits = above + f.height <= area.maxY - 4
        f.origin.y = belowFits && (!aboveFits || other.midY >= area.midY) ? below : (aboveFits ? above : below)
        return (Placement(frame: f, tailOnLeft: p.tailOnLeft, tailY: p.tailY), false)
    }

    /// Alpha mask for the bubble window: rounded body + tail (`tailY` nil = no tail, body still offset).
    static func mask(size: NSSize, radius: CGFloat, tailOnLeft: Bool, tailY: CGFloat?) -> NSImage {
        NSImage(size: size, flipped: false) { _ in
            let body = NSRect(x: tailOnLeft ? tail : 0, y: 0, width: size.width - tail, height: size.height)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius).fill()
            guard let tailY else { return true }
            let t = NSBezierPath()
            let base = tailOnLeft ? tail + 1 : size.width - tail - 1, tip = tailOnLeft ? 0 : size.width
            t.move(to: NSPoint(x: base, y: tailY + 7))
            t.line(to: NSPoint(x: tip, y: tailY))
            t.line(to: NSPoint(x: base, y: tailY - 7))
            t.close()
            t.fill()
            return true
        }
    }
}

/// `caption` mode: one line (two when needed), click-through, fades out after a linger. Used for voice replies,
/// proactive remarks (P3) and short status flashes. When her figure is docked on this space, the caption is a
/// speech bubble beside her instead of a strip under the menu bar.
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
    /// Her face on the left of the line (nil = text only). Hidden when the bubble comes out of the docked figure.
    private let face: NSView?
    private static let faceWidth: CGFloat = 26
    var onShow: () -> Void = {}
    var onHide: () -> Void = {}
    /// Where her docked figure is (nil = not on screen here → the strip under the menu bar).
    var anchor: () -> DockAnchor? = { nil }
    /// The input bubble's frame while it's open beside her (the caption bubble moves out of its way).
    var avoid: () -> NSRect? = { nil }
    /// Set while shown as a bubble beside her (for stacking the picture under it).
    private(set) var placement: (bubble: BubbleGeometry.Placement, area: NSRect)?
    private var text = ""
    private static let bubbleWidth: CGFloat = 420
    private static let bubbleLines = 3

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
        label.maximumNumberOfLines = 0
        label.cell?.usesSingleLineMode = false
        label.cell?.wraps = true
        background.addSubview(label)
        if let face { background.addSubview(face) }
        panel.contentView = background
    }

    func show(_ text: String) {
        hideWork?.cancel()
        self.text = text
        layout()
        if !isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
            isVisible = true
            onShow()
        } else {
            panel.alphaValue = 1
        }
    }

    /// Follow her when she's dragged (or the screen changes) while something is on screen.
    func reanchor() {
        if isVisible { layout() }
    }

    private func layout() {
        let docked = anchor()
        let oneLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let showFace = face != nil && docked == nil
        let lead: CGFloat = showFace ? 10 + Self.faceWidth : 16
        let maxW = docked == nil ? maxWidth : Self.bubbleWidth
        let maxLines = docked == nil ? 2 : Self.bubbleLines
        let fullLabel = maxW - 16 - lead
        label.stringValue = oneLine
        let textWidth = ceil(label.attributedStringValue.size().width)
        var lines = 1
        if textWidth + 8 > fullLabel {   // +8: the text field's own inset
            label.stringValue = Self.tail(oneLine, fittingLines: maxLines, lineHeight: lineHeight, in: label, width: fullLabel)
            let h = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: fullLabel, height: .greatestFiniteMagnitude)).height ?? 0
            lines = min(maxLines, max(2, Int(((h - 2) / lineHeight).rounded(.up))))
        }
        let width = lines > 1 ? maxW : max(docked == nil ? 120 : 60, textWidth + 24 + lead)
        let h = height + CGFloat(lines - 1) * lineHeight
        let textH = CGFloat(lines) * lineHeight
        var textX = lead
        let frame: NSRect
        if let docked {
            let radius = min(17, h / 2)
            var p = BubbleGeometry.place(body: NSSize(width: width, height: h), anchor: docked, radius: radius)
            var tail = true
            if let other = avoid() { (p, tail) = BubbleGeometry.avoiding(p, other, area: docked.area) }
            frame = p.frame
            placement = (p, docked.area)
            if p.tailOnLeft { textX += BubbleGeometry.tail }
            background.layer?.cornerRadius = 0
            background.maskImage = BubbleGeometry.mask(size: frame.size, radius: radius, tailOnLeft: p.tailOnLeft,
                                                       tailY: tail ? p.tailY : nil)
        } else {
            guard let screen = HUDGeometry.screen() else { return }
            frame = NSRect(x: screen.frame.midX - width / 2, y: HUDGeometry.top(of: screen) - h, width: width, height: h)
            placement = nil
            background.maskImage = nil
            background.layer?.cornerRadius = 17
        }
        panel.setFrame(frame, display: true)
        background.frame = NSRect(origin: .zero, size: frame.size)
        label.frame = NSRect(x: textX, y: (h - textH) / 2, width: width - 16 - lead, height: textH)
        face?.isHidden = !showFace
        face?.frame = NSRect(x: 8, y: (h - Self.faceWidth) / 2, width: Self.faceWidth, height: Self.faceWidth)
        panel.invalidateShadow()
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
