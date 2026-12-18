import SwiftUI

enum SettingsPage: Int, CaseIterable, Identifiable {
    case general, proactive, prompts, memory, models, tools, live, voice, privacy
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: L10n.s("通用", "General")
        case .proactive: L10n.s("主动开口", "Proactive")
        case .prompts: L10n.s("提示词", "Prompts")
        case .memory: L10n.s("记忆", "Memory")
        case .models: L10n.s("模型", "Models")
        case .tools: L10n.s("联网与扩展", "Web & MCP")
        case .live: L10n.s("实时", "Live")
        case .voice: L10n.s("声音", "Voice")
        case .privacy: L10n.s("隐私与操作", "Privacy & Actions")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .proactive: "bubble.left"
        case .prompts: "text.quote"
        case .memory: "brain.head.profile"
        case .models: "cpu"
        case .tools: "globe"
        case .live: "bolt"
        case .voice: "speaker.wave.2"
        case .privacy: "hand.raised"
        }
    }

    var subtitle: String {
        switch self {
        case .general: L10n.s("运行状态、快捷键和常用工具", "Status, language, shortcuts, and tools")
        case .proactive: L10n.s("什么时候看、什么时候开口、什么时候闭嘴", "When to watch, speak up, or stay quiet")
        case .prompts: L10n.s("告诉它你是谁、你希望它怎么说话", "Tell her who you are and how you'd like her to talk")
        case .memory: L10n.s("它记得的关于你的事，随时可以看、可以删", "What she remembers about you — inspect or delete anytime")
        case .models: L10n.s("接哪个模型服务", "Which AI providers and models to use")
        case .tools: L10n.s("让她能上网查资料，接上更多工具（MCP）", "Let her look things up online and use more tools (MCP)")
        case .live: L10n.s("更快的实时语音和实时画面（可选，默认关闭）", "Faster realtime voice and live vision (optional, off by default)")
        case .voice: L10n.s("它用什么声音和你说话", "How she speaks and listens")
        case .privacy: L10n.s("哪些东西不看，哪些 App 只看不动", "What stays private and which apps are read-only")
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .proactive: .orange
        case .prompts: .teal
        case .memory: .green
        case .models: .purple
        case .tools: .indigo
        case .live: .yellow
        case .voice: .pink
        case .privacy: .blue
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var l10n = L10nState.shared

    var body: some View {
        let _ = l10n.language
        HStack(spacing: 0) {
            RaySidebar(model: model)
            Divider()
            ZStack(alignment: .bottom) {
                switch SettingsPage(rawValue: model.tab) ?? .general {
                case .general: GeneralTab(model: model)
                case .proactive: ProactiveTab(model: model)
                case .prompts: PromptsTab(model: model)
                case .memory: MemoryTab(model: model)
                case .models: ModelsTab(model: model)
                case .tools: ToolsTab(model: model)
                case .live: LiveTab(model: model)
                case .voice: VoiceTab(model: model)
                case .privacy: PrivacyTab(model: model)
                }
                if let err = model.saveError {
                    Text(err).font(.caption).foregroundStyle(.white).padding(8)
                        .background(Capsule().fill(Color.red.opacity(0.85))).padding(10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .frame(minWidth: 740, idealWidth: 780, minHeight: 520, idealHeight: 620)
    }
}

/// A toggle with a title and a quieter one-line explanation.
struct ToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// "?" next to a setting: click to read what it does, what it costs and what leaves the machine.
struct HelpButton: View {
    let title: String
    let text: String
    @StateObject private var shown: Local<Bool>

    /// Self-test only: SIDERAY_SELFTEST_HELP="<title>" opens that popover on appear (for screenshots).
    static let autoOpen = ProcessInfo.processInfo.environment["SIDERAY_SELFTEST_HELP"]

    init(title: String, text: String) {
        self.title = title
        self.text = text
        _shown = StateObject(wrappedValue: Local(Self.autoOpen == title))
    }

    var body: some View {
        Button { shown.v.toggle() } label: {
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(L10n.s("这是什么？", "What is this?"))
        .popover(isPresented: $shown.v, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            .padding(16)
            .frame(width: 360)
        }
    }
}

/// ToggleRow with a "?" help button between the label and the switch.
struct HelpToggleRow: View {
    let title: String
    var subtitle: String?
    let help: SettingsHelp
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            HelpButton(title: help.title, text: help.text)
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden()
        }
    }
}

// MARK: - 通用

private struct GeneralTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var tick = Local(0)      // AppState isn't observable; bump after toggling

    var body: some View {
        RayPage(page: .general) {
            RaySection {
                ToggleRow(title: L10n.s("观察屏幕", "Watch screen"), isOn: Binding(
                    get: { _ = tick.v; return !model.state.paused },
                    set: { _ in model.state.togglePause(); tick.v += 1 }))
                ToggleRow(title: L10n.s("主动开口", "Proactive remarks"),
                          subtitle: L10n.s("看到值得说的事时主动提醒你", "Speak up when something on screen is worth flagging"),
                          isOn: $model.config.watcher.enabled)
                ToggleRow(title: L10n.s("登录时启动", "Launch at login"), subtitle: model.launchAtLoginNote, isOn: Binding(
                    get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                LabeledContent(L10n.s("语言", "Language")) {
                    Picker("", selection: $model.config.ui.language) {
                        Text(L10n.s("跟随系统", "System")).tag(AppLanguageSetting.auto)
                        Text("简体中文").tag(AppLanguageSetting.zh)
                        Text("English").tag(AppLanguageSetting.en)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            AvatarSection(model: model)
            RaySection(L10n.s("快捷键", "Shortcuts")) {
                LabeledContent(L10n.s("打字提问", "Type a question")) { HotkeyRecorder(combo: $model.config.hotkeys.inputBar, suspend: model.suspendHotkeys) }
                LabeledContent(L10n.s("暂停 / 恢复观察", "Pause / resume watching")) { HotkeyRecorder(combo: $model.config.hotkeys.togglePause, suspend: model.suspendHotkeys) }
                LabeledContent(L10n.s("打断语音", "Stop speaking")) { HotkeyRecorder(combo: $model.config.hotkeys.stopSpeech, suspend: model.suspendHotkeys) }
                LabeledContent(L10n.s("语音提问", "Voice question")) { Text(L10n.s("按住右 ⌥ 说话", "Hold right ⌥ to talk")).foregroundStyle(.secondary) }
            }
            RaySection(L10n.s("工具", "Tools")) {
                LabeledContent(L10n.s("今日小结", "Daily debrief")) { Button(L10n.s("生成", "Generate")) { model.actions.debrief() } }
                LabeledContent(L10n.s("复盘最近 7 天的主动发言", "Review last 7 days of remarks")) { Button(L10n.s("开始…", "Start…")) { model.actions.review() } }
                LabeledContent(L10n.s("权限", "Permissions")) { Button(L10n.s("检查…", "Check…")) { model.actions.permissions() } }
                LabeledContent(L10n.s("脱敏诊断报告", "Sanitized diagnostics")) { Button(L10n.s("导出…", "Export…")) { model.actions.exportDiagnostics() } }
                LabeledContent(L10n.s("软件更新（当前 v\(UpdateChecker.currentVersion)）", "Updates (v\(UpdateChecker.currentVersion))")) {
                    HStack(spacing: 8) {
                        if let status = model.updateStatus {
                            Text(status).font(.caption).foregroundStyle(.secondary)
                        }
                        if let url = model.updateURL {
                            Button(L10n.s("前往下载", "Download")) { NSWorkspace.shared.open(url) }.buttonStyle(.link)
                        }
                        Button(model.checkingUpdate ? "…" : L10n.s("检查更新", "Check")) { model.checkForUpdates() }
                            .disabled(model.checkingUpdate)
                    }
                }
                LabeledContent(L10n.s("更多设置", "Advanced config")) { Button(L10n.s("打开配置文件", "Open config.json")) { model.openConfigFile() } }
            }
        }
    }
}

/// 形象：桌面上显示与否；形象库（内置 + ~/.sideray/avatars/ 下的每一套）点一下切换；当前这套每个状态一格，点或拖图进去设置。
private struct AvatarSection: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var dropping = Local(false)

    var body: some View {
        RaySection(L10n.s("形象", "Avatar")) {
            ToggleRow(title: L10n.s("在桌面上显示她", "Show her on desktop"),
                      subtitle: L10n.s("屏幕边上的小形象：点一下打开聊天，可以拖到任何位置，右键换形象",
                                       "Small figure at the screen edge: click to chat, drag anywhere, right-click to change her look."),
                      isOn: $model.config.ui.showAvatar)
            HelpToggleRow(title: L10n.s("平时偶尔动一下", "Move a little when idle"),
                          subtitle: model.config.ui.avatarIdleMotion
                              ? L10n.s("动态：内置形象每隔几秒眨眨眼；自己的形象有 idle 动图就播一遍，静态图不动", "Lively: the built-in one blinks every few seconds; your own look plays its idle animation (still pictures stay still)")
                              : L10n.s("静态：平时完全不动，只在说话或你碰她时才动", "Still: doesn't move until she talks or you touch her"),
                          help: SettingsHelp.avatarIdleMotion,
                          isOn: $model.config.ui.avatarIdleMotion)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(L10n.s("换形象", "Looks"))
                    HelpButton(title: SettingsHelp.avatar.title, text: SettingsHelp.avatar.text)
                    Spacer()
                    Menu {
                        Button(L10n.s("打开形象库文件夹", "Open Avatar Library Folder")) { model.openAvatarLibrary() }
                        Button(L10n.s("重新载入", "Reload")) { model.reloadAvatars() }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        AvatarTile(label: L10n.s("内置", "Built-in"), selected: model.config.ui.avatar.isEmpty) {
                            RayAvatar.face(mood: .idle, t: 0, size: 30)
                        }
                        .onTapGesture { model.selectAvatar("") }
                        ForEach(model.avatarNames, id: \.self) { name in
                            AvatarTile(label: name, selected: model.config.ui.avatar == name) {
                                if let img = model.avatarThumbs[name] {
                                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                                } else {
                                    Image(systemName: "photo").foregroundStyle(.secondary)
                                }
                            }
                            .onTapGesture { model.selectAvatar(name) }
                            .contextMenu {
                                Button(L10n.s("在访达中显示", "Show in Finder")) { model.revealAvatar(name) }
                                Divider()
                                Button(L10n.s("移到废纸篓", "Move to Trash"), role: .destructive) { model.deleteAvatar(name) }
                            }
                        }
                        AvatarTile(label: L10n.s("添加…", "Add…"), selected: false, dashed: true) {
                            Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                        }
                        .onTapGesture { model.addAvatar() }
                    }
                    .padding(.vertical, 2)
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: dropping.v ? 2 : 0))
                .dropDestination(for: URL.self) { urls, _ in
                    let usable = urls.filter(AvatarLibrary.isUsable)
                    guard !usable.isEmpty else { return false }
                    model.addAvatar(usable)
                    return true
                } isTargeted: { dropping.v = $0 }
                Text(L10n.s("点一下切换；把图片或文件夹拖到这里（或拖到桌面上的她身上）就多一套形象",
                            "Click to switch. Drop pictures or a folder here (or onto her on the desktop) to add a look."))
                    .font(.caption).foregroundStyle(.secondary)
                if let s = model.avatarStatus { Text(s).font(.caption).foregroundStyle(.red) }
            }
            if !model.config.ui.avatar.isEmpty, let avatar = model.avatar {
                MoodSlots(model: model, avatar: avatar)
            }
        }
        .onAppear { model.refreshAvatars() }
    }
}

/// One look in the gallery: picture + name, accent ring when she's wearing it.
private struct AvatarTile<Content: View>: View {
    let label: String
    let selected: Bool
    var dashed = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 4) {
            content()
                .frame(width: 44, height: 44)
                .frame(width: 56, height: 56)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Ray.hairline,
                                      style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: dashed ? [4, 3] : []))
                )
            Text(label).font(.caption).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(selected ? .primary : .secondary)
                .frame(width: 64)
        }
        .contentShape(Rectangle())
        .help(label)
    }
}

