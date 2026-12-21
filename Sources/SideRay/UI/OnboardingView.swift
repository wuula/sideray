import AppKit
import SwiftUI

@MainActor
final class PermissionsModel: ObservableObject {
    @Published var granted: [PermissionKind: Bool] = [:]
    /// Screen recording grants only apply after relaunch; remember we asked so we can offer it.
    @Published var screenRequested = false
    @Published var step: Int = 0   // 0 = permissions, 1 = model setup

    // Model setup fields (Step 2)
    @Published var presetID: String = "openai"
    @Published var baseURL: String = "https://api.openai.com/v1"
    @Published var apiKey: String = ""
    @Published var modelID: String = "gpt-4o-mini"
    @Published var providerType: ProviderType = .openaiResponses
    @Published var fetchedModels: [String] = []
    @Published var fetchingModels = false
    @Published var testStatus: String?
    @Published var testOK = false
    @Published var testing = false

    private weak var configStore: ConfigStore?

    init(configStore: ConfigStore? = nil) {
        self.configStore = configStore
        refresh()
        loadCurrentModel()
        if Permissions.allRequiredGranted && !Self.hasUsableModel(configStore?.config) {
            step = 1
        }
    }

    func refresh() {
        for kind in PermissionKind.allCases { granted[kind] = Permissions.isGranted(kind) }
    }

    static func hasUsableModel(_ cfg: SideRayConfig?) -> Bool {
        guard let cfg else { return false }
        let name = cfg.roles.chat.provider
        guard let pc = cfg.providers[name] else { return false }
        let model = cfg.roles.chat.model.isEmpty ? (pc.model ?? "") : cfg.roles.chat.model
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if pc.type == .openaiChat {
            // Local endpoints (localhost / 127.0.0.1) need no API key; remote endpoints do.
            let host = pc.baseURL.flatMap { URL(string: $0)?.host?.lowercased() } ?? ""
            if host == "localhost" || host == "127.0.0.1" { return true }
            return KeyStore.hasKey(for: name)
        }
        return KeyStore.hasKey(for: name)
    }

    private func loadCurrentModel() {
        guard let cfg = configStore?.config else { return }
        let pName = cfg.roles.chat.provider
        if let pc = cfg.providers[pName] {
            providerType = pc.type
            baseURL = pc.baseURL ?? ProviderPreset.matching(baseURL: nil, type: pc.type)?.baseURL ?? ""
            modelID = cfg.roles.chat.model.isEmpty ? (pc.model ?? "") : cfg.roles.chat.model
            if let preset = ProviderPreset.matching(baseURL: baseURL, type: pc.type) {
                presetID = preset.id
            } else {
                presetID = "custom"
            }
        }
    }

    func applyPreset(_ id: String) {
        presetID = id
        testStatus = nil
        testOK = false
        fetchedModels = []
        if id == "custom" {
            providerType = .openaiChat
            if ProviderPreset.all.contains(where: { $0.baseURL == baseURL }) { baseURL = "" }
            if ProviderPreset.all.contains(where: { $0.defaultModel == modelID }) { modelID = "" }
            return
        }
        guard let p = ProviderPreset.all.first(where: { $0.id == id }) else { return }
        providerType = p.type
        baseURL = p.baseURL
        modelID = p.defaultModel
    }

    var currentPreset: ProviderPreset? { ProviderPreset.all.first { $0.id == presetID } }
    var needsAPIKey: Bool {
        if let p = currentPreset { return p.needsKey }
        // Custom OpenAI-compatible endpoints almost always need a key unless pointing to localhost.
        let host = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() ?? ""
        return host != "localhost" && host != "127.0.0.1"
    }
    var existingKeySet: Bool {
        guard let name = configStore?.config.roles.chat.provider else { return false }
        return KeyStore.hasKey(for: name)
    }

