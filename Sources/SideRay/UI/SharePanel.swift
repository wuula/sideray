import AppKit
import SwiftUI
import WebKit

/// The share inbox ("SideRay 给你留的"). Created when opened, released when closed.
@MainActor
final class SharePanelController: NSObject, NSWindowDelegate {
    struct Actions {
        var speak: (String) -> Void = { _ in }
        var discuss: (ShareItem) -> Void = { _ in }
    }

    private let window: NSWindow
    private let onClose: () -> Void

    init(center: ShareCenter, actions: Actions, onClose: @escaping () -> Void) {
        self.onClose = onClose
        window = NSWindow(contentViewController: NSHostingController(rootView: ShareInboxView(center: center, actions: actions)))
        super.init()
        window.title = L10n.s("SideRay 给你留的", "Shared by SideRay")
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 460, height: 600))
        window.setFrameAutosaveName("SideRayShares")
        window.delegate = self
    }

    func refreshTitle() {
        window.title = L10n.s("SideRay 给你留的", "Shared by SideRay")
    }

    func show() {
        refreshTitle()
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}

struct ShareInboxView: View {
    @ObservedObject var center: ShareCenter
    @ObservedObject private var l10n = L10nState.shared
    let actions: SharePanelController.Actions

    var body: some View {
        let _ = l10n.language
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.s("SideRay 给你留的", "Shared by SideRay")).font(.title2.bold()).padding(.top, 18)
                Text(L10n.s("和你的兴趣有关、可能你还没看过的东西。不用急着看，3 天没打开它就少发一点。",
                            "Things related to your interests you might not have seen yet. No rush — leave them unopened for a couple days and she'll send fewer."))
                    .font(.caption).foregroundStyle(.secondary)
                if center.inbox.isEmpty {
                    Text(center.enabled
                         ? L10n.s("暂时还没有。它会在合适的时候放一条进来，每天最多一两条。",
                                  "Nothing yet. She'll drop something in when the moment fits — at most a couple per day.")
                         : L10n.s("在设置 → 主动开口里打开“分享有意思的东西”（需要先打开长期记忆）。",
                                  "Enable \"Share interesting finds\" in Settings → Proactive (requires Long-term memory)."))
                        .foregroundStyle(.secondary).padding(.vertical, 30)
                }
                ForEach(center.inbox) { item in
                    ShareCard(item: item, center: center, actions: actions)
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 380, minHeight: 360)
    }
}

private struct ShareCard: View {
    let item: ShareItem
    @ObservedObject var center: ShareCenter
    let actions: SharePanelController.Actions
    @StateObject private var playing = Local(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if item.isUnread { Circle().fill(Color.accentColor).frame(width: 7, height: 7) }
                Text(item.line).font(.callout)
                Spacer()
                Text(Self.when(item.deliveredAt)).font(.caption2).foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 8) {
                if playing.v, let s = item.embedURL, let url = URL(string: s) {
                    VideoEmbed(url: url).frame(height: 230).clipShape(RoundedRectangle(cornerRadius: 8))
                } else if item.kind == .image, let s = item.imageURL, let url = URL(string: s), url.isFileURL,
                          let img = ChatImages.cachedImage(atPath: url.path) {
                    Image(nsImage: img).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .onTapGesture { NSWorkspace.shared.open(url) }
                } else if let s = item.imageURL, let url = URL(string: s) {
                    AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.1) }
                        .frame(height: 150).frame(maxWidth: .infinity).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            if item.kind == .video {
                                Image(systemName: "play.circle.fill").font(.system(size: 44)).foregroundStyle(.white.opacity(0.9))
                            }
                        }
                        .onTapGesture { open() }
                }
                Text(item.title).font(.headline).lineLimit(2)
                if !item.summary.isEmpty {
                    Text(item.summary).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                }
                Label(item.why, systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button(item.kind == .video
                           ? (playing.v ? L10n.s("收起", "Collapse") : L10n.s("▶︎ 播放", "▶︎ Play"))
                           : (item.kind == .image ? L10n.s("看大图", "View Full Size") : L10n.s("打开", "Open")),
                           action: open)
                    Button(L10n.s("🔊 听", "🔊 Listen")) {
                        let sep = L10n.isEnglish ? ". " : "。"
                        actions.speak([item.line, item.title, item.summary].filter { !$0.isEmpty }.joined(separator: sep))
                    }
                    Button(L10n.s("聊聊", "Discuss")) { center.react(item.id, .opened); actions.discuss(item) }
                    Spacer()
                    Button { center.react(item.id, .liked) } label: {
                        Image(systemName: item.reaction == .liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }.help(L10n.s("有意思，多来点这类", "Interesting, more like this"))
                    Button { center.react(item.id, .disliked) } label: {
                        Image(systemName: item.reaction == .disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    }.help(L10n.s("不感兴趣，以后少发这类", "Not interested, send less like this"))
                    Button { center.delete(item.id) } label: { Image(systemName: "trash") }.help(L10n.s("删掉", "Delete"))
                }
                .buttonStyle(.borderless)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    private func open() {
        center.react(item.id, .opened)
        if item.kind == .video, item.embedURL != nil {
            playing.v.toggle()
        } else if item.kind == .image, let s = item.imageURL, let url = URL(string: s) {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: item.url) {
            NSWorkspace.shared.open(url)
        }
    }

    static func when(_ d: Date?) -> String {
        guard let d else { return "" }
        return d.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}

/// Inline video player (YouTube / Bilibili embed page).
struct VideoEmbed: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.load(URLRequest(url: url))
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        if v.url == nil { v.load(URLRequest(url: url)) }
    }

    static func dismantleNSView(_ v: WKWebView, coordinator: ()) {
        v.stopLoading()
        v.loadHTMLString("", baseURL: nil)   // stop playback when the card collapses or the window closes
    }
}