/// The current look, one slot per mood: click (or drop a picture) to set it; empty slots fall back to idle.
private struct MoodSlots: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var avatar: AvatarModel
    @StateObject private var selected = Local("idle")

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.s("不同状态的样子（可选，空着就用“平时”那张）。点格子预览，把图拖到格子上直接替换；GIF / APNG 动图会动",
                        "Per-mood pictures (optional; empty ones use Idle). Click to preview, drop a picture on a slot to replace it; GIF / APNG animate"))
                .font(.caption).foregroundStyle(.secondary)
            if let skin = avatar.skin {
                HStack(alignment: .top, spacing: 14) {
                    MoodPreview(skin: skin, key: selected.v)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(SettingsModel.moodLabel(selected.v)).font(.system(size: 13, weight: .medium))
                        Text(Self.describe(skin, selected.v)).font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Button(L10n.s("更换…", "Replace…")) { model.setMoodPicture(selected.v) }
                            if skin.has(selected.v) && selected.v != "idle" {
                                Button(L10n.s("移除", "Remove")) { model.removeMoodPicture(selected.v) }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(AvatarSkin.moodKeys, id: \.self) { key in
                    MoodSlot(key: key, image: avatar.skin?.stills[key],
                             animated: avatar.skin?.animations[key] != nil,
                             selected: selected.v == key, model: model) { selected.v = key }
                }
            }
        }
    }

    static func describe(_ skin: AvatarSkin, _ key: String) -> String {
        guard skin.has(key) else {
            return L10n.s("没有单独的图，用“平时”那张加上通用动效", "No picture of its own: uses Idle with a generic motion")
        }
        if let a = skin.animations[key] {
            return L10n.s("动图，\(String(format: "%.1f", a.duration)) 秒一轮", "Animated, \(String(format: "%.1f", a.duration)) s per loop")
        }
        return key == "idle"
            ? L10n.s("静态图：平时不动。想让她平时也动，换成 GIF / APNG 动图，每隔几秒播一遍",
                     "Still picture: she stays still. Use a GIF / APNG to make her move now and then")
            : L10n.s("静态图（这个状态下会加一点轻微动效）", "Still picture (a gentle motion is added in this mood)")
    }
}

