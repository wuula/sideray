import AppKit

/// Borderless panel that can take keyboard focus without activating the app (Spotlight-style).
final class KeyPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// `transcript` mode: Option+Space opens a one-line input under the notch; replies expand below it
/// as compact, selectable, copyable multi-line text. Closes on Esc or clicking elsewhere (without
/// interrupting any in-flight reply or speech).
/// When her figure is docked on this space it's a speech bubble beside her instead: the input row level with
/// her, the transcript growing into the screen (up when she's on the lower half, down otherwise).
@MainActor
final class InputBar: NSObject, NSTextFieldDelegate, NSTextViewDelegate, NSWindowDelegate {
    var onSubmit: ((String) -> Void)?
    var onStop: (() -> Void)?
    var onClose: (() -> Void)?
    /// Its frame changed (opened, grew, moved, closed) — the caption bubble re-checks it's not in the way.
    var onLayout: (() -> Void)?
    var maxLines = 12

    private let panel: KeyPanel
    private let background = HUDGeometry.makeBackground(radius: 14)
    private let field = NSTextField()
    private let divider = NSBox()
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?
    /// The transcript, re-rendered as a whole on every change (it's short): replies show their lead and a
    /// "Details ›" link that expands the rest in place (`ReplyParts`).
    private enum Entry {
        case question(String)
        case status(String)
        case reply(String, expanded: Bool)
        case error(String)
    }
    private var entries: [Entry] = []
    private var codeBlocks: [String] = []
    private var copiedNotice: String?
    private var current: Int?          // the reply being streamed into
    private var streaming = false
    private var top: CGFloat = 0
    private var screenMidX: CGFloat = 0
    /// Where her docked figure is (nil = not on screen here → under the menu bar).
    var anchor: () -> DockAnchor? = { nil }
    private var docked: DockAnchor?
    /// Shown as a bubble beside her (the confirm panel then stays at the top instead of stacking under it).
    var isDocked: Bool { isVisible && docked != nil }
    /// Screen frame while shown as a bubble beside her.
    var dockedFrame: NSRect? { isDocked ? panel.frame : nil }

