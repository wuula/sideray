import AppKit

/// Attachment bubble shown just under her caption / speech bubble (doesn't steal focus):
/// either a picture from small talk (click → Preview) or a compact share card (click → open details in chat).
/// Esc or clicking outside dismisses it together with the caption.
@MainActor
final class ImageBubble {
    private let panel: NSPanel
    private let background = HUDGeometry.makeBackground(radius: 14)
    private let imageView = NSImageView()
    private let credit = NSTextField(labelWithString: "")
    private let cardTitle = NSTextField(wrappingLabelWithString: "")
    private let cardWhy = NSTextField(wrappingLabelWithString: "")
    private let cardHint = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var file: URL?
    private var onCardClick: (() -> Void)?
    private(set) var isVisible = false
    var onVisibilityChange: (Bool) -> Void = { _ in }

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

        cardTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        cardTitle.textColor = .labelColor
        cardTitle.maximumNumberOfLines = 2
        cardTitle.lineBreakMode = .byTruncatingTail

        cardWhy.font = .systemFont(ofSize: 11)
        cardWhy.textColor = .secondaryLabelColor
        cardWhy.maximumNumberOfLines = 2
        cardWhy.lineBreakMode = .byTruncatingTail

        cardHint.font = .systemFont(ofSize: 11, weight: .medium)
        cardHint.textColor = .controlAccentColor

        for v in [imageView, credit, cardTitle, cardWhy, cardHint] { background.addSubview(v) }
        panel.contentView = background
        (panel as? ClickPanel)?.onClick = { [weak self] in self?.handleClick() }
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
        onCardClick = nil
        setCardMode(false)

        let fit = Self.fitted(img.size)
        let pad: CGFloat = 8, creditH: CGFloat = 14
        let size = NSSize(width: max(fit.width + pad * 2, 160), height: fit.height + pad * 2 + creditH)
        panel.setFrame(Self.frame(size, beside: beside), display: true)
        background.frame = NSRect(origin: .zero, size: size)
        imageView.image = img
        imageView.frame = NSRect(x: (size.width - fit.width) / 2, y: pad + creditH, width: fit.width, height: fit.height)
        credit.stringValue = image.credit + L10n.s(" · 点开看大图", " · Click to open")
        credit.frame = NSRect(x: pad + 2, y: 4, width: size.width - pad * 2 - 4, height: creditH)
        present(linger: linger)
    }

    /// Compact clickable detail card for a friend-mode share (summary is shown/spoken in the caption above it).
    func showCard(_ item: ShareItem, linger: TimeInterval = 20,
                  beside: (bubble: BubbleGeometry.Placement, area: NSRect)? = nil,
                  onOpen: @escaping () -> Void) {
        hideWork?.cancel()
        file = nil
        onCardClick = onOpen
        setCardMode(true)

        let width: CGFloat = 300
        let pad: CGFloat = 12
        let innerW = width - pad * 2
        cardTitle.stringValue = item.title
        cardWhy.stringValue = "✨ " + item.why
        cardHint.stringValue = item.kind == .video
            ? L10n.s("点开播放 / 查看详情 ›", "Click to play / view details ›")
            : L10n.s("点开查看详情 ›", "Click to view details ›")

        let titleH = min(36, cardTitle.sizeThatFits(NSSize(width: innerW, height: 40)).height.rounded(.up))
        let whyH = min(30, cardWhy.sizeThatFits(NSSize(width: innerW, height: 34)).height.rounded(.up))
        let hintH: CGFloat = 15
        let totalH = pad + titleH + 4 + whyH + 6 + hintH + pad
        let size = NSSize(width: width, height: totalH)

        panel.setFrame(Self.frame(size, beside: beside), display: true)
        background.frame = NSRect(origin: .zero, size: size)
        cardHint.frame = NSRect(x: pad, y: pad, width: innerW, height: hintH)
        cardWhy.frame = NSRect(x: pad, y: pad + hintH + 6, width: innerW, height: whyH)
        cardTitle.frame = NSRect(x: pad, y: pad + hintH + 6 + whyH + 4, width: innerW, height: titleH)
        present(linger: linger)
    }

    private func setCardMode(_ card: Bool) {
        imageView.isHidden = card
        credit.isHidden = card
        cardTitle.isHidden = !card
        cardWhy.isHidden = !card
        cardHint.isHidden = !card
    }

    private func present(linger: TimeInterval) {
        if !isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
            isVisible = true
            onVisibilityChange(true)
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
        guard let screen = HUDGeometry.screen() else { return NSRect(origin: .zero, size: size) }
        let top = HUDGeometry.top(of: screen) - Self.captionHeight - 8
        return NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    func hide() {
        hideWork?.cancel()
        onCardClick = nil
        guard isVisible else { return }
        isVisible = false
        onVisibilityChange(false)
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    private func handleClick() {
        if let onCardClick {
            let fn = onCardClick
            hide()
            fn()
            return
        }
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
