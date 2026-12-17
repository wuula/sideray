import Foundation
import Testing
@testable import SideRay

/// Runs an SSE fixture through the parser + a decoder, the same way HTTPStreaming does.
func decode<D: StreamDecoder>(_ sse: String, with decoder: D) throws -> [LLMEvent] {
    var d = decoder
    var p = SSEParser()
    var out: [LLMEvent] = []
    for (event, data) in p.chunk(sse + "\n") { out += try d.consume(event: event, data: data) }
    if !out.contains(where: { if case .done = $0 { true } else { false } }) { out += d.finish() }
    return out
}

func text(_ events: [LLMEvent]) -> String {
    events.compactMap { if case .textDelta(let t) = $0 { t } else { nil } }.joined()
}

@Suite struct SSEParserTests {
    @Test func parsesEventsDataCommentsAndCRLF() throws {
        var p = SSEParser()
        let out = p.chunk("event: message_start\r\ndata: {\"a\":1}\r\n\r\n: keep-alive\ndata:{\"b\":2}\n\n")
        try #require(out.count == 2)
        #expect(out[0].event == "message_start" && out[0].data == #"{"a":1}"#)
        #expect(out[1].event == nil && out[1].data == #"{"b":2}"#)
    }

    @Test func buffersPartialLinesAcrossChunks() {
        var p = SSEParser()
        #expect(p.chunk("data: {\"x\":").isEmpty)
        let out = p.chunk("42}\n")
        #expect(out.first?.data == #"{"x":42}"#)
    }
}

@Suite struct ChatCompletionsDecoderTests {
    @Test func deepSeekReasoningThenContentThenUsage() throws {
        let sse = """
        data: {"choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"用户问"}}]}
        data: {"choices":[{"index":0,"delta":{"reasoning_content":"1+1"}}]}
        data: {"choices":[{"index":0,"delta":{"content":"等于"}}]}
        data: {"choices":[{"index":0,"delta":{"content":"2"},"finish_reason":"stop"}]}
        data: {"choices":[],"usage":{"prompt_tokens":20,"completion_tokens":9,"prompt_tokens_details":{"cached_tokens":16}}}
        data: [DONE]
        """
        let ev = try decode(sse, with: ChatCompletionsDecoder())
        #expect(text(ev) == "等于2")
        #expect(ev.contains(.reasoningDelta("用户问")))
        #expect(ev.last == .done(usage: LLMUsage(inputTokens: 20, outputTokens: 9, cacheReadTokens: 16), stopReason: "stop"))
    }

