import SwiftUI

enum SettingsPage: Int, CaseIterable, Identifiable {
    case general, proactive, prompts, memory, models, live, voice, privacy
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: L10n.s("通用", "General")
        case .proactive: L10n.s("主动开口", "Proactive")
        case .prompts: L10n.s("提示词", "Prompts")
        case .memory: L10n.s("记忆", "Memory")
        case .models: L10n.s("模型", "Models")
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
                LabeledContent(L10n.s("语音提问", "Voice question")) { Text(L10n.s("按住右 ⌥ 说话", "Hold right ⌥ to talk")).foregroundStyle(.secondary) }
            }
            RaySection(L10n.s("工具", "Tools")) {
                LabeledContent(L10n.s("今日小结", "Daily debrief")) { Button(L10n.s("生成", "Generate")) { model.actions.debrief() } }
                LabeledContent(L10n.s("复盘最近 7 天的主动发言", "Review last 7 days of remarks")) { Button(L10n.s("开始…", "Start…")) { model.actions.review() } }
                LabeledContent(L10n.s("权限", "Permissions")) { Button(L10n.s("检查…", "Check…")) { model.actions.permissions() } }
                LabeledContent(L10n.s("更多设置", "Advanced config")) { Button(L10n.s("打开配置文件", "Open config.json")) { model.openConfigFile() } }
            }
        }
    }
}

/// 形象：桌面上显示与否、用内置的还是自己的图。
private struct AvatarSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        RaySection(L10n.s("形象", "Avatar")) {
            ToggleRow(title: L10n.s("在桌面上显示她", "Show her on desktop"),
                      subtitle: L10n.s("屏幕边上的小形象：平时静止不动，说话时才动；点一下打开聊天，可以拖到任何位置",
                                       "Small figure at the screen edge: still when idle, animates while active. Click to chat, drag anywhere."),
                      isOn: $model.config.ui.showAvatar)
            HStack(spacing: 12) {
                if let avatar = model.avatar { AvatarPreview(avatar: avatar) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(model.config.ui.customAvatar ? L10n.s("你的图片", "Custom image") : L10n.s("内置形象", "Built-in"))
                        HelpButton(title: SettingsHelp.avatar.title, text: SettingsHelp.avatar.text)
                    }
                    if let s = model.avatarStatus { Text(s).font(.caption).foregroundStyle(.red) }
                }
                Spacer()
                Button(L10n.s("选择图片…", "Choose Image…")) { model.chooseAvatarImage() }
                Menu {
                    Button(L10n.s("打开形象文件夹", "Open Avatar Folder")) { model.openAvatarFolder() }
                    if model.config.ui.customAvatar {
                        Button(L10n.s("重新载入", "Reload")) { model.useCustomAvatar(true) }
                        Button(L10n.s("恢复内置形象", "Reset to Built-in Orb")) { model.useCustomAvatar(false) }
                    } else {
                        Button(L10n.s("使用文件夹里的图片", "Use Images in Folder")) { model.useCustomAvatar(true) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
        }
    }
}

private struct AvatarPreview: View {
    @ObservedObject var avatar: AvatarModel
    var body: some View {
        RayAvatar.face(mood: .idle, t: 0, size: 40, skin: avatar.skin).frame(width: 52, height: 52)
    }
}

// MARK: - 主动开口

private struct ProactiveTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var goalSaved = Local(false)

    private var note: String {
        switch model.frequency {
        case .active: L10n.s("可说可不说的也会说，最多每分钟一次", "Includes minor tips, up to once per minute")
        case .balanced: L10n.s("值得现在说的才说，最多每 3 分钟一次", "Speaks up when worth it, at most every 3 minutes")
        case .quiet: L10n.s("只说不说就会出问题的事", "Only urgent issues that would cause immediate trouble")
        }
    }

    private enum CompanionPace { case few, normal, more, custom }

