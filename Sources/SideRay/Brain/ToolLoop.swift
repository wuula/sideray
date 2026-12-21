import AppKit
import Foundation

/// Agentic loop for user-initiated requests: model ↔ tools until the model answers without tool calls.
/// Every non-safe call goes through the approver (countdown or explicit confirmation).
@MainActor
enum ToolLoop {
    struct Callbacks {
        /// Full visible reply so far (text across iterations).
        var onText: (String) -> Void = { _ in }
        /// Status line for a tool step ("⚙︎ 运行命令：ls").
        var onTool: (String) -> Void = { _ in }
        /// Return true to run. Safe calls never reach this.
        var approve: (Risk, String) async -> Bool = { _, _ in false }
    }

    struct Outcome {
        var text: String
        /// Assistant/tool messages produced (to append to history after the initial user turn).
        var messages: [LLMMessage]
        var stopReason: String?
        var toolCalls: Int
    }

    static func run(provider: any LLMProvider, request: LLMRequest, registry: ToolRegistry,
                    context: ToolContext, maxIterations: Int, callbacks: Callbacks) async throws -> Outcome {
        var req = request
        var visible = ""
        var produced: [LLMMessage] = []
        var stop: String?
        var calls = 0

        for iteration in 0..<max(1, maxIterations) {
            try Task.checkCancellation()
            var text = ""
            var toolCalls: [(id: String, name: String, input: String)] = []
            var opaque: [LLMContent] = []
            let stream = UsageContext.$kind.withValue(.chat) { provider.stream(req) }
            for try await ev in stream {
                try Task.checkCancellation()
                switch ev {
                case .textDelta(let d):
                    text += d
                    callbacks.onText(visible + text)
                case .toolCall(let id, let name, let input):
                    toolCalls.append((id, name, input))
                case .opaqueBlock(let p, let json):
                    opaque.append(.opaque(provider: p, json: json))
                case .done(_, let s):
                    stop = s
                case .reasoningDelta:
                    break
                }
            }

            var assistant: [LLMContent] = opaque
            if !text.isEmpty { assistant.append(.text(text)) }
            assistant += toolCalls.map { .toolUse(id: $0.id, name: $0.name, inputJSON: $0.input) }
            if assistant.isEmpty { assistant = [.text("")] }
            let aMsg = LLMMessage(role: .assistant, content: assistant)
            produced.append(aMsg)
            req.messages.append(aMsg)
            visible += text

            if toolCalls.isEmpty || stop == "refusal" { break }

            // A final iteration that still wants tools: don't run them, tell the model it's out of steps.
            let exhausted = iteration == maxIterations - 1
            var results: [LLMContent] = []
            for call in toolCalls {
                try Task.checkCancellation()
                calls += 1
                let r = exhausted
                    ? ToolResult.error(L10n.s("已达到本轮最多步骤数，未执行", "Reached maximum tool steps for this turn; not executed"))
                    : !req.tools.contains(where: { $0.name == call.name })
                    // Only what this turn offered (actions off ⇒ no shell, even if the model names it anyway).
                    ? ToolResult.error(L10n.s("没有这个工具：\(call.name)", "Unknown tool: \(call.name)"))
                    : await execute(call, registry: registry, context: context, callbacks: callbacks)
                try Task.checkCancellation()
                results.append(.toolResult(id: call.id, content: r.content, isError: r.isError))
            }
            let uMsg = LLMMessage(role: .user, content: results)
            produced.append(uMsg)
            req.messages.append(uMsg)
            if !visible.isEmpty && !visible.hasSuffix("\n") { visible += "\n" }
            if exhausted { break }
        }
        return Outcome(text: visible.trimmingCharacters(in: .whitespacesAndNewlines), messages: produced,
                       stopReason: stop, toolCalls: calls)
    }

    static func execute(_ call: (id: String, name: String, input: String), registry: ToolRegistry,
                        context: ToolContext, callbacks: Callbacks) async -> ToolResult {
        guard let tool = registry.tool(named: call.name) else {
            return .error(L10n.s("没有这个工具：\(call.name)", "Unknown tool: \(call.name)"))
        }
        // Validate before running anything (streamed tool inputs can be truncated).
        guard let input = JSON.object(call.input.isEmpty ? "{}" : call.input) as? [String: Any] else {
            return .error(L10n.s("INVALID_JSON: 工具参数不是合法的 JSON 对象，请重新生成完整参数",
                                 "INVALID_JSON: tool arguments are not a valid JSON object; regenerate complete arguments"))
        }
        var clickOwner: String?
        if call.name == "pointer_click", let img = context.lastImage, let x = input.num("x"), let y = input.num("y") {
            clickOwner = ObserveOnly.windowOwnerBundleID(
                at: PointerClickTool.map(x: x, y: y, imageSize: img.size, display: img.displayFrame))
        }
        // Check both the turn's snapshotted target AND the live frontmost app (focus can shift mid-turn).
        let liveFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let myID = Bundle.main.bundleIdentifier
        let liveTarget = (liveFront != nil && liveFront != myID) ? liveFront : nil
        for candidateTarget in [context.targetBundleID, liveTarget].compactMap({ $0 }) {
            if let why = ObserveOnly.violation(tool: call.name, input: input, targetBundleID: candidateTarget,
                                               clickBundleID: clickOwner, protected: context.observeOnly) {
                Metrics.log("tool", ["name": call.name, "blocked": "observe_only"])
                callbacks.onTool(L10n.s("⛔︎ 只读 App，不代操作", "⛔︎ Read-only app, action blocked"))
                return .error(why)
            }
        }
        if context.targetBundleID == nil && liveTarget == nil,
           let why = ObserveOnly.violation(tool: call.name, input: input, targetBundleID: nil,
                                           clickBundleID: clickOwner, protected: context.observeOnly) {
            Metrics.log("tool", ["name": call.name, "blocked": "observe_only"])
            callbacks.onTool(L10n.s("⛔︎ 只读 App，不代操作", "⛔︎ Read-only app, action blocked"))
            return .error(why)
        }
        let (risk, summary) = assessedRisk(tool, input)
        callbacks.onTool("⚙︎ " + summary)
        if risk > .safe {
            guard await callbacks.approve(risk, summary) else {
                Metrics.log("tool", ["name": call.name, "risk": risk.description, "approved": false])
                return .error(L10n.s("用户取消了这一步（\(summary)）。不要换别的方式再做。",
                                     "User cancelled this step (\(summary)). Do not retry it another way."))
            }
        }
        if Task.isCancelled {
            return .error(L10n.s("已取消", "Cancelled"))
        }
        let t0 = Date()
        let result = await tool.run(input, context: context)
        Metrics.log("tool", ["name": call.name, "risk": risk.description, "approved": true,
                             "ok": !result.isError, "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        return result
    }
}