    func fetchModels() {
        fetchingModels = true
        testStatus = nil
        let type = providerType
        let url = baseURL
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? configStore.flatMap { KeyStore.apiKey(for: $0.config.roles.chat.provider) }
            : apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { [weak self] in
            defer { self?.fetchingModels = false }
            do {
                let list = try await ModelCatalog.fetch(type: type, baseURL: url, apiKey: key)
                self?.fetchedModels = list
                if let first = list.first, self?.modelID.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    self?.modelID = first
                }
                if list.isEmpty {
                    self?.testStatus = L10n.s("未返回模型列表，可手动填写模型 ID", "No models returned; enter a model ID manually")
                }
            } catch {
                self?.testStatus = L10n.s("获取失败：\(String(describing: error).prefix(100))",
                                          "Fetch failed: \(String(describing: error).prefix(100))")
            }
        }
    }

    @discardableResult
    func saveModel() -> Bool {
        guard let store = configStore else { return false }
        var cfg = store.config
        let pName = cfg.roles.chat.provider
        let cleanURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { return false }
        let preset = currentPreset
        var pc = cfg.providers[pName] ?? ProviderConfig(type: providerType, supportsVision: true, supportsTools: true)
        pc.type = providerType
        pc.baseURL = cleanURL.isEmpty ? nil : cleanURL
        pc.supportsVision = preset?.supportsVision ?? true
        pc.supportsTools = true
        cfg.providers[pName] = pc
        cfg.roles.chat.provider = pName
        cfg.roles.chat.model = cleanModel
        cfg.roles.watcher.provider = pName
        cfg.roles.watcher.model = cleanModel
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty { KeyStore.setAPIKey(cleanKey, for: pName) }
        try? store.save(cfg)
        return true
    }

    func testConnection() {
        guard saveModel(), let cfg = configStore?.config else {
            testStatus = L10n.s("请先填写模型 ID", "Enter a model ID first")
            testOK = false
            return
        }
        testing = true
        testOK = false
        testStatus = L10n.s("正在测试连接…", "Testing connection…")
        Task { [weak self] in
            defer { self?.testing = false }
            do {
                let r = try ProviderFactory.resolve(.chat, config: cfg)
                let req = LLMRequest(
                    model: r.model,
                    system: L10n.s("你是连接测试脚本。", "You are a connectivity test."),
                    messages: [.user(L10n.s("只回复：收到", "Reply with only: ok"))],
                    maxTokens: 256, effort: nil, extraBodyJSON: nil)
                let t0 = Date()
                var got = ""
                for try await ev in r.provider.stream(req) {
                    if case .textDelta(let t) = ev { got += t; if got.count >= 4 { break } }
                }
                guard !got.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw LLMError.stream(L10n.s("模型返回了空内容", "Model returned an empty response"))
                }
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                self?.testOK = true
                self?.testStatus = L10n.s("✓ 连接成功（\(ms)ms）", "✓ Connected (\(ms)ms)")
            } catch {
                self?.testOK = false
                self?.testStatus = L10n.s("✗ \(String(describing: error).prefix(120))",
                                          "✗ \(String(describing: error).prefix(120))")
            }
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: PermissionsModel
    @ObservedObject private var l10n = L10nState.shared
    let onFinish: (Bool) -> Void   // Bool = triggerFirstLook

    var body: some View {
        let _ = l10n.language
        VStack(alignment: .leading, spacing: 16) {
            // Step bar
            HStack(spacing: 12) {
                stepBadge(0, L10n.s("1. 授权权限", "1. Permissions"), done: Permissions.allRequiredGranted)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                stepBadge(1, L10n.s("2. 连接模型", "2. Connect AI"), done: model.testOK)
                Spacer()
            }
            Divider()

            if model.step == 0 {
                permissionsStep
            } else {
                modelStep
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func stepBadge(_ index: Int, _ title: String, done: Bool) -> some View {
        let active = model.step == index
        return Button { model.step = index } label: {
            HStack(spacing: 5) {
                if done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                Text(title)
                    .font(.subheadline.weight(active ? .semibold : .regular))
                    .foregroundStyle(active ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.s("SideRay 需要这些权限", "SideRay Needs These Permissions")).font(.title2.bold())
            Text(L10n.s("全部在本机处理；截图只在内存里，不落盘。", "Everything is processed on your Mac; screenshots stay in memory and are never saved to disk."))
                .font(.callout).foregroundStyle(.secondary)

            ForEach(PermissionKind.allCases, id: \.self) { kind in row(kind) }

            if !Permissions.runningFromAppBundle {
                Label(L10n.s("当前不是以 .app 运行，权限会记到终端名下。请用 scripts/build-app.sh 构建后运行。",
                             "Not running from a .app bundle — permissions will attach to your terminal. Build and run with scripts/build-app.sh."),
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }

            if model.screenRequested && model.granted[.screenRecording] != true {
                HStack {
                    Text(L10n.s("在系统设置里打开屏幕录制后，需要重启 SideRay 才会生效。",
                                "After enabling Screen Recording in System Settings, relaunch SideRay for it to take effect.")).font(.footnote)
                    Spacer()
                    Button(L10n.s("重启 SideRay", "Relaunch SideRay")) { Permissions.relaunch() }
                }
            }

            Divider()
            HStack {
                Spacer()
                Button(L10n.s("下一步：连接模型 →", "Next: Connect AI →")) { model.step = 1 }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.s("选择 AI 服务", "Connect Your AI Model")).font(.title2.bold())
            Text(L10n.s("API Key 只存在本机 ~/.sideray/keys.json（0600），直连你选的服务商，不经过任何第三方服务器。",
                        "Your API key stays on this Mac in ~/.sideray/keys.json (0600) and talks directly to the provider you choose."))
                .font(.callout).foregroundStyle(.secondary)

            LabeledContent(L10n.s("服务商预设", "Provider")) {
                Picker("", selection: Binding(get: { model.presetID }, set: { model.applyPreset($0) })) {
                    ForEach(ProviderPreset.all) { p in Text(p.name).tag(p.id) }
                    Text(L10n.s("自定义（OpenAI 兼容）", "Custom (OpenAI Compatible)")).tag("custom")
                }
                .labelsHidden().frame(width: 260)
            }

            LabeledContent("Base URL") {
                TextField("", text: $model.baseURL, prompt: Text("https://api.openai.com/v1"))
                    .labelsHidden().frame(width: 260)
            }

            if model.needsAPIKey {
                LabeledContent("API Key") {
                    SecureField("", text: $model.apiKey,
                                prompt: Text(model.existingKeySet
                                             ? L10n.s("已设置（留空保留原 Key）", "Already set (leave blank to keep)")
                                             : (model.currentPreset?.keyPlaceholder ?? "sk-...")))
                        .labelsHidden().frame(width: 260)
                }
            } else {
                Text(L10n.s("本地服务通常不需要 API Key，直接填模型名即可。",
                            "Local servers usually need no API key — just enter or fetch a model ID."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            LabeledContent(L10n.s("模型 ID", "Model ID")) {
                HStack(spacing: 6) {
                    TextField("", text: $model.modelID, prompt: Text("gpt-4o-mini / claude-sonnet-4-5"))
                        .labelsHidden().frame(width: 190)
                    if !model.fetchedModels.isEmpty {
                        Menu {
                            ForEach(model.fetchedModels, id: \.self) { id in
                                Button(id) { model.modelID = id }
                            }
                        } label: { Image(systemName: "chevron.down.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                            .help(L10n.s("选择已拉取的模型", "Pick fetched model"))
                    }
                    Button(model.fetchingModels ? "…" : L10n.s("拉取", "Fetch")) { model.fetchModels() }
                        .disabled(model.fetchingModels)
                        .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                Button(model.testing ? L10n.s("测试中…", "Testing…") : L10n.s("测试连接", "Test Connection")) {
                    model.testConnection()
                }
                .disabled(model.testing)
                if let status = model.testStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(model.testOK ? .green : .secondary)
                        .lineLimit(2)
                }
            }

            Divider()
            HStack {
                Button(L10n.s("← 上一步", "← Back")) { model.step = 0 }
                Spacer()
                Button(L10n.s("稍后再说", "Skip for now")) {
                    UserDefaults.standard.set(true, forKey: "SideRayOnboardingSkipped")
                    onFinish(false)
                }
                Button(L10n.s("完成并看一眼屏幕", "Finish & Take a Look")) {
                    _ = model.saveModel()
                    UserDefaults.standard.set(true, forKey: "SideRayOnboardingSkipped")
                    onFinish(true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.modelID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    @ViewBuilder
    private func row(_ kind: PermissionKind) -> some View {
        let ok = model.granted[kind] == true
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? .green : .secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title + (kind.required ? "" : L10n.s("（可选，语音需要）", " (optional, for voice)"))).font(.headline)
                Text(kind.purpose).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok {
                Button(L10n.s("授权", "Grant")) {
                    if kind == .screenRecording { model.screenRequested = true }
                    Permissions.request(kind)
                }
            }
        }
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: PermissionsModel
    private var timer: Timer?
    private let onClose: () -> Void

    init(configStore: ConfigStore? = nil, onFinish: @escaping (Bool) -> Void = { _ in }, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let m = PermissionsModel(configStore: configStore)
        self.model = m
        var finishRef: ((Bool) -> Void)?
        let view = OnboardingView(model: m) { triggerLook in
            finishRef?(triggerLook)
        }
        window = NSWindow(contentViewController: NSHostingController(rootView: view))
        super.init()
        finishRef = { [weak self] triggerLook in
            self?.window.close()
            onFinish(triggerLook)
        }
        window.title = L10n.s("欢迎使用 SideRay", "Welcome to SideRay")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    func refreshTitle() {
        window.title = L10n.s("欢迎使用 SideRay", "Welcome to SideRay")
    }

    func show() {
        refreshTitle()
        model.refresh()
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Poll only while this window is open (TCC has no change notification). Cheap checks, 1 Hz.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        onClose()
    }
}