    private var companionPace: Binding<CompanionPace> {
        Binding(
            get: {
                let c = model.config.watcher.companion
                switch (c.minGapMinutes, c.maxPerDay) {
                case (60, 3): return .few
                case (30, 6): return .normal
                case (20, 10): return .more
                default: return .custom
                }
            },
            set: { pace in
                switch pace {
                case .few: model.config.watcher.companion.minGapMinutes = 60; model.config.watcher.companion.maxPerDay = 3
                case .normal: model.config.watcher.companion.minGapMinutes = 30; model.config.watcher.companion.maxPerDay = 6
                case .more: model.config.watcher.companion.minGapMinutes = 20; model.config.watcher.companion.maxPerDay = 10
                case .custom: break
                }
            })
    }

    private var companionNote: String {
        let c = model.config.watcher.companion
        var s = L10n.s("至少隔 \(Int(c.minGapMinutes)) 分钟，每天最多 \(c.maxPerDay) 次；你不理它就自动隔得更久",
                       "At least \(Int(c.minGapMinutes)) min apart, max \(c.maxPerDay)/day; backs off if ignored")
        if let a = c.quietStart, let b = c.quietEnd {
            s += L10n.s("；\(a)–\(b) 不闲聊", "; quiet \(a)–\(b)")
        }
        return s
    }

