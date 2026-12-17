import AppKit

/// A picture that comes with a small-talk line: shown just under the caption (or under her speech bubble when
/// she's docked), doesn't take focus,
/// click opens it full size (Preview), fades after a while. Esc dismisses it with the caption.
@MainActor
final class ImageBubble {
    private let panel: NSPanel
    private let background = HUDGeometry.makeBackground(radius: 14)
    private let imageView = NSImageView()
    private let credit = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var file: URL?
    private(set) var isVisible = false

    nonisolated static let maxSize = NSSize(width: 340, height: 260)
    static let captionHeight: CGFloat = 34

    init() {
        panel = ClickPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 9
        imageView.layer?.masksToBounds = true
        credit.font = .systemFont(ofSize: 10)
        credit.textColor = .secondaryLabelColor
        credit.lineBreakMode = .byTruncatingTail
        background.addSubview(imageView)
        background.addSubview(credit)
        panel.contentView = background
        (panel as? ClickPanel)?.onClick = { [weak self] in self?.openFull() }
    }

    /// Fits the picture into `maxSize` keeping its aspect ratio.
    nonisolated static func fitted(_ size: NSSize, max m: NSSize = maxSize) -> NSSize {
        guard size.width > 0, size.height > 0 else { return m }
        let s = min(m.width / size.width, m.height / size.height, 1)
        return NSSize(width: (size.width * s).rounded(), height: (size.height * s).rounded())
    }

    /// `beside`: the caption's speech-bubble placement when she's docked (nil = under the top caption strip).
    func show(_ image: ChatImage, linger: TimeInterval = 20,
              beside: (bubble: BubbleGeometry.Placement, area: NSRect)? = nil) {
        guard let img = NSImage(contentsOf: image.file) else { return }
        hideWork?.cancel()
        file = image.file
        let fit = Self.fitted(img.size)
        let pad: CGFloat = 8, creditH: CGFloat = 14
        let size = NSSize(width: max(fit.width + pad * 2, 160), height: fit.height + pad * 2 + creditH)
        panel.setFrame(Self.frame(size, beside: beside), display: true)
        background.frame = NSRect(origin: .zero, size: size)
        imageView.image = img
        imageView.frame = NSRect(x: (size.width - fit.width) / 2, y: pad + creditH, width: fit.width, height: fit.height)
        credit.stringValue = image.credit + L10n.s(" · 点开看大图", " · Click to open")
        credit.frame = NSRect(x: pad + 2, y: 4, width: size.width - pad * 2 - 4, height: creditH)
        if !isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
            isVisible = true
        }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + linger, execute: work)
    }

    /// Follow the caption bubble when she's dragged.
    func reanchor(beside: (bubble: BubbleGeometry.Placement, area: NSRect)?) {
        guard isVisible else { return }
        panel.setFrame(Self.frame(panel.frame.size, beside: beside), display: true)
    }

    private static func frame(_ size: NSSize, beside: (bubble: BubbleGeometry.Placement, area: NSRect)?) -> NSRect {
        if let beside { return BubbleGeometry.stack(size, under: beside.bubble, area: beside.area) }
        let screen = HUDGeometry.screen()
        let top = HUDGeometry.top(of: screen) - Self.captionHeight - 8
        return NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    func hide() {
        hideWork?.cancel()
        guard isVisible else { return }
        isVisible = false
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    private func openFull() {
        if let file { NSWorkspace.shared.open(file) }
        hide()
    }
}

/// Borderless non-activating panel that reports clicks (without becoming key or stealing focus).
private final class ClickPanel: NSPanel {
    var onClick: (() -> Void)?
    override var canBecomeKey: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick?() }
}
