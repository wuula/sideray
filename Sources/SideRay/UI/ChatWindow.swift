import AppKit
import SwiftUI

/// "和 SideRay 聊天": the whole conversation as one thread. Created when opened, released when closed.
@MainActor
final class ChatWindowController: NSObject, NSWindowDelegate {
    struct Actions {
        var send: (String) -> Void = { _ in }
        var cancel: () -> Void = {}
        var speak: (String) -> Void = { _ in }
        var openShares: () -> Void = {}
        /// A shared card was opened from the thread (counts as engagement for the share backoff).
        var cardOpened: (String) -> Void = { _ in }
    }

    private let window: NSWindow
    private let store: ChatThreadStore
    private let onClose: () -> Void

    init(store: ChatThreadStore, avatar: AvatarModel, status: @escaping () -> String, actions: Actions,
         onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
        window = NSWindow(contentViewController: NSHostingController(
            rootView: ChatView(store: store, avatar: avatar, status: status, actions: actions).environmentObject(avatar)))
        super.init()
        window.title = "SideRay"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 460, height: 680))
        window.minSize = NSSize(width: 340, height: 420)
        window.setFrameAutosaveName("SideRayChat")
        window.delegate = self
    }

    var isVisible: Bool { window.isVisible }
    func closeWindow() { window.close() }

    func show() {
        if !window.isVisible, let screen = HUDGeometry.screen() {
            // On the screen you're working on (the one under the pointer), a bit above the middle like center().
            let v = screen.visibleFrame
            let s = window.frame.size
            window.setFrameOrigin(NSPoint(x: (v.midX - s.width / 2).rounded(),
                                          y: min(v.maxY - s.height, (v.midY - s.height / 2 + v.height / 6).rounded())))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        store.isOpen = true
    }

    func windowDidBecomeKey(_ notification: Notification) { store.markSeen() }

    func windowWillClose(_ notification: Notification) {
        store.isOpen = false
        onClose()
    }
}

struct ChatView: View {
    @ObservedObject var store: ChatThreadStore
    @ObservedObject var avatar: AvatarModel
    @ObservedObject private var l10n = L10nState.shared
    let status: () -> String
    let actions: ChatWindowController.Actions
    @StateObject private var draft = Local("")
    @StateObject private var confirmClear = Local(false)
    @StateObject private var searching = Local(false)
    @StateObject private var query = Local("")