    var body: some View {
        RayPage(page: .proactive) {
            RaySection {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(L10n.s("开口频率", "Frequency")) {
                        Picker("", selection: $model.frequency) {
                            Text(L10n.s("积极", "Active")).tag(SettingsModel.Frequency.active)
                            Text(L10n.s("适中", "Balanced")).tag(SettingsModel.Frequency.balanced)
                            Text(L10n.s("安静", "Quiet")).tag(SettingsModel.Frequency.quiet)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                ToggleRow(title: L10n.s("出现报错时提醒", "Alert on errors"),
                          subtitle: L10n.s("终端或 IDE 里冒出新的错误", "New errors appearing in your terminal or IDE"),
                          isOn: $model.config.watcher.errorRadar)
                ToggleRow(title: L10n.s("发送前检查", "Pre-send check"),
                          subtitle: L10n.s("消息、邮件、提交信息打完停顿时看一遍", "Checks messages, emails, and commits when you pause"),
                          isOn: $model.config.watcher.preSendCheck)
                ToggleRow(title: L10n.s("全屏或打字时保持安静", "Stay quiet in fullscreen or while typing"),
                          subtitle: L10n.s("紧急的除外", "Except urgent alerts"),
                          isOn: Binding(
                    get: { model.config.interrupt.quietWhenFullscreen && model.config.interrupt.quietWhenTyping },
                    set: { model.config.interrupt.quietWhenFullscreen = $0; model.config.interrupt.quietWhenTyping = $0 }))
                ToggleRow(title: L10n.s("每天自动小结", "Automatic daily debrief"),
                          subtitle: L10n.s("\(model.config.watcher.debriefTime ?? "18:30") 之后生成",
                                           "Generated after \(model.config.watcher.debriefTime ?? "18:30")"),
                          isOn: Binding(
                    get: { model.config.watcher.debriefTime != nil },
                    set: { model.config.watcher.debriefTime = $0 ? "18:30" : nil }))
            }
            RaySection {
                HelpToggleRow(title: L10n.s("朋友模式", "Friend mode"),
                              subtitle: L10n.s("不只是提醒：在合适的空档随口和你聊一句",
                                               "More than reminders: occasional casual remarks at natural pauses"),
                              help: .companion, isOn: $model.config.watcher.companion.enabled)
                if model.config.watcher.companion.enabled {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent(L10n.s("闲聊频率", "Small-talk pace")) {
                            Picker("", selection: companionPace) {
                                Text(L10n.s("少", "Less")).tag(CompanionPace.few)
                                Text(L10n.s("适中", "Normal")).tag(CompanionPace.normal)
                                Text(L10n.s("多", "More")).tag(CompanionPace.more)
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                        }
                        Text(companionNote).font(.caption).foregroundStyle(.secondary)
                    }
                    HelpToggleRow(title: L10n.s("分享有意思的东西", "Share interesting finds"),
                                  subtitle: model.config.memory.enabled
                                      ? L10n.s("偶尔把和你兴趣有关的文章、视频放进菜单栏，不弹出打扰",
                                               "Occasionally leaves articles or videos in the menu bar — no popups")
                                      : L10n.s("需要先在“记忆”页打开长期记忆，它才知道你对什么感兴趣",
                                               "Enable Long-Term Memory first so she knows your interests"),
                                  help: .shares, isOn: $model.config.watcher.companion.sharesEnabled)
                    HelpToggleRow(title: L10n.s("闲聊时发图片", "Pictures in small talk"),
                                  subtitle: model.imageOn
                                      ? L10n.s("网络上的照片，或者让 AI 画一张；每天最多 \(model.config.watcher.companion.imagesPerDay) 张",
                                               "Web photos or AI drawings; up to \(model.config.watcher.companion.imagesPerDay)/day")
                                      : L10n.s("网络上的照片；在“模型”页配置 AI 画图后，它也能自己画",
                                               "Web photos; enable AI Image Generation under Models for drawings too"),
                                  help: .chatImages, isOn: $model.config.watcher.companion.chatImages)
                }
            }
            RaySection {
                TextEditor(text: $model.todayGoal)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 44, maxHeight: 80)
                HStack {
                    if goalSaved.v { Label(L10n.s("已保存", "Saved"), systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button(L10n.s("保存", "Save")) { model.saveGoal(); goalSaved.v = true }
                }
            } header: { Text(L10n.s("今天的目标", "Today's Goal")) } footer: {
                Text(L10n.s("写下目标后，你明显跑偏一段时间时它会提醒你。",
                            "Once set, she'll nudge you if you drift away from it for a while."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .onChange(of: model.todayGoal) { _, _ in goalSaved.v = false }
        }
        .onAppear { model.loadGoal() }
    }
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
                PromptEditor(model: model, file: .profile,
                             placeholder: L10n.s("例如：职业是……，最近在忙……；长期目标是……；容易分心刷视频",
                                                 "e.g. Role, current projects, long-term goals, common distractions"))
            } header: { Text(L10n.s("关于我", "About Me")) }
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
                LabeledContent("Base URL") {
                    TextField("", text: $model.mainURL, prompt: Text("https://api.example.com/v1")).labelsHidden()
                }
                KeyField(model: model, provider: model.mainProvider, draft: key)
                LabeledContent(L10n.s("模型 ID", "Model ID")) {
                    TextField("", text: $model.mainModel, prompt: Text(L10n.s("例如 deepseek-chat", "e.g. gpt-4o / claude-sonnet"))).labelsHidden()
                }
                ToggleRow(title: L10n.s("后台判断关闭思考", "Disable thinking for watcher"),
                          subtitle: L10n.s("主动开口更快；对话不受影响", "Faster proactive checks; chat is unaffected"),
                          isOn: $model.watcherThinkingOff)
                HStack {
                    Button(L10n.s("测速", "Test Speed")) { model.testLatency(.watcher) }
                    if let r = model.latency[.watcher] { Text(r).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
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

/// API key row: secure field + save; shows whether a key is stored.
private struct KeyField: View {
    @ObservedObject var model: SettingsModel
    let provider: String
    @ObservedObject var draft: Local<String>

    var body: some View {
        LabeledContent("API Key") {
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
                          subtitle: L10n.s("关掉后只显示字幕", "When off, captions only"),
                          isOn: $model.config.ui.speakRemarks)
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
                Text(L10n.s("打开这些网站时跳过截图。无痕窗口会自动跳过。",
                            "Screenshots are skipped on these domains. Private/incognito windows are skipped automatically."))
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