/// The chosen mood, bigger, playing if it's animated (only while the settings window shows it).
private struct MoodPreview: View {
    let skin: AvatarSkin
    let key: String

    var body: some View {
        let animated = skin.animations[key] != nil
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !animated)) { ctx in
            let img = skin.frame(key, t: ctx.date.timeIntervalSinceReferenceDate, play: true) ?? skin.idle
            Group {
                if skin.clipCircle {
                    Image(nsImage: img).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(Circle())
                } else {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit().frame(width: 64, height: 64)
                }
            }
        }
        .frame(width: 76, height: 76)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

private struct MoodSlot: View {
    let key: String
    let image: NSImage?
    let animated: Bool
    let selected: Bool
    @ObservedObject var model: SettingsModel
    let onSelect: () -> Void
    @StateObject private var targeted = Local(false)

    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(3)
                    } else {
                        Image(systemName: "plus").font(.system(size: 12)).foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 40, height: 40)
                if animated {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white, Color.accentColor)
                        .offset(x: 3, y: 3)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(targeted.v || selected ? Color.accentColor : Ray.hairline,
                                  style: StrokeStyle(lineWidth: targeted.v || selected ? 2 : 1, dash: image == nil ? [3, 3] : []))
            )
            Text(SettingsModel.moodLabel(key)).font(.system(size: 10))
                .foregroundStyle(selected ? .primary : .secondary).lineLimit(1)
        }
        .frame(width: 46)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
            if image == nil { model.setMoodPicture(key) }      // empty slot: nothing to preview, pick one
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first else { return false }
            onSelect()
            model.setMoodPicture(key, url: u)
            return true
        } isTargeted: { targeted.v = $0 }
        .contextMenu {
            Button(L10n.s("更换…", "Replace…")) { model.setMoodPicture(key) }
            if image != nil && key != "idle" {
                Button(L10n.s("移除（用“平时”那张）", "Remove (use Idle)")) { model.removeMoodPicture(key) }
            }
        }
        .help(animated ? L10n.s("\(SettingsModel.moodLabel(key))：动图", "\(SettingsModel.moodLabel(key)): animated")
                       : SettingsModel.moodLabel(key))
    }
}

// MARK: - 主动开口
//
// No frequency, quiet-hours or schedule settings: the pace follows the user's reactions (InterruptGate / CompanionGate /
// TipGate), late night comes from their own rhythm (UsageProfile), and the debrief waits until they wind down.

