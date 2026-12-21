import AppKit

/// High-risk action confirmation under the notch: ↩ confirms, Esc / timeout / click-away cancels.
@MainActor
final class ConfirmPanel: NSObject, NSWindowDelegate {
    private var panel: KeyPanel?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timeoutWork: DispatchWorkItem?

    var isVisible: Bool { panel != nil }

    /// `below`: a panel already under the notch (the input bar with her progress) — appear under it, not on top.
    func ask(_ summary: String, timeout: TimeInterval, below: NSRect? = nil) async -> Bool {
        finish(false)   // only one at a time
        return await withCheckedContinuation { c in
            continuation = c
            present(summary, below: below)
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finish(false) } }
            timeoutWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: w)
        }
    }

    func cancel() { finish(false) }
    /// README demo: as if "Run" was clicked.
    func confirmNow() { finish(true) }
    /// Screen frame of the panel while it's up.
    var frame: NSRect? { panel?.frame }
    /// The "Run" button's center, in panel coordinates (bottom-left origin).
    static let runButtonCenter = NSPoint(x: 560 - 106 + 46, y: 6 + 14)

    private func present(_ summary: String, below: NSRect?) {
        let width: CGFloat = 560, height: CGFloat = 92
        guard let screen = HUDGeometry.screen() else { finish(false); return }
        let rawTop = min(HUDGeometry.top(of: screen), (below?.minY ?? .greatestFiniteMagnitude) - 8)
        let y = max(screen.visibleFrame.minY + 12, rawTop - height)
        let frame = NSRect(x: screen.frame.midX - width / 2, y: y, width: width, height: height)
        let p = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.delegate = self
        p.onEscape = { [weak self] in self?.finish(false) }

        let bg = HUDGeometry.makeBackground(radius: 14)
        bg.frame = NSRect(origin: .zero, size: frame.size)
        let title = NSTextField(labelWithString: L10n.s("⚠︎ 需要确认", "⚠︎ Confirmation Required"))
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .systemOrange
        title.frame = NSRect(x: 16, y: height - 26, width: width - 32, height: 16)
        let body = NSTextField(wrappingLabelWithString: summary)
        body.font = .systemFont(ofSize: 14, weight: .medium)
        body.maximumNumberOfLines = 2
        body.lineBreakMode = .byCharWrapping        // commands and paths have few spaces
        body.cell?.truncatesLastVisibleLine = true
        body.frame = NSRect(x: 16, y: 34, width: width - 32, height: 34)
        let ok = NSButton(title: L10n.s("执行 ↩", "Run ↩"), target: self, action: #selector(confirm))
        ok.keyEquivalent = "\r"
        ok.bezelStyle = .rounded
        ok.frame = NSRect(x: width - 106, y: 6, width: 92, height: 28)
        let no = NSButton(title: L10n.s("取消 Esc", "Cancel Esc"), target: self, action: #selector(reject))
        no.bezelStyle = .rounded
        no.frame = NSRect(x: width - 204, y: 6, width: 92, height: 28)
        for v in [title, body, ok, no] { bg.addSubview(v) }
        p.contentView = bg
        p.makeKeyAndOrderFront(nil)
        p.defaultButtonCell = ok.cell as? NSButtonCell
        panel = p
    }

    @objc private func confirm() { finish(true) }
    @objc private func reject() { finish(false) }

    func windowDidResignKey(_ notification: Notification) { finish(false) }

    private func finish(_ ok: Bool) {
        timeoutWork?.cancel()
        timeoutWork = nil
        if let p = panel { p.delegate = nil; p.orderOut(nil) }
        panel = nil
        if let c = continuation { continuation = nil; c.resume(returning: ok) }
    }
}
