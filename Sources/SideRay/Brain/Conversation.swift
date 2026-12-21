import Foundation

/// User-initiated conversation (typed or spoken). Keeps a short rolling history that expires
/// after a period of inactivity; every turn attaches fresh screen context + screenshot.
@MainActor
final class Conversation {
    struct Handlers {
        var onDelta: (String) -> Void = { _ in }          // full reply text so far
        var onFinish: (String) -> Void = { _ in }
        var onError: (String) -> Void = { _ in }
        var onTool: (String) -> Void = { _ in }
        var approve: (Risk, String) async -> Bool = { _, _ in false }
    }

    let registry = ToolRegistry()
    /// Hooks for synthetic input (set by the coordinator so keystrokes don't land in SideRay's own panel).
    var prepareForInput: (pid_t?) async -> Void = { _ in }
    var finishInput: () -> Void = {}
    /// Long-term memory: relevant facts for this question (nil = none / memory off).
    var memoryContext: (String) -> String? = { _ in nil }
    /// Recent chat-thread messages as text (used when a new session starts, so it continues the old one).
    var threadContext: (String) -> String? = { _ in nil }
    /// Called once a session has been quiet for `sessionTimeout`, with its turns (for memory extraction).
    var onSessionEnd: ([(user: String, assistant: String)]) -> Void = { _ in }

    private let configStore: ConfigStore
    private let perception: PerceptionHub
    private var history: [LLMMessage] = []
    private var lastTurn: Date?
    private var task: Task<Void, Never>?
    let sessionTimeout: TimeInterval = 600
    /// Plain text of this session's turns (no screen context) — what memory extraction reads.
    private var transcript: [(user: String, assistant: String)] = []
    private var sessionEndWork: DispatchWorkItem?

    init(configStore: ConfigStore, perception: PerceptionHub) {
        self.configStore = configStore
        self.perception = perception
    }

    var isBusy: Bool { task != nil }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func resetSession() { history.removeAll(); lastTurn = nil }

    /// `replyingTo`: a proactive remark the user may be answering (so "不用" / "搞定了" make sense).
    func ask(_ question: String, mode: ReplyMode, replyingTo: Prompting.QuotedRemark? = nil, handlers: Handlers) {
        cancel()
        if let last = lastTurn, Date().timeIntervalSince(last) > sessionTimeout { history.removeAll() }
        task = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.task = nil } }
            do {
                let config = self.configStore.config
                let resolved = try ProviderFactory.resolve(.chat, config: config)
                let canTools = mode != .explain
                    && (resolved.config.type != .openaiChat || (resolved.config.supportsTools ?? true))
                let actions = canTools && config.actions.enabled, web = canTools && config.web.enabled
                let mcpTools = canTools ? self.registry.offeredMCP(actions: actions) : []
                let useTools = actions || web || !mcpTools.isEmpty
                var (request, image) = try await self.prepare(Prompting.withQuote(question, replyingTo),
                                                              mode: mode, actions: actions, web: web)
                if useTools { request.tools = self.registry.specs(actions: actions, web: web) }
                request.extraBodyJSON = resolved.extraBodyJSON

                let ctx = ToolContext(config: config.actions)
                ctx.appConfig = config
                ctx.mcpTools = mcpTools
                ctx.mcp = self.registry.mcp
                ctx.targetPID = self.perception.context.current.pid
                ctx.targetBundleID = self.perception.context.current.bundleID
                if let image, let frame = image.displayFrame {
                    ctx.lastImage = (CGSize(width: image.width, height: image.height), frame)
                }
                let pid = ctx.targetPID
                ctx.prepareForInput = { [weak self] in await self?.prepareForInput(pid) }
                ctx.finishInput = { [weak self] in self?.finishInput() }

                let outcome = try await ToolLoop.run(
                    provider: resolved.provider, request: request, registry: self.registry, context: ctx,
                    maxIterations: useTools ? config.actions.maxToolIterations : 1,
                    callbacks: .init(onText: handlers.onDelta, onTool: handlers.onTool, approve: handlers.approve))
                try Task.checkCancellation()

                var text = outcome.text
                if outcome.stopReason == "refusal" && text.isEmpty {
                    throw LLMError.stream(L10n.s("模型拒绝了这个请求", "The model refused this request"))
                }
                if text.isEmpty {
                    text = outcome.toolCalls > 0 ? L10n.s("（已完成）", "(Done)")
                        : (outcome.stopReason == "length" || outcome.stopReason == "max_tokens"
                           ? L10n.s("（回复被截断：推理用完了输出额度）", "(Reply truncated: reasoning exhausted output tokens)")
                           : L10n.s("（模型没有返回内容）", "(Model returned no content)"))
                }
                self.history.append(request.messages.last!)
                self.history.append(contentsOf: outcome.messages)
                self.lastTurn = Date()
                if mode != .explain { self.noteTurn(user: Prompting.withQuote(question, replyingTo), assistant: text) }
                handlers.onFinish(text)
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled && Task.isCancelled {
            } catch {
                handlers.onError(String(describing: error))
            }
        }
    }

    private func noteTurn(user: String, assistant: String) {
        transcript.append((user, assistant))
        sessionEndWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.transcript.isEmpty else { return }
                let turns = self.transcript
                self.transcript.removeAll()
                self.onSessionEnd(turns)
            }
        }
        sessionEndWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + sessionTimeout, execute: work)
    }

    private func prepare(_ question: String, mode: ReplyMode, actions: Bool, web: Bool) async throws -> (LLMRequest, Keyframe?) {
        let config = configStore.config
        let resolved = try ProviderFactory.resolve(.chat, config: config)
        let ctx = await perception.context.refreshSettled()
        let privacy = perception.evaluatePrivacy(for: ctx)

        var frame: Keyframe?
        if !privacy.isBlocked {
            if let kf = await perception.screen.captureNow() {
                frame = kf
            } else if let kf = perception.latestKeyframe, Date().timeIntervalSince(kf.capturedAt) < 120 {
                frame = kf
            }
        }
        let image = frame?.jpeg
        let recall = Prompting.isRecallQuestion(question)
        let minutes = recall ? max(15, Date().timeIntervalSince(Calendar.current.startOfDay(for: Date())) / 60) : 15
        let journal = await perception.journal?.recent(minutes: minutes, limit: recall ? 400 : 200) ?? []
        var context = Prompting.contextBlock(ctx, journal: journal, privacy: privacy, hasImage: image != nil,
                                             journalLimit: recall ? 120 : 10)
        if mode != .explain, let memory = memoryContext(question + " " + (ctx.windowTitle ?? "")) {
            context += "\n\n" + memory
        }
        if mode != .explain, history.isEmpty, let recent = threadContext(question) {
            context += "\n\n" + recent
        }
        let req = Prompting.build(question: mode == .explain ? Prompting.explainQuestion : question,
                                  mode: mode, context: context, image: image, history: history,
                                  system: Persona.system() + ToolRegistry.guidance(actions: actions, web: web),
                                  model: resolved.model, effort: resolved.effort)
        return (req, frame)
    }
}