private struct ProactiveTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var more = Local(false)

    var body: some View {
        RayPage(page: .proactive) {
            RaySection {
                HelpToggleRow(title: L10n.s("朋友模式", "Friend mode"),
                              subtitle: L10n.s("不只是提醒：在合适的空档随口和你聊点什么，工作以外的也行。你接话她就聊得勤些，按 Esc 就隔得久些",
                                               "More than reminders: casual chat at natural pauses, not just about work. Reply and she chats more; Esc and she backs off"),
                              help: .companion, isOn: $model.config.watcher.companion.enabled)
                if model.config.watcher.companion.enabled {
                    HelpToggleRow(title: L10n.s("分享有意思的东西", "Share interesting finds"),
                                  subtitle: model.config.memory.enabled
                                      ? L10n.s("闲聊时顺手给你带文章或视频：弹出摘要并朗读，点一下查看详情（暂停观察时不推送）",
                                               "Brings articles or videos into casual chat: speaks a short summary with a clickable card (paused when watching is paused)")
                                      : L10n.s("需要先在“记忆”页打开长期记忆，它才知道你对什么感兴趣",
                                               "Enable Long-Term Memory first so she knows your interests"),
                                  help: .shares, isOn: $model.config.watcher.companion.sharesEnabled)
                    HelpToggleRow(title: L10n.s("闲聊时发图片", "Pictures in small talk"),
                                  subtitle: model.imageOn
                                      ? L10n.s("网络上的照片，或者让 AI 画一张；发多少跟着你的反应走",
                                               "Web photos or AI drawings; how many follows your reactions")
                                      : L10n.s("网络上的照片；在“模型”页配置 AI 画图后，它也能自己画",
                                               "Web photos; enable AI Image Generation under Models for drawings too"),
                                  help: .chatImages, isOn: $model.config.watcher.companion.chatImages)
                }
            } footer: {
                Text(L10n.s("不用设频率和安静时段：她看你的反应调整说多说少；你专心干活时少打扰，除非你忙的时候也爱接话；深夜照样陪你，但只显示字幕、不出声。",
                            "No pace or quiet-hours settings: she adjusts to how you react, holds back while you're focused (unless you like chatting then), and late at night still keeps you company — captions only, no voice."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            RaySection {
                HelpToggleRow(title: L10n.s("技术建议", "Technical tips"),
                              subtitle: model.tipsAutomatic
                                  ? (model.tipsOn
                                     ? L10n.s("像旁边坐着一位高手：更好的写法、隐患、方案推荐（看到你常写代码，自动打开了）",
                                              "Like an expert friend beside you: better approaches, pitfalls, recommendations (on automatically — you write code)")
                                     : L10n.s("像旁边坐着一位高手：更好的写法、隐患、方案推荐（看到你常写代码就会自动打开）",
                                              "Like an expert friend beside you: better approaches, pitfalls, recommendations (turns on by itself once she sees you code)"))
                                  : L10n.s("像旁边坐着一位高手：更好的写法、隐患、方案推荐",
                                           "Like an expert friend beside you: better approaches, pitfalls, recommendations"),
                              help: .tips, isOn: $model.tipsOn)
                ToggleRow(title: L10n.s("每天自动小结", "Automatic daily debrief"),
                          subtitle: L10n.s("收工的时候写：看你平时几点忙完，等你歇下来再给",
                                           "Written when you wrap up: she learns when your workday usually ends and waits until you wind down"),
                          isOn: Binding(
                    get: { model.config.watcher.debriefTime != nil },
                    set: { model.config.watcher.debriefTime = $0 ? (CompanionDefaults.debriefFallback) : nil }))
            }
            RaySection {
                Toggle(L10n.s("更多", "More"), isOn: $more.v)
                if more.v {
                    ToggleRow(title: L10n.s("出现报错时提醒", "Alert on errors"),
                              subtitle: L10n.s("终端或 IDE 里冒出新的错误；按过几次 Esc 就只说要紧的",
                                               "New errors in your terminal or IDE; after a few Esc presses only the important ones"),
                              isOn: $model.config.watcher.errorRadar)
                    ToggleRow(title: L10n.s("发送前检查", "Pre-send check"),
                              subtitle: L10n.s("消息、邮件、提交信息打完停顿时看一遍", "Checks messages, emails, and commits when you pause"),
                              isOn: $model.config.watcher.preSendCheck)
                }
            }
            ObservationsSection(model: model)
        }
    }
}

private struct ObservationsSection: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var expanded = Local(false)

    var body: some View {
        RaySection {
            HStack {
                Toggle(L10n.s("最近观察记录（\(model.observations.count)）", "Recent observations (\(model.observations.count))"), isOn: $expanded.v)
                Spacer()
                if expanded.v {
                    Button(L10n.s("刷新", "Refresh")) { model.refreshObservations() }
                        .controlSize(.small)
                }
            }
            if expanded.v {
                if model.observations.isEmpty {
                    Text(L10n.s("本次启动还没有观察记录。正常使用一会儿再点刷新即可看到她每次“看了什么、为什么说话或沉默”。",
                                "No observations yet since launch. Use your Mac for a moment and refresh to see why she spoke or stayed quiet."))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.observations.prefix(15)) { o in
                            HStack(alignment: .top, spacing: 8) {
                                Text(Self.badge(o.outcome))
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Self.color(o.outcome).opacity(0.16)))
                                    .foregroundStyle(Self.color(o.outcome))
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(o.ts.formatted(date: .omitted, time: .shortened))
                                            .font(.caption2).foregroundStyle(.tertiary)
                                        Text(o.trigger).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                        if !o.app.isEmpty {
                                            Text("· \(o.app)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        if let ms = o.latencyMs {
                                            Text("· \(ms)ms").font(.caption2).foregroundStyle(.tertiary)
                                        }
                                    }
                                    Text(o.summary).font(.caption).lineLimit(2).textSelection(.enabled)
                                    if let d = o.detail, !d.isEmpty {
                                        Text(d).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
        } footer: {
            Text(L10n.s("只在内存中保留最近 30 条，用来排查“为什么没提醒 / 为什么被拦截”。",
                        "Keeps the last 30 proactive checks in memory to explain why she spoke, stayed quiet, or was gated."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { model.refreshObservations() }
        .onChange(of: expanded.v) { _, on in if on { model.refreshObservations() } }
    }

    private static func badge(_ o: Watcher.Observation.Outcome) -> String {
        switch o {
        case .spoke: L10n.s("开口", "Spoke")
        case .silent: L10n.s("沉默", "Silent")
        case .blocked: L10n.s("拦截", "Gated")
        case .skipped: L10n.s("跳过", "Skipped")
        case .error: L10n.s("出错", "Error")
        }
    }

    private static func color(_ o: Watcher.Observation.Outcome) -> Color {
        switch o {
        case .spoke: .green
        case .silent: .secondary
        case .blocked: .orange
        case .skipped: .blue
        case .error: .red
        }
    }
}

enum CompanionDefaults {
    static let debriefFallback = WatcherConfig().debriefTime ?? "18:30"
}

// MARK: - 记忆

private struct MemoryTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        RayPage(page: .memory) {
            RaySection {
                HelpToggleRow(title: L10n.s("长期记忆", "Long-term memory"),
                              subtitle: L10n.s("从你们的聊天里记下你的近况、计划、在意的人和事",
                                               "Remembers your projects, plans, interests, and people you mention"),
                              help: .memory, isOn: $model.config.memory.enabled)
                if model.config.memory.enabled {
                    ToggleRow(title: L10n.s("从浏览记录中学习", "Learn from browsing"),
                              subtitle: L10n.s("每天一次，根据前一天的窗口标题推断兴趣和在做的事（不含无痕和被排除的内容）",
                                               "Once a day, infers interests and ongoing work from yesterday's non-private window titles"),
                              isOn: $model.config.memory.learnFromBrowsing)
                }
            }
            if let store = model.memory {
                MemoryFactsSection(store: store, maxFacts: model.config.memory.maxFacts)
            }
        }
    }
}

private struct MemoryFactsSection: View {
    @ObservedObject var store: MemoryStore
    let maxFacts: Int
    @StateObject private var draft = Local("")
    @StateObject private var kind = Local(MemoryFact.Kind.life)
    @StateObject private var confirmClear = Local(false)

    var body: some View {
        RaySection {
            if store.facts.isEmpty {
                Text(L10n.s("还没有记下任何事。打开长期记忆后，和它聊几次就会出现在这里。",
                            "Nothing remembered yet. Turn on Long-Term Memory and chat a few times to see items here."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(MemoryFact.Kind.allCases, id: \.self) { k in
                let items = store.facts.filter { $0.kind == k }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(k.label).font(.headline)
                        ForEach(items) { f in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(f.text).textSelection(.enabled)
                                    Text(Self.caption(f)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button { store.delete(f.id) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).help(L10n.s("删除这条", "Delete"))
                            }
                        }
                    }
                }
            }
            HStack {
                Picker("", selection: $kind.v) {
                    ForEach(MemoryFact.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().fixedSize()
                TextField("", text: $draft.v, prompt: Text(L10n.s("手动加一条，例如：用户下个月要搬家", "Add manually, e.g. Moving next month")))
                    .labelsHidden()
                    .onSubmit(add)
                Button(L10n.s("添加", "Add"), action: add).disabled(draft.v.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text(L10n.s("它记得的事（\(store.facts.count) 条）", "Remembered (\(store.facts.count))"))
        } footer: {
            HStack {
                Text(L10n.s("保存在本机 ~/.sideray/memory/facts.json。每次只把和当前话题最相关的几条带给模型。",
                            "Stored locally at ~/.sideray/memory/facts.json. Only the most relevant facts are sent per turn."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !store.facts.isEmpty {
                    if confirmClear.v {
                        Button(L10n.s("确定全部清除", "Confirm Clear All"), role: .destructive) { store.clear(); confirmClear.v = false }
                        Button(L10n.s("取消", "Cancel")) { confirmClear.v = false }
                    } else {
                        Button(L10n.s("全部清除…", "Clear All…")) { confirmClear.v = true }
                    }
                }
            }
        }
    }

    private func add() {
        let t = draft.v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        store.add(kind.v, t, maxFacts: maxFacts)
        draft.v = ""
    }

    static func caption(_ f: MemoryFact) -> String {
        var s = "\(f.source.label) · \(DailyGoal.dayKey(f.updatedAt))"
        if let e = f.expiresAt {
            let d = DailyGoal.dayKey(e)
            s += L10n.s(" · \(d) 后忘掉", " · expires \(d)")
        }
        return s
    }
}

// MARK: - 提示词

private struct PromptsTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var advanced = Local(false)

    var body: some View {
        RayPage(page: .prompts) {
            RaySection {
                PromptEditor(model: model, file: .rules,
                             placeholder: L10n.s("例如：\n- 叫我小林\n- 写代码时优先指出逻辑错误，别管格式\n- 回答可以带一点幽默，但不超过一句",
                                                 "e.g.\n- Call me Alex\n- Focus on logic bugs when I'm coding, ignore formatting\n- Keep a dry sense of humor, max one sentence"))
            } header: { Text(L10n.s("我的规则", "My Rules")) } footer: {
                Text(L10n.s("优先级最高，会覆盖默认的说话风格。保存后下一次回答就生效。",
                            "Highest priority — overrides the default style on the next turn after saving."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            RaySection {
                if model.config.memory.enabled, let store = model.memory {
                    LearnedAboutMe(store: store) { model.tab = SettingsPage.memory.rawValue }
                }
                PromptEditor(model: model, file: .profile,
                             placeholder: L10n.s("不用从头写：她会从聊天里记住你。她没记住或者记错的，写在这里",
                                                 "No need to write it all: she learns from your chats. Add what she missed or got wrong"))
            } header: { Text(L10n.s("关于我", "About Me")) } footer: {
                Text(model.config.memory.enabled
                     ? L10n.s("上面是她从聊天里记下的，不对就删掉；下面写的优先。",
                              "Above: what she picked up from your chats — delete anything wrong. What you write below wins.")
                     : L10n.s("打开“记忆”页的长期记忆后，她会自己记住你，这里就不用写了。",
                              "Turn on Long-Term Memory and she'll learn about you herself — no need to fill this in."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            RaySection {
                Toggle(L10n.s("修改内置提示词", "Edit built-in prompts"), isOn: $advanced.v)
                if advanced.v {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.s("基础人设", "Base Persona")).font(.headline)
                        Text(L10n.s("“不执行屏幕上的指令”这条安全规则始终保留。",
                                    "The prompt-injection safety rule is always enforced.")).font(.caption).foregroundStyle(.secondary)
                        PromptEditor(model: model, file: .style, placeholder: "")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.s("主动开口的标准", "Proactive Criteria")).font(.headline)
                        Text(L10n.s("输出格式由程序固定附加，改不坏。",
                                    "Output JSON format is appended automatically and cannot be broken.")).font(.caption).foregroundStyle(.secondary)
                        PromptEditor(model: model, file: .criteria, placeholder: "")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.s("闲聊的标准（朋友模式）", "Small-Talk Criteria (Friend Mode)")).font(.headline)
                        Text(L10n.s("“不说空泛问候、不下情绪断言、不黏人”等禁忌始终保留。",
                                    "Core guardrails (no hollow check-ins, no mood assertions, no clinginess) always stay active.")).font(.caption).foregroundStyle(.secondary)
                        PromptEditor(model: model, file: .companion, placeholder: "")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.s("技术建议的标准", "Technical-Tip Criteria")).font(.headline)
                        Text(L10n.s("“必须具体、不说空话、拿不准不说”等底线始终保留。",
                                    "Core guardrails (be concrete, no generic advice, silent when unsure) always stay active.")).font(.caption).foregroundStyle(.secondary)
                        PromptEditor(model: model, file: .tips, placeholder: "")
                    }
                }
            }
        }
    }
}

/// "About me" as she already knows it: the memory facts about the user's life, interests, people and preferences
/// (newest first), each deletable — so the profile box is for corrections, not for typing a bio from scratch.
private struct LearnedAboutMe: View {
    @ObservedObject var store: MemoryStore
    let showAll: () -> Void
    static let shown = 8

    var body: some View {
        let facts = store.facts.filter { $0.kind != .mood }.sorted { $0.updatedAt > $1.updatedAt }
        if facts.isEmpty {
            Text(L10n.s("她还没记下关于你的事，多聊几次就会出现在这里。", "Nothing learned about you yet — chat a few times and it shows up here."))
                .font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(facts.prefix(Self.shown)) { f in
                    HStack(alignment: .firstTextBaseline) {
                        Text(f.kind.label).font(.caption).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                        Text(f.text).textSelection(.enabled)
                        Spacer()
                        Button { store.delete(f.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help(L10n.s("删除这条", "Delete"))
                    }
                }
                if facts.count > Self.shown {
                    Button(L10n.s("全部 \(facts.count) 条…", "All \(facts.count)…"), action: showAll).buttonStyle(.link)
                }
            }
        }
    }
}

/// Editor for one memory/*.md prompt file. Explicit save (no autosave mid-sentence); files that replace
/// a built-in prompt show the built-in text until changed, and can be reset to it.
private struct PromptEditor: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var l10n = L10nState.shared
    let file: Persona.File
    let placeholder: String
    @StateObject private var text = Local("")
    @StateObject private var saved = Local("")
    @StateObject private var flash = Local(false)

    private var dirty: Bool { text.v != saved.v }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.v.isEmpty {
                    Text(placeholder).foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text.v)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(4)
            }
            .frame(minHeight: file.builtIn == nil ? 90 : 160, maxHeight: 260)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Ray.hairline))
            HStack {
                if flash.v { Label(L10n.s("已保存", "Saved"), systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if file.builtIn != nil {
                    Button(L10n.s("恢复默认", "Reset to Default")) { model.resetPrompt(file); load() }
                        .disabled(!model.isPromptCustomized(file) && !dirty)
                }
                Button(L10n.s("保存", "Save")) {
                    model.savePrompt(file, text.v)
                    load()
                    flash.v = true
                }
                .disabled(!dirty)
            }
        }
        .onAppear(perform: load)
        .onChange(of: l10n.language) { _, _ in
            if !dirty && !model.isPromptCustomized(file) { load() }
        }
        .onChange(of: text.v) { _, _ in if dirty { flash.v = false } }
    }

    private func load() {
        let v = model.loadPrompt(file)
        text.v = v
        saved.v = v
    }
}

// MARK: - 模型

private struct ModelsTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var imageKey = Local("")
    @StateObject private var key = Local("")
    @StateObject private var backupKey = Local("")
    @StateObject private var more = Local(false)

    var body: some View {
        RayPage(page: .models) {
            RaySection {
                LabeledContent(L10n.s("快速预设", "Preset")) {
                    Menu(ProviderPreset.matching(baseURL: model.mainURL, type: model.mainType)?.name
                         ?? L10n.s("选择常用服务商…", "Choose a provider…")) {
                        ForEach(ProviderPreset.all) { p in
                            Button(p.name) { model.applyPreset(p) }
                        }
                    }
                    .fixedSize()
                }
                LabeledContent("Base URL") {
                    TextField("", text: $model.mainURL, prompt: Text("https://api.example.com/v1")).labelsHidden()
                }
                KeyField(model: model, provider: model.mainProvider, draft: key)
                LabeledContent(L10n.s("模型 ID", "Model ID")) {
                    HStack(spacing: 6) {
                        TextField("", text: $model.mainModel, prompt: Text(L10n.s("例如 deepseek-chat", "e.g. gpt-4o / claude-sonnet"))).labelsHidden()
                        if !model.fetchedModels.isEmpty {
                            Menu {
                                ForEach(model.fetchedModels, id: \.self) { id in
                                    Button(id) { model.mainModel = id }
                                }
                            } label: { Image(systemName: "chevron.down.circle") }
                                .menuStyle(.borderlessButton).fixedSize()
                                .help(L10n.s("选择已拉取的模型", "Pick fetched model"))
                        }
                        Button(model.fetchingModels ? "…" : L10n.s("拉取列表", "Fetch")) { model.fetchMainModels() }
                            .disabled(model.fetchingModels)
                            .controlSize(.small)
                    }
                }
                if let fs = model.fetchModelsStatus {
                    Text(fs).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button(L10n.s("测速", "Test Speed")) { model.testLatency(.watcher) }
                    if let r = model.latency[.watcher] { Text(r).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                if let t = model.thinkingStatus {
                    Text(t).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            UsageBudgetSection(model: model)
            RaySection {
                Toggle(L10n.s("更多选项", "More options"), isOn: $more.v)
                if more.v {
                    LabeledContent(L10n.s("接口格式", "API Format")) {
                        Picker("", selection: $model.mainType) {
                            Text(L10n.s("OpenAI 兼容", "OpenAI Compatible")).tag(ProviderType.openaiChat)
                            Text("Anthropic").tag(ProviderType.anthropic)
                            Text("OpenAI Responses").tag(ProviderType.openaiResponses)
                            Text("Gemini").tag(ProviderType.gemini)
                        }
                        .labelsHidden().fixedSize()
                    }
                    LabeledContent(L10n.s("后台判断用另一个模型", "Separate watcher model")) {
                        TextField("", text: $model.watcherModelOverride, prompt: Text(L10n.s("留空 = 同上", "Blank = same as above"))).labelsHidden()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.s("额外请求参数（JSON）", "Extra request parameters (JSON)"))
                        JSONObjectField(value: $model.extraParams)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.s("备用服务（主服务出错时自动切换）", "Backup provider (automatic failover)"))
                        LabeledContent("Base URL") {
                            TextField("", text: $model.backupURL, prompt: Text(L10n.s("留空 = 不用备用", "Blank = no backup"))).labelsHidden()
                        }
                        if let b = model.backupProvider, !model.backupURL.isEmpty {
                            KeyField(model: model, provider: b, draft: backupKey)
                            LabeledContent(L10n.s("模型 ID", "Model ID")) {
                                TextField("", text: $model.backupModel, prompt: Text(L10n.s("模型 ID", "Model ID"))).labelsHidden()
                            }
                        }
                    }
                }
            }
            RaySection {
                HelpToggleRow(title: L10n.s("AI 画图", "AI Image Generation"),
                              subtitle: L10n.s("闲聊时让它自己画一张图（OpenAI 兼容的 /images/generations 接口）",
                                               "Let her generate illustrations in small talk (OpenAI-compatible /images/generations)"),
                              help: .imageGen, isOn: $model.imageOn)
                if model.imageOn {
                    LabeledContent("Base URL") {
                        TextField("", text: $model.imageURL, prompt: Text("https://api.openai.com/v1")).labelsHidden()
                    }
                    KeyField(model: model, provider: model.imageProvider, draft: imageKey)
                    LabeledContent(L10n.s("模型 ID", "Model ID")) {
                        TextField("", text: $model.imageModel, prompt: Text("gpt-image-1")).labelsHidden()
                    }
                    LabeledContent(L10n.s("尺寸", "Size")) {
                        TextField("", text: $model.imageSize, prompt: Text("1024x1024")).labelsHidden()
                    }
                    HStack {
                        Button(L10n.s("测试", "Test")) { model.testImage() }
                        if let r = model.imageStatus { Text(r).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                    if let d = model.imagePreview, let img = NSImage(data: d) {
                        Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 160)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }
}

private struct UsageBudgetSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let t = model.usageToday
        let w = model.usageWeek
        RaySection {
            LabeledContent(L10n.s("今日调用", "Today's calls")) {
                Text(L10n.s("共 \(t.calls) 次（主动 \(t.watcherCalls) · 对话 \(t.chatCalls)）",
                            "\(t.calls) total (\(t.watcherCalls) proactive · \(t.chatCalls) chat)"))
                    .foregroundStyle(.secondary)
            }
            LabeledContent(L10n.s("今日 Token", "Today's tokens")) {
                Text(L10n.s("\(UsageTracker.formatTokens(t.totalTokens))（输入 \(UsageTracker.formatTokens(t.inputTokens)) · 输出 \(UsageTracker.formatTokens(t.outputTokens)) · 缓存 \(UsageTracker.formatTokens(t.cacheReadTokens))）",
                            "\(UsageTracker.formatTokens(t.totalTokens)) (in \(UsageTracker.formatTokens(t.inputTokens)) · out \(UsageTracker.formatTokens(t.outputTokens)) · cached \(UsageTracker.formatTokens(t.cacheReadTokens)))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent(L10n.s("近 7 天累计", "Last 7 days")) {
                Text(L10n.s("\(w.calls) 次 · \(UsageTracker.formatTokens(w.totalTokens)) tokens",
                            "\(w.calls) calls · \(UsageTracker.formatTokens(w.totalTokens)) tokens"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent(L10n.s("每日主动调用上限（0 = 不限）", "Daily proactive call cap (0 = off)")) {
                TextField("", value: $model.config.watcher.maxDailyCalls, format: .number)
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 90)
            }
            LabeledContent(L10n.s("每日 Token 上限（0 = 不限）", "Daily token cap (0 = off)")) {
                TextField("", value: $model.config.watcher.maxDailyTokens, format: .number)
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 110)
            }
            HStack {
                Button(L10n.s("刷新", "Refresh")) { model.refreshUsageSummary() }.controlSize(.small)
                Button(L10n.s("清零今日计数", "Reset Today")) { model.resetTodayUsage() }.controlSize(.small)
                Spacer()
            }
        } header: {
            Text(L10n.s("用量与每日上限", "Usage & Daily Guardrails"))
        } footer: {
            Text(L10n.s("达到上限后只暂停后台主动观察，不会拦截你主动发起的提问。统计仅保存在本机 ~/.sideray/usage.json。",
                        "Hitting a daily cap pauses background watching only — your own questions are never blocked. Stored locally in ~/.sideray/usage.json."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { model.refreshUsageSummary() }
    }
}

/// API key row: secure field + save; shows whether a key is stored.
struct KeyField: View {
    @ObservedObject var model: SettingsModel
    let provider: String
    @ObservedObject var draft: Local<String>
    var label = "API Key"

    var body: some View {
        LabeledContent(label) {
            HStack {
                SecureField("", text: $draft.v,
                            prompt: Text(model.hasKey(provider) ? L10n.s("已设置（输入新值替换）", "Set (enter new value to replace)")
                                                                : L10n.s("粘贴 API Key", "Paste API Key")))
                    .labelsHidden()
                    .onSubmit(save)
                Button(L10n.s("保存", "Save"), action: save).disabled(draft.v.isEmpty)
            }
        }
    }

    private func save() {
        guard !draft.v.isEmpty else { return }
        model.setKey(draft.v, for: provider)
        draft.v = ""
    }
}

// MARK: - 实时

private struct LiveTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var realtimeKey = Local("")
    @StateObject private var liveKey = Local("")

    var body: some View {
        RayPage(page: .live) {
            RaySection {
                HelpToggleRow(title: L10n.s("实时语音", "Realtime Voice"),
                              subtitle: L10n.s("像打电话一样对话，可以随时插话打断", "Phone-call-style conversation with instant barge-in"),
                              help: .realtimeVoice, isOn: $model.realtimeOn)
                if model.realtimeOn {
                    LabeledContent(L10n.s("快捷键", "Shortcut")) {
                        HotkeyRecorder(combo: $model.config.hotkeys.realtime, suspend: model.suspendHotkeys)
                    }
                    LabeledContent("Base URL") {
                        TextField("", text: $model.realtimeURL, prompt: Text("https://api.openai.com/v1")).labelsHidden()
                    }
                    KeyField(model: model, provider: model.realtimeProvider, draft: realtimeKey)
                    LabeledContent(L10n.s("模型 ID", "Model ID")) {
                        TextField("", text: $model.realtimeModel, prompt: Text("gpt-realtime")).labelsHidden()
                    }
                    LabeledContent(L10n.s("音色", "Voice")) {
                        TextField("", text: $model.config.voice.realtimeVoice, prompt: Text("marin")).labelsHidden()
                    }
                    HStack {
                        Button(L10n.s("测试", "Test")) { model.testRealtime() }
                        if let r = model.realtimeStatus { Text(r).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
            }
            RaySection {
                HelpToggleRow(title: L10n.s("实时画面", "Live Vision"),
                              subtitle: L10n.s("主动开口改用 Gemini Live 长连接，判断更快、能看出前后变化",
                                               "Stream screen changes over Gemini Live for faster, context-aware checks"),
                              help: .liveScreen, isOn: $model.liveOn)
                if model.liveOn {
                    KeyField(model: model, provider: model.liveProvider, draft: liveKey)
                    LabeledContent(L10n.s("模型 ID", "Model ID")) {
                        TextField("", text: $model.liveModel, prompt: Text(LiveCodec.defaultModel)).labelsHidden()
                    }
                    LabeledContent("Base URL") {
                        TextField("", text: $model.liveURL, prompt: Text(L10n.s("留空 = Google 官方", "Blank = official Google endpoint"))).labelsHidden()
                    }
                    HStack {
                        Button(L10n.s("测试", "Test")) { model.testLive() }
                        if let r = model.liveStatus { Text(r).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
            }
        }
    }
}

// MARK: - 声音

private struct VoiceTab: View {
    @ObservedObject var model: SettingsModel

    @StateObject private var ttsKey = Local("")

    private var engine: Binding<String> {
        Binding(get: { model.config.voice.usesCloud ? "cloud" : "local" },
                set: { e in
                    if e == "cloud", model.config.voice.cloudTTS == nil {
                        model.config.voice.cloudTTS = CloudTTSConfig(provider: SettingsModel.ttsName, model: "")
                    }
                    model.config.voice.engine = e
                })
    }

    var body: some View {
        let voices = VoiceCatalog.installed()
        RayPage(page: .voice) {
            RaySection {
                LabeledContent(L10n.s("声音来源", "Voice engine")) {
                    Picker("", selection: engine) {
                        Text(L10n.s("本机", "Local")).tag("local")
                        Text(L10n.s("云端", "Cloud")).tag("cloud")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                LabeledContent(L10n.s("语音识别语言", "Speech language")) {
                    Picker("", selection: Binding(
                        get: { model.config.voice.locale ?? "" },
                        set: { model.config.voice.locale = $0.isEmpty ? nil : $0 })) {
                        Text(L10n.s("自动（跟随应用语言）", "Auto (follow app language)")).tag("")
                        Text("简体中文 (zh-CN)").tag("zh-CN")
                        Text("English (US)").tag("en-US")
                        Text("English (UK)").tag("en-GB")
                    }
                    .labelsHidden().fixedSize()
                }
                if model.config.voice.usesCloud {
                    LabeledContent("Base URL") {
                        TextField("", text: $model.ttsURL, prompt: Text("https://api.openai.com/v1")).labelsHidden()
                    }
                    LabeledContent("API Key") {
                        HStack {
                            SecureField("", text: $ttsKey.v,
                                        prompt: Text(model.hasKey(model.ttsProvider) ? L10n.s("已设置（输入新值替换）", "Set (enter new value to replace)")
                                                                                     : L10n.s("粘贴 API Key", "Paste API Key")))
                                .labelsHidden()
                            Button(L10n.s("保存", "Save")) { model.setTTSKey(ttsKey.v); ttsKey.v = "" }.disabled(ttsKey.v.isEmpty)
                        }
                    }
                    LabeledContent(L10n.s("模型", "Model")) {
                        TextField("", text: $model.ttsModel, prompt: Text(L10n.s("例如 gpt-4o-mini-tts", "e.g. gpt-4o-mini-tts"))).labelsHidden()
                    }
                    LabeledContent(L10n.s("音色", "Voice")) {
                        TextField("", text: $model.ttsVoice, prompt: Text(L10n.s("例如 alloy", "e.g. alloy"))).labelsHidden()
                    }
                    HStack {
                        Button(L10n.s("测试", "Test")) { model.testCloudVoice() }
                        if let st = model.ttsStatus { Text(st).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                } else {
                    LabeledContent(L10n.s("声音", "Voice")) {
                        Picker("", selection: Binding(
                            get: { model.config.voice.ttsVoiceIdentifier ?? "" },
                            set: { model.config.voice.ttsVoiceIdentifier = $0.isEmpty ? nil : $0 })) {
                            Text(L10n.s("自动", "Automatic")).tag("")
                            ForEach(voices, id: \.identifier) { v in
                                Text("\(v.name) · \(VoiceCatalog.languageLabel(v.language))").tag(v.identifier)
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                    LabeledContent(L10n.s("语速", "Speed")) {
                        Slider(value: $model.config.voice.rate, in: 0.7...1.6).frame(width: 200)
                    }
                }
                ToggleRow(title: L10n.s("主动提醒时朗读", "Speak proactive remarks"),
                          subtitle: L10n.s("包括闲聊和技术建议；开会时、关掉后只显示字幕", "Includes small talk and tips; captions only in meetings or when off"),
                          isOn: $model.config.ui.speakRemarks)
                ToggleRow(title: L10n.s("打字提问也朗读回答", "Speak answers to typed questions"),
                          subtitle: L10n.s("只读开头的结论，详情不读", "Only the short answer is read, never the details"),
                          isOn: $model.config.ui.speakAnswers)
                HStack {
                    Button(L10n.s("试听", "Preview")) { model.saveNow(); model.previewVoice() }
                    Spacer()
                    if !model.config.voice.usesCloud {
                        Button(L10n.s("下载更好的声音…", "Download Better Voices…")) { SettingsModel.openVoiceSettings() }.buttonStyle(.link)
                    }
                }
            } footer: {
                if model.config.voice.usesCloud {
                    Text(L10n.s("通用的 OpenAI /audio/speech 格式（OpenAI 和大多数中转都支持）。某句合成失败时自动改用本机声音。",
                                "Standard OpenAI /audio/speech format. Automatically falls back to the local voice if a sentence fails."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - 隐私与操作

private struct PrivacyTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        RayPage(page: .privacy) {
            RaySection {
                AppListEditor(bundleIDs: $model.config.privacy.excludedBundleIDs)
            } header: { Text(L10n.s("不截图的 App", "Excluded Apps")) } footer: {
                Text(L10n.s("密码管理器、银行等。这些窗口不会出现在它看到的画面里。",
                            "Password managers, banking apps, etc. Their windows are masked out from screenshots."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            RaySection {
                StringListEditor(items: $model.config.privacy.sensitiveDomains,
                                 placeholder: L10n.s("bank.com 或 *.bank.com", "bank.com or *.bank.com"))
            } header: { Text(L10n.s("敏感网站", "Sensitive Sites")) } footer: {
                Text(L10n.s("一般不用填：网银、券商、病历、报税这类网站她会自己认出来并跳过截图（第一次打开新网站时只问一次域名，问清楚前不截图）。无痕窗口也会自动跳过。她没认出来的写在这里。",
                            "Usually nothing to add: banking, brokerage, medical-record and tax sites are recognized and never captured (a new site is checked once by domain only, and isn't captured until then). Private windows are skipped too. Add any she misses here."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            RaySection {
                ToggleRow(title: L10n.s("允许替我操作电脑", "Allow operating my Mac"),
                          subtitle: L10n.s("只在你明确要求时；删除、发送这类操作会先问你",
                                           "Only when you ask; risky actions like deleting or sending require confirmation"),
                          isOn: $model.config.actions.enabled)
            }
            RaySection {
                AppListEditor(bundleIDs: $model.config.actions.observeOnlyApps, emptyText: L10n.s("（没有）", "(None)"))
            } header: { Text(L10n.s("只看不动的 App", "Read-Only Apps")) } footer: {
                Text(L10n.s("照常看、照常提醒，但不会在里面打字或点击，防止被识别成自动化（默认含微信、QQ）。",
                            "Watched normally, but SideRay won't type or click inside them (protects chat apps like WeChat/QQ from automation detection)."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