    @Test func fragmentedToolCallsAreAssembled() throws {
        let sse = """
        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"run_shell","arguments":""}}]}}]}
        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"cmd\\":"}}]}}]}
        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"open","arguments":"{}"}}]}}]}
        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"ls\\"}"}}]},"finish_reason":"tool_calls"}]}
        data: [DONE]
        """
        let ev = try decode(sse, with: ChatCompletionsDecoder())
        #expect(ev.contains(.toolCall(id: "call_a", name: "run_shell", inputJSON: #"{"cmd":"ls"}"#)))
        #expect(ev.contains(.toolCall(id: "call_b", name: "open", inputJSON: "{}")))
        if case .done(_, let stop) = ev.last { #expect(stop == "tool_calls") } else { Issue.record("no done") }
    }

    @Test func streamWithoutDoneStillFinishes() throws {
        let ev = try decode(#"data: {"choices":[{"delta":{"content":"hi"}}]}"#, with: ChatCompletionsDecoder())
        #expect(text(ev) == "hi")
        if case .done = ev.last {} else { Issue.record("expected done from finish()") }
    }

    @Test func inStreamErrorThrows() {
        #expect(throws: LLMError.self) {
            _ = try decode(#"data: {"error":{"message":"rate limited"}}"#, with: ChatCompletionsDecoder())
        }
    }
}

@Suite struct AnthropicDecoderTests {
    @Test func textThinkingToolAndUsage() throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_1","usage":{"input_tokens":50,"cache_read_input_tokens":40,"cache_creation_input_tokens":0,"output_tokens":1}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"看这里"}}

        event: ping
        data: {"type":"ping"}

        event: content_block_start
        data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"open","input":{}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"url\\":"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\\"https://a.com\\"}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":2}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":30}}

        event: message_stop
        data: {"type":"message_stop"}
        """
        let ev = try decode(sse, with: AnthropicDecoder())
        #expect(text(ev) == "看这里")
        #expect(ev.contains(.reasoningDelta("hmm")))
        #expect(ev.contains(.toolCall(id: "toolu_1", name: "open", inputJSON: #"{"url":"https://a.com"}"#)))
        #expect(ev.last == .done(usage: LLMUsage(inputTokens: 50, outputTokens: 30, cacheReadTokens: 40, cacheWriteTokens: 0),
                                 stopReason: "tool_use"))
    }

    @Test func errorEventThrows() {
        #expect(throws: LLMError.self) {
            _ = try decode("event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}",
                           with: AnthropicDecoder())
        }
    }
}

@Suite struct ResponsesDecoderTests {
    @Test func textFunctionCallAndCompletion() throws {
        let sse = """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"你好"}
        event: response.output_item.done
        data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","name":"open","arguments":"{\\"app\\":\\"Notes\\"}"}}
        event: response.completed
        data: {"type":"response.completed","response":{"usage":{"input_tokens":12,"output_tokens":5,"input_tokens_details":{"cached_tokens":8}}}}
        """
        let ev = try decode(sse, with: ResponsesDecoder())
        #expect(text(ev) == "你好")
        #expect(ev.contains(.toolCall(id: "c1", name: "open", inputJSON: #"{"app":"Notes"}"#)))
        #expect(ev.last == .done(usage: LLMUsage(inputTokens: 12, outputTokens: 5, cacheReadTokens: 8), stopReason: "completed"))
    }
}

// MARK: - Request bodies

@Suite struct RequestBodyTests {
    let jpeg = Data([0xFF, 0xD8, 0xFF])

    func request(model: String = "claude-opus-5-5", image: Bool = true) -> LLMRequest {
        var content: [LLMContent] = [.text("问题")]
        if image { content.append(.image(jpeg, mediaType: "image/jpeg")) }
        return LLMRequest(model: model, system: "persona", messages: [
            .user("早先的问题"), .assistant("早先的回答"), LLMMessage(role: .user, content: content),
        ], maxTokens: 4096, effort: "low")
    }

    @Test func anthropicBodyShape() throws {
        let b = AnthropicProvider.body(request())
        #expect(b["stream"] as? Bool == true)
        #expect(b["temperature"] == nil && b["top_p"] == nil && b["thinking"] == nil)
        let system = try #require(b["system"] as? [[String: Any]])
        #expect((system[0]["cache_control"] as? [String: String])?["type"] == "ephemeral")
        #expect((b["output_config"] as? [String: Any])?["effort"] as? String == "low")
        #expect(b["fallbacks"] as? String == "default")
        let msgs = try #require(b["messages"] as? [[String: Any]])
        let last = try #require(msgs.last?["content"] as? [[String: Any]])
        #expect(last[1]["type"] as? String == "image")
        #expect((last[1]["source"] as? [String: String])?["data"] == jpeg.base64EncodedString())
    }

    @Test func haikuGetsNoServerFallback() {
        let b = AnthropicProvider.body(request(model: "claude-haiku-5-5"))
        #expect(b["fallbacks"] == nil)
        #expect(!AnthropicProvider.supportsServerFallback("claude-haiku-5-5"))
    }

    @Test func chatCompletionsWithVision() throws {
        let b = OpenAICompatibleProvider.body(request(), vision: true, tools: true, jsonSchema: false)
        let msgs = try #require(b["messages"] as? [[String: Any]])
        #expect(msgs[0]["role"] as? String == "system")
        #expect(msgs[1]["content"] as? String == "早先的问题")      // text-only → plain string
        let parts = try #require(msgs.last?["content"] as? [[String: Any]])
        let url = (parts[1]["image_url"] as? [String: String])?["url"]
        #expect(url == "data:image/jpeg;base64," + jpeg.base64EncodedString())
        #expect(b["reasoning_effort"] as? String == "low")
        #expect((b["stream_options"] as? [String: Bool])?["include_usage"] == true)
    }

    @Test func chatCompletionsDropsImagesWithoutVision() throws {
        let b = OpenAICompatibleProvider.body(request(), vision: false, tools: true, jsonSchema: false)
        let body = String(decoding: try JSON.data(b), as: UTF8.self)
        #expect(!body.contains("image_url"))
        #expect(body.contains("截图已省略"))
    }

    @Test func chatCompletionsToolRoundTrip() throws {
        let r = LLMRequest(model: "m", system: "", messages: [
            .user("列出文件"),
            LLMMessage(role: .assistant, content: [.toolUse(id: "c1", name: "run_shell", inputJSON: #"{"cmd":"ls"}"#)]),
            LLMMessage(role: .user, content: [.toolResult(id: "c1", content: "a.txt", isError: false)]),
        ])
        let msgs = try #require(OpenAICompatibleProvider.body(r, vision: true, tools: true, jsonSchema: false)["messages"] as? [[String: Any]])
        #expect(msgs.count == 3)                                     // no empty system message
        #expect(msgs[1]["content"] is NSNull)
        #expect((msgs[1]["tool_calls"] as? [[String: Any]])?.first?["id"] as? String == "c1")
        #expect(msgs[2]["role"] as? String == "tool" && msgs[2]["tool_call_id"] as? String == "c1")
    }

    @Test func responsesBodyShape() throws {
        let b = OpenAIProvider.body(request(model: "gpt-x"))
        #expect(b["instructions"] as? String == "persona")
        #expect((b["reasoning"] as? [String: String])?["effort"] == "low")
        let input = try #require(b["input"] as? [[String: Any]])
        let lastParts = try #require(input.last?["content"] as? [[String: Any]])
        #expect(lastParts[1]["type"] as? String == "input_image")
        let asst = try #require(input[1]["content"] as? [[String: Any]])
        #expect(asst[0]["type"] as? String == "output_text")
    }

    @Test func endpointJoining() {
        #expect(HTTPStreaming.endpoint("http://h:1/v1/", "chat/completions")?.absoluteString == "http://h:1/v1/chat/completions")
        #expect(HTTPStreaming.endpoint("https://api.anthropic.com", "v1/messages")?.absoluteString == "https://api.anthropic.com/v1/messages")
    }
}

// MARK: - Prompting / voice / gestures

@Suite struct PromptingTests {
    @Test func olderImagesStrippedNewestKept() {
        let img = LLMContent.image(Data([1]), mediaType: "image/jpeg")
        let history = [LLMMessage(role: .user, content: [.text("q1"), img]), .assistant("a1")]
        let r = Prompting.build(question: "q2", mode: .voice, context: "<ctx>", image: Data([2]), history: history,
                                system: "s", model: "m", effort: nil)
        #expect(r.messages.count == 3)
        #expect(!r.messages[0].content.contains { if case .image = $0 { true } else { false } })
        #expect(r.messages[2].content.contains(.image(Data([2]), mediaType: "image/jpeg")))
    }

    @Test func historyNeverStartsWithAssistant() {
        let history = (0..<20).map { $0 % 2 == 0 ? LLMMessage.user("u\($0)") : .assistant("a\($0)") }
        let r = Prompting.build(question: "q", mode: .typed, context: "", image: nil, history: history,
                                system: "s", model: "m", effort: nil)
        #expect(r.messages.first?.role == .user)
        #expect(r.messages.count <= Prompting.maxHistoryMessages + 1)
    }

    @Test func privateContextIsRedacted() {
        var ctx = ScreenContext()
        ctx.appName = "Chrome"; ctx.bundleID = "com.google.Chrome"
        ctx.windowTitle = "我的银行账户"; ctx.url = "https://bank.com/acct?id=1"; ctx.focusedValue = "secret"
        let block = Prompting.contextBlock(ctx, journal: [], privacy: .block("sensitive domain"), hasImage: false)
        #expect(!block.contains("银行") && !block.contains("bank.com") && !block.contains("secret"))
        #expect(block.contains("隐私"))
    }

    @Test func publicContextIncludesSanitizedURL() {
        var ctx = ScreenContext()
        ctx.appName = "Chrome"; ctx.windowTitle = "Docs"; ctx.url = "https://swift.org/x?token=abc"
        let block = Prompting.contextBlock(ctx, journal: [], privacy: .allow, hasImage: true)
        #expect(block.contains("https://swift.org/x") && !block.contains("token"))
    }
}

@Suite struct SentenceChunkerTests {
    @Test func splitsOnSentenceEndsWhileStreaming() {
        var c = SentenceChunker()
        #expect(c.push("这是第一句").isEmpty)
        #expect(c.push("。第二句！第三") == ["这是第一句。", "第二句！"])
        #expect(c.flush() == ["第三"])
    }

    @Test func longClauseBreaksOnComma() {
        var c = SentenceChunker()
        let long = String(repeating: "很", count: 30) + "，" + String(repeating: "长", count: 15)
        let out = c.push(long)
        #expect(out.first?.hasSuffix("，") == true)
    }

    @Test func decimalsAndFilenamesDontSplit() {
        var c = SentenceChunker()
        #expect(c.push("版本 3.14 和 main.swift 都").isEmpty)
    }

    @Test func markdownIsStrippedAndEmptyDropped() {
        #expect(SentenceChunker.speakable("**用** `enumerate`") == "用 enumerate")
        #expect(SentenceChunker.speakable("```") == nil)
        #expect(SentenceChunker.speakable("。") == nil)
    }
}

@Suite struct PushToTalkGestureTests {
    typealias G = PushToTalk.Gesture

    @Test func holdBeginsAndReleaseEnds() {
        var g = G()
        #expect(g.press(at: 0) == .scheduleHoldCheck)
        #expect(g.holdCheck(at: 0.25) == .begin)
        #expect(g.release(at: 2) == .end)
    }

    @Test func quickTapIsNotTalk() {
        var g = G()
        _ = g.press(at: 0)
        #expect(g.release(at: 0.1) == .none)
        #expect(g.holdCheck(at: 0.25) == .none)       // stale check after release
    }

    @Test func doubleTapDetected() {
        var g = G()
        _ = g.press(at: 0); _ = g.release(at: 0.1)
        _ = g.press(at: 0.3)
        #expect(g.release(at: 0.35) == .doubleTap)
    }

    @Test func slowSecondTapIsNotDouble() {
        var g = G()
        _ = g.press(at: 0); _ = g.release(at: 0.1)
        _ = g.press(at: 1.0)
        #expect(g.release(at: 1.05) == .none)
    }

    @Test func typingWithOptionCancels() {
        var g = G()
        _ = g.press(at: 0)
        _ = g.holdCheck(at: 0.25)
        #expect(g.otherKey() == .cancel)
        #expect(g.release(at: 1) == .none)
    }
}