    private var visibleMessages: [ChatMessage] {
        let q = query.v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard searching.v, !q.isEmpty else { return store.messages }
        return store.messages.filter { m in
            m.text.lowercased().contains(q)
                || (m.card?.title.lowercased().contains(q) ?? false)
                || (m.card?.why.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        let _ = l10n.language
        let shown = visibleMessages
        VStack(spacing: 0) {
            header
            if searching.v { searchBar }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if shown.isEmpty && store.pending == nil {
                            Text(searching.v && !query.v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                 ? L10n.s("没有找到匹配的聊天记录。", "No matching messages.")
                                 : L10n.s("这里会记下你们聊过的一切：她主动说的话、发给你的图和分享、你问她的问题。",
                                          "Everything you talk about lives here: her proactive remarks, pictures, shares, and your questions."))
                                .font(.callout).foregroundStyle(.secondary).padding(.top, 40).frame(maxWidth: .infinity)
                        }
                        ForEach(Array(shown.enumerated()), id: \.element.id) { i, m in
                            if ChatThreadLogic.startsDay(shown, at: i) {
                                Text(m.ts.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.current.dateLocale)))
                                    .font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.top, 6)
                            }
                            MessageRow(message: m, speak: actions.speak, cardOpened: actions.cardOpened)
                        }
                        if let full = store.pending {
                            let p = ReplyParts(full, streaming: true).lead   // details appear once it's done
                            HerRow {
                                if p.isEmpty {
                                    Text(L10n.s("正在输入…", "Typing…")).foregroundStyle(.secondary)
                                } else {
                                    MarkdownView(text: p)
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                }
                .onAppear {
                    // LazyVStack lays out after appearing; scroll once the rows exist.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: store.messages.count) { _, _ in
                    if !searching.v { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
                .onChange(of: store.pending) { _, _ in
                    if !searching.v { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            Divider()
            composer
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 10) {
            RayAvatar(model: avatar, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("SideRay").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                searching.v.toggle()
                if !searching.v { query.v = "" }
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(searching.v ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("f", modifiers: .command)
            .help(L10n.s("搜索聊天记录（⌘F）", "Search messages (⌘F)"))

            Menu {
                Button(L10n.s("SideRay 给你留的…", "Shared by SideRay…"), action: actions.openShares)
                Divider()
                Button(L10n.s("清空聊天记录…", "Clear Chat History…")) { confirmClear.v = true }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal, 14).padding(.top, 30).padding(.bottom, 10)
        .confirmationDialog(L10n.s("清空所有聊天记录？", "Clear all chat history?"), isPresented: $confirmClear.v) {
            Button(L10n.s("清空", "Clear"), role: .destructive) { store.clear() }
        } message: {
            Text(L10n.s("只删除这里的聊天记录；她记得的事（设置 → 记忆）不受影响。",
                        "Only clears messages here; things she remembers (Settings → Memory) are kept."))
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            TextField("", text: $query.v, prompt: Text(L10n.s("搜索聊天记录…", "Search chat history…")))
                .textFieldStyle(.plain)
            if !query.v.isEmpty {
                Text("\(visibleMessages.count)")
                    .font(.caption2).foregroundStyle(.secondary)
                Button { query.v = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
            }
            Button(L10n.s("完成", "Done")) {
                searching.v = false
                query.v = ""
            }
            .buttonStyle(.borderless).font(.caption)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var statusText: String {
        switch avatar.mood {
        case .listening: L10n.s("在听…", "Listening…")
        case .thinking: L10n.s("在想…", "Thinking…")
        case .speaking: L10n.s("在说…", "Speaking…")
        case .sharing: L10n.s("想给你看个东西", "Has something to show you")
        case .idle: status()
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $draft.v, prompt: Text(L10n.s("和她说点什么…（Enter 发送）", "Say something… (Enter to send)")), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
                .onSubmit(send)
            if store.pending != nil {
                Button(action: actions.cancel) {
                    Image(systemName: "stop.circle.fill").font(.system(size: 24)).foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help(L10n.s("停止生成", "Stop generating"))
            } else {
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)) }
                    .buttonStyle(.borderless)
                    .disabled(draft.v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    private func send() {
        let t = draft.v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, store.pending == nil else { return }
        draft.v = ""
        actions.send(t)
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let speak: (String) -> Void
    let cardOpened: (String) -> Void
    @StateObject private var expanded = Local(false)

    /// Answers are a lead plus optional details (`ReplyParts`); other lines are shown as they are.
    private var parts: ReplyParts {
        message.source == .answer ? ReplyParts(message.text) : ReplyParts(lead: message.text)
    }

    var body: some View {
        if message.from == .me {
            HStack {
                Spacer(minLength: 60)
                Text(message.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.accentColor))
                    .foregroundStyle(.white)
            }
        } else {
            HerRow(time: message.ts, speakText: parts.lead, speak: speak) { content }
        }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !parts.lead.isEmpty { MarkdownView(text: parts.lead) }
            if let details = parts.details {
                if expanded.v { MarkdownView(text: details) }
                Button(expanded.v ? L10n.s("收起", "Collapse") : L10n.s("详情 ›", "Details ›")) { expanded.v.toggle() }
                    .buttonStyle(.link).font(.callout)
            }
            switch message.kind {
            case .text:
                EmptyView()
            case .image:
                if let p = message.imagePath, let img = ChatImages.cachedImage(atPath: p) {
                    Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
                    if let c = message.credit { Text(c).font(.caption2).foregroundStyle(.tertiary) }
                } else {
                    Text(L10n.s("（图片已过期）", "(Image expired)")).font(.caption).foregroundStyle(.tertiary)
                }
            case .card:
                if let card = message.card { CardView(card: card, opened: cardOpened) }
            }
        }
    }
}

/// Her side: small static avatar + bubble (+ 🔊 to hear it again).
private struct HerRow<Content: View>: View {
    var time: Date? = nil
    var speakText: String? = nil
    var speak: ((String) -> Void)? = nil
    @ViewBuilder var content: Content
    @EnvironmentObject private var avatar: AvatarModel

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RayAvatar.face(mood: .idle, t: 0, size: 22, skin: avatar.skin).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                content
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.13)))
                HStack(spacing: 8) {
                    if let time { Text(time.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.current.dateLocale))) }
                    if let speakText, let speak, !speakText.isEmpty {
                        Button { speak(speakText) } label: { Image(systemName: "speaker.wave.2") }
                            .buttonStyle(.borderless).help(L10n.s("再听一遍", "Play again"))
                    }
                }
                .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 40)
        }
    }
}

private struct CardView: View {
    let card: ShareItem
    let opened: (String) -> Void
    @StateObject private var playing = Local(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if playing.v, let s = card.embedURL, let url = URL(string: s) {
                VideoEmbed(url: url).frame(width: 260, height: 150).clipShape(RoundedRectangle(cornerRadius: 8))
            } else if let s = card.imageURL, let url = URL(string: s) {
                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.1) }
                    .frame(width: 260, height: 130).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        if card.kind == .video {
                            Image(systemName: "play.circle.fill").font(.system(size: 36)).foregroundStyle(.white.opacity(0.9))
                        }
                    }
            }
            Text(card.title).font(.headline).lineLimit(2)
            Label(card.why, systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
            Button(card.kind == .video ? (playing.v ? L10n.s("收起", "Collapse") : L10n.s("▶︎ 播放", "▶︎ Play")) : L10n.s("打开", "Open")) {
                opened(card.id)
                if card.kind == .video, card.embedURL != nil { playing.v.toggle() }
                else if let u = URL(string: card.url) { NSWorkspace.shared.open(u) }
            }
            .buttonStyle(.link)
        }
        .frame(maxWidth: 260, alignment: .leading)
    }
}
