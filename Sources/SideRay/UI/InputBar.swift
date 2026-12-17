import AppKit

/// Borderless panel that can take keyboard focus without activating the app (Spotlight-style).
final class KeyPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// `transcript` mode: Option+Space opens a one-line input under the notch; replies expand below it
/// as compact, selectable, copyable multi-line text. No auto-fade — closes on Esc or click outside.
@MainActor
final class InputBar: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    var onSubmit: ((String) -> Void)?
    var onClose: (() -> Void)?
    var maxLines = 12

    private let panel: KeyPanel
    private let background = HUDGeometry.makeBackground(radius: 14)
    private let field = NSTextField()
    private let divider = NSBox()
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private var outsideClickMonitor: Any?
    private var replyStart = 0
    private var top: CGFloat = 0
    private var screenMidX: CGFloat = 0

    private let width: CGFloat = 640
    private let fieldHeight: CGFloat = 44
    private let bodyFont = NSFont.systemFont(ofSize: 14)

    private(set) var isVisible = false
    /// While true, losing key status / outside clicks don't close the bar (confirm panel, synthetic input).
    var holdOpen = false
    /// One-shot capture (e.g. daily goal): submit goes here instead of `onSubmit`, then the bar closes.
    private var captureHandler: ((String) -> Void)?
    private var defaultPlaceholder: String {
        L10n.s("问 SideRay…（Enter 发送，Esc 收起）", "Ask SideRay… (Enter to send, Esc to close)")
    }

    override init() {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 44),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.close() }

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 16)
        field.placeholderString = defaultPlaceholder
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true

        divider.boxType = .separator

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = bodyFont
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        for v in [field, divider, scroll] { background.addSubview(v) }
        panel.contentView = background
    }

    func toggle() { isVisible ? close() : show() }

    func showPrompt(_ placeholder: String, onSubmit: @escaping (String) -> Void) {
        captureHandler = onSubmit
        field.placeholderString = placeholder
        show()
    }

    func refreshLanguage() {
        if captureHandler == nil { field.placeholderString = defaultPlaceholder }
    }

    func show() {
        if captureHandler == nil { field.placeholderString = defaultPlaceholder }
        let screen = HUDGeometry.screen()
        top = HUDGeometry.top(of: screen)
        screenMidX = screen.frame.midX
        if textView.string.isEmpty { setBodyVisible(false) }
        relayout()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        isVisible = true
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { if self?.holdOpen == false { self?.close() } }
        }
    }

    func close() {
        guard isVisible else { return }
        isVisible = false
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
        panel.orderOut(nil)
        field.stringValue = ""
        textView.string = ""
        captureHandler = nil
        field.placeholderString = defaultPlaceholder
        onClose?()
    }

    // MARK: Transcript

    func beginReply(question: String) {
        let ts = textView.textStorage!
        if ts.length > 0 { ts.append(NSAttributedString(string: "\n\n")) }
        ts.append(NSAttributedString(string: "› " + question + "\n", attributes: [
            .font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor]))
        replyStart = ts.length
        ts.append(NSAttributedString(string: "…", attributes: replyAttrs))
        setBodyVisible(true)
        relayout()
    }

    func updateReply(_ full: String) {
        let ts = textView.textStorage!
        ts.replaceCharacters(in: NSRange(location: replyStart, length: ts.length - replyStart),
                             with: NSAttributedString(string: full, attributes: replyAttrs))
        relayout()
        textView.scrollToEndOfDocument(nil)
    }

    func finishReply(_ full: String?, error: String? = nil) {
        if let error {
            let ts = textView.textStorage!
            ts.replaceCharacters(in: NSRange(location: replyStart, length: ts.length - replyStart),
                                 with: NSAttributedString(string: "⚠︎ " + error, attributes: [
                                    .font: bodyFont, .foregroundColor: NSColor.systemRed]))
            relayout()
        } else if let full {
            updateReply(full)
        }
    }

    private var replyAttrs: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        return [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: p]
    }

    // MARK: Layout

    private func setBodyVisible(_ v: Bool) {
        divider.isHidden = !v
        scroll.isHidden = !v
    }

    private func relayout() {
        let pad: CGFloat = 14
        var bodyHeight: CGFloat = 0
        if !scroll.isHidden, let lm = textView.layoutManager, let tc = textView.textContainer {
            textView.frame.size.width = width - pad * 2
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height + 6
            let lineH = lm.defaultLineHeight(for: bodyFont) + 2
            bodyHeight = min(used, lineH * CGFloat(maxLines))
        }
        let total = fieldHeight + (bodyHeight > 0 ? bodyHeight + 12 : 0)
        let frame = NSRect(x: screenMidX - width / 2, y: top - total, width: width, height: total)
        panel.setFrame(frame, display: true)
        background.frame = NSRect(origin: .zero, size: frame.size)
        field.frame = NSRect(x: pad, y: total - fieldHeight + 11, width: width - pad * 2, height: 22)
        divider.frame = NSRect(x: pad, y: total - fieldHeight, width: width - pad * 2, height: 1)
        scroll.frame = NSRect(x: pad, y: 6, width: width - pad * 2, height: bodyHeight)
    }

    // MARK: Delegates

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            let q = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            field.stringValue = ""
            if let capture = captureHandler {
                captureHandler = nil
                capture(q)
                close()
            } else {
                onSubmit?(q)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking another app takes key status away → collapse (same as click-outside).
        if !holdOpen { close() }
    }

    /// Give keyboard focus back to the target app (for synthetic keystrokes) while staying visible.
    func yieldFocus(to pid: pid_t?) async {
        guard isVisible else { return }
        holdOpen = true
        panel.orderOut(nil)
        if let pid, let app = NSRunningApplication(processIdentifier: pid) { app.activate() }
        try? await Task.sleep(for: .milliseconds(200))
    }

    func reclaimAfterInput() {
        guard isVisible else { holdOpen = false; return }
        panel.orderFrontRegardless()     // visible again, but without stealing focus
        holdOpen = false
    }

    /// Append a dim status line (tool steps) to the transcript.
    /// Screen frame while shown (the confirm panel opens below it).
    var frame: NSRect? { isVisible ? panel.frame : nil }

    /// README demo: what's typed in the field.
    func setFieldText(_ s: String) { field.stringValue = s }

    func noteStatus(_ line: String) {
        let ts = textView.textStorage!
        let insertAt = replyStart
        let status = NSAttributedString(string: line + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor])
        ts.insert(status, at: insertAt)
        replyStart += status.length
        relayout()
        textView.scrollToEndOfDocument(nil)
    }
}