    private let topWidth: CGFloat = 640
    private let dockedWidth: CGFloat = 460
    private var width: CGFloat { docked == nil ? topWidth : dockedWidth }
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
        textView.delegate = self
        textView.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor,
                                       .cursor: NSCursor.pointingHand]
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        for v in [field, divider, scroll] { background.addSubview(v) }
        panel.contentView = background
    }

    /// ⌥Space: toggle the input bar.
    func toggle() { isVisible ? close() : show() }

    /// Has keyboard focus.
    var isFocused: Bool { isVisible && panel.isKeyWindow }

    func showPrompt(_ placeholder: String, onSubmit: @escaping (String) -> Void) {
        captureHandler = onSubmit
        field.placeholderString = placeholder
        show()
    }

    func refreshLanguage() {
        if captureHandler == nil { field.placeholderString = defaultPlaceholder }
    }

    func show() {
        if isVisible {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
            return
        }
        if captureHandler == nil { field.placeholderString = defaultPlaceholder }
        guard let screen = HUDGeometry.screen() else { return }
        top = HUDGeometry.top(of: screen)
        screenMidX = screen.frame.midX
        docked = anchor()
        if entries.isEmpty { setBodyVisible(false) }
        relayout()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        isVisible = true
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.lostFocus() }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, e.window !== self.panel,
                      e.window?.title != DockedAvatarPanel.windowTitle else { return }
                self.lostFocus()
            }
            return e
        }
    }

    func close() {
        guard isVisible else { return }
        isVisible = false
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
        if let m = localClickMonitor { NSEvent.removeMonitor(m) }
        localClickMonitor = nil
        panel.orderOut(nil)
        field.stringValue = ""
        entries = []
        current = nil
        streaming = false
        textView.string = ""
        captureHandler = nil
        field.placeholderString = defaultPlaceholder
        onLayout?()
        onClose?()
    }

    // MARK: Transcript

    func beginReply(question: String) {
        entries.append(.question(question))
        entries.append(.reply("", expanded: false))
        current = entries.count - 1
        streaming = true
        setBodyVisible(true)
        render()
    }

    func updateReply(_ full: String) {
        guard let i = current, case .reply(_, let expanded) = entries[i] else { return }
        entries[i] = .reply(full, expanded: expanded)
        render()
    }

    func finishReply(_ full: String?, error: String? = nil) {
        streaming = false
        guard let i = current else { return }
        if let error { entries[i] = .error(error) } else if let full { updateReply(full); return }
        render()
    }

    /// "Details ›" / "Collapse" / "Copy code" / "Stop" in a reply.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return false }
        if url.scheme == Self.copyScheme, let idx = Int(url.host ?? url.path), codeBlocks.indices.contains(idx) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(codeBlocks[idx], forType: .string)
            copiedNotice = L10n.s("✓ 已复制代码", "✓ Code copied")
            render()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.copiedNotice = nil
                if self?.isVisible == true { self?.render() }
            }
            panel.makeFirstResponder(field)
            return true
        }
        if url.scheme == Self.stopScheme {
            onStop?()
            panel.makeFirstResponder(field)
            return true
        }
        guard url.scheme == Self.detailsScheme, let i = Int(url.host ?? url.path),
              entries.indices.contains(i), case .reply(let full, let expanded) = entries[i] else { return false }
        entries[i] = .reply(full, expanded: !expanded)
        render(scrollTo: i)
        panel.makeFirstResponder(field)   // keep Enter / typing going to the input field
        return true
    }

    private static let detailsScheme = "sideray-details"
    private static let copyScheme = "sideray-copy"
    private static let stopScheme = "sideray-stop"

    /// Self-test: expand/collapse the latest reply's details as if its link were clicked. false = it has none.
    @discardableResult func toggleLastDetails() -> Bool {
        guard let i = current, case .reply(let full, _) = entries[i], ReplyParts(full).details != nil,
              let url = URL(string: "\(Self.detailsScheme)://\(i)") else { return false }
        return textView(textView, clickedOnLink: url, at: 0)
    }

    /// Rebuild the transcript. Scrolls to the end, or to reply `scrollTo` when one was just expanded.
    private func render(scrollTo: Int? = nil) {
        let out = NSMutableAttributedString()
        codeBlocks = []
        var anchor: NSRange?
        for (i, e) in entries.enumerated() {
            switch e {
            case .question(let q):
                if out.length > 0 { out.append(NSAttributedString(string: "\n\n")) }
                out.append(NSAttributedString(string: "› " + q + "\n", attributes: [
                    .font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor]))
            case .status(let line):
                out.append(NSAttributedString(string: line + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor]))
            case .reply(let full, let expanded):
                let start = out.length
                let isLive = streaming && i == current
                let parts = ReplyParts(full, streaming: isLive)
                if parts.lead.isEmpty {
                    // Nothing yet: say she's on it (a bare "…" read as no reaction).
                    out.append(NSAttributedString(string: isLive ? L10n.s("正在想…", "Thinking…") : "…", attributes: [
                        .font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor]))
                } else {
                    out.append(MarkdownParser.attributed(parts.lead, bodyFont: bodyFont, baseAttrs: replyAttrs,
                                                         copyScheme: Self.copyScheme, codeStore: &codeBlocks))
                }
                if isLive {
                    var stopAttrs = replyAttrs
                    stopAttrs[.font] = NSFont.systemFont(ofSize: 12)
                    stopAttrs[.link] = URL(string: "\(Self.stopScheme)://0")
                    out.append(NSAttributedString(string: "  ", attributes: replyAttrs))
                    out.append(NSAttributedString(string: L10n.s("停止", "Stop"), attributes: stopAttrs))
                }
                if let details = parts.details {
                    if expanded {
                        out.append(NSAttributedString(string: "\n\n", attributes: replyAttrs))
                        out.append(MarkdownParser.attributed(details, bodyFont: bodyFont, baseAttrs: replyAttrs,
                                                             copyScheme: Self.copyScheme, codeStore: &codeBlocks))
                    }
                    var link = replyAttrs
                    link[.link] = URL(string: "\(Self.detailsScheme)://\(i)")
                    out.append(NSAttributedString(string: expanded ? "\n" : "  ", attributes: replyAttrs))
                    out.append(NSAttributedString(string: expanded ? L10n.s("收起", "Collapse") : L10n.s("详情 ›", "Details ›"),
                                                  attributes: link))
                }
                if i == scrollTo { anchor = NSRange(location: start, length: 0) }
            case .error(let err):
                out.append(NSAttributedString(string: "⚠︎ " + err, attributes: [
                    .font: bodyFont, .foregroundColor: NSColor.systemRed]))
            }
        }
        if let notice = copiedNotice {
            out.append(NSAttributedString(string: "\n" + notice, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.systemGreen]))
        }
        textView.textStorage?.setAttributedString(out)
        relayout()
        if let anchor { textView.scrollRangeToVisible(anchor) } else { textView.scrollToEndOfDocument(nil) }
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

    /// Follow her when she's dragged while the bar is open.
    func reanchor() {
        guard isVisible else { return }
        docked = anchor()
        relayout()
    }

    private func relayout() {
        let pad: CGFloat = 14
        var bodyHeight: CGFloat = 0
        if !scroll.isHidden, let lm = textView.layoutManager, let tc = textView.textContainer {
            textView.frame.size.width = width - pad * 2
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: textView.textStorage?.length ?? 0))
            let used = lm.usedRect(for: tc).height + 6
            let lineH = lm.defaultLineHeight(for: bodyFont) + 2
            bodyHeight = min(used, lineH * CGFloat(maxLines))
        }
        if let docked {
            let radius: CGFloat = 14
            let g = BubbleGeometry.placeGrowing(width: width, row: fieldHeight, extra: bodyHeight, spacing: 12,
                                                anchor: docked, radius: radius)
            let frame = g.placement.frame, total = frame.height
            let x0 = (g.placement.tailOnLeft ? BubbleGeometry.tail : 0) + pad
            panel.setFrame(frame, display: true)
            background.frame = NSRect(origin: .zero, size: frame.size)
            background.layer?.cornerRadius = 0
            background.maskImage = BubbleGeometry.mask(size: frame.size, radius: radius,
                                                       tailOnLeft: g.placement.tailOnLeft, tailY: g.placement.tailY)
            if g.growsUp {   // field at the bottom (level with her), transcript above it
                field.frame = NSRect(x: x0, y: 11, width: width - pad * 2, height: 22)
                divider.frame = NSRect(x: x0, y: fieldHeight - 1, width: width - pad * 2, height: 1)
                scroll.frame = NSRect(x: x0, y: fieldHeight + 6, width: width - pad * 2, height: g.extra)
            } else {
                field.frame = NSRect(x: x0, y: total - fieldHeight + 11, width: width - pad * 2, height: 22)
                divider.frame = NSRect(x: x0, y: total - fieldHeight, width: width - pad * 2, height: 1)
                scroll.frame = NSRect(x: x0, y: 6, width: width - pad * 2, height: g.extra)
            }
        } else {
            let total = fieldHeight + (bodyHeight > 0 ? bodyHeight + 12 : 0)
            let frame = NSRect(x: screenMidX - width / 2, y: top - total, width: width, height: total)
            panel.setFrame(frame, display: true)
            background.frame = NSRect(origin: .zero, size: frame.size)
            background.maskImage = nil
            background.layer?.cornerRadius = 14
            field.frame = NSRect(x: pad, y: total - fieldHeight + 11, width: width - pad * 2, height: 22)
            divider.frame = NSRect(x: pad, y: total - fieldHeight, width: width - pad * 2, height: 1)
            scroll.frame = NSRect(x: pad, y: 6, width: width - pad * 2, height: bodyHeight)
        }
        panel.invalidateShadow()
        onLayout?()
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
        // Clicking another app takes key status away (same as click-outside).
        lostFocus()
    }

    /// Clicked elsewhere → hide the dialog immediately (the coordinator keeps any voice reply going).
    private func lostFocus() {
        guard isVisible, !holdOpen else { return }
        close()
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
        guard let i = current else { return }
        entries.insert(.status(line), at: i)   // tool steps go between the question and the answer
        current = i + 1
        render()
    }
}
