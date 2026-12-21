import AVFoundation
import Foundation
import Testing
@testable import SideRay

@Suite struct GeminiTests {
    @Test func bodyShape() throws {
        let req = LLMRequest(model: "gemini-3-flash", system: "persona", messages: [
            LLMMessage(role: .user, content: [.text("看图"), .image(Data([1, 2]), mediaType: "image/jpeg")]),
            LLMMessage(role: .assistant, content: [.toolUse(id: "c1", name: "run_shell", inputJSON: #"{"command":"ls"}"#)]),
            LLMMessage(role: .user, content: [.toolResult(id: "c1", content: "a.txt", isError: false)]),
        ], tools: [ToolSpec(name: "run_shell", description: "d", schemaJSON: #"{"type":"object"}"#)],
           maxTokens: 512, effort: "low", jsonSchema: "{}")
        let b = GeminiProvider.body(req)
        #expect(((b["systemInstruction"] as? [String: Any])?["parts"] as? [[String: String]])?.first?["text"] == "persona")
        let contents = try #require(b["contents"] as? [[String: Any]])
        #expect(contents.map { $0["role"] as? String } == ["user", "model", "user"])
        let p0 = try #require(contents[0]["parts"] as? [[String: Any]])
        #expect((p0[1]["inlineData"] as? [String: String])?["data"] == Data([1, 2]).base64EncodedString())
        let fr = try #require((contents[2]["parts"] as? [[String: Any]])?.first?["functionResponse"] as? [String: Any])
        #expect(fr["name"] as? String == "run_shell")                         // id → name mapping
        let gen = try #require(b["generationConfig"] as? [String: Any])
        #expect(gen["maxOutputTokens"] as? Int == 512 && gen["responseMimeType"] as? String == "application/json")
        #expect((gen["thinkingConfig"] as? [String: String])?["thinkingLevel"] == "low")
        #expect(((b["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])?.first?["name"] as? String == "run_shell")
    }

    @Test func decoderTextThoughtCallsUsage() throws {
        let sse = """
        data: {"candidates":[{"content":{"role":"model","parts":[{"text":"想一下","thought":true}]}}]}
        data: {"candidates":[{"content":{"role":"model","parts":[{"text":"好的，"}]}}]}
        data: {"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"open","args":{"target":"Notes"}},"thoughtSignature":"SIG=="}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":40,"candidatesTokenCount":7,"thoughtsTokenCount":5,"cachedContentTokenCount":30}}
        """
        let ev = try decode(sse, with: GeminiDecoder())
        #expect(ev.contains(.reasoningDelta("想一下")))
        #expect(text(ev) == "好的，")
        #expect(ev.contains(.toolCall(id: "gemini_call_1", name: "open", inputJSON: #"{"target":"Notes"}"#)))
        let opaque = ev.compactMap { if case .opaqueBlock("gemini", let j) = $0 { j } else { nil } }
        #expect(opaque.count == 1 && opaque[0].contains("SIG=="))
        #expect(ev.last == .done(usage: LLMUsage(inputTokens: 40, outputTokens: 12, cacheReadTokens: 30, reasoningTokens: 5), stopReason: "stop"))
    }

    @Test func thoughtSignaturePartIsEchoedInsteadOfRebuilt() throws {
        let part = #"{"functionCall":{"name":"open","args":{"target":"Notes"}},"thoughtSignature":"SIG=="}"#
        let req = LLMRequest(model: "m", system: "", messages: [
            .user("打开备忘录"),
            LLMMessage(role: .assistant, content: [.opaque(provider: "gemini", json: part),
                                                   .toolUse(id: "gemini_call_1", name: "open", inputJSON: #"{"target":"Notes"}"#)]),
        ])
        let parts = try #require((GeminiProvider.body(req)["contents"] as? [[String: Any]])?[1]["parts"] as? [[String: Any]])
        #expect(parts.count == 1)
        #expect(parts[0]["thoughtSignature"] as? String == "SIG==")
    }

    @Test func apiErrorThrows() {
        #expect(throws: LLMError.self) { _ = try decode(#"data: {"error":{"code":400,"message":"bad"}}"#, with: GeminiDecoder()) }
    }
}

@Suite struct RealtimeCodecTests {
    @Test func sessionUpdateIsGAShape() throws {
        let o = try #require(JSON.dict(String(decoding: RealtimeCodec.sessionUpdate(instructions: "hi", voice: "marin"), as: UTF8.self)))
        #expect(o["type"] as? String == "session.update")
        let s = try #require(o["session"] as? [String: Any])
        #expect(s["type"] as? String == "realtime" && s["instructions"] as? String == "hi")
        let audio = try #require(s["audio"] as? [String: Any])
        let input = try #require(audio["input"] as? [String: Any])
        #expect((input["format"] as? [String: Any])?["rate"] as? Int == 24000)
        #expect((input["turn_detection"] as? [String: Any])?["interrupt_response"] as? Bool == true)
        #expect((audio["output"] as? [String: Any])?["voice"] as? String == "marin")
    }

    @Test func decodesGAAndBetaNames() {
        let pcm = Data([1, 0, 2, 0]).base64EncodedString()
        #expect(RealtimeCodec.decode(#"{"type":"response.output_audio.delta","delta":"\#(pcm)"}"#) == .audioDelta(Data([1, 0, 2, 0])))
        #expect(RealtimeCodec.decode(#"{"type":"response.audio.delta","delta":"\#(pcm)"}"#) == .audioDelta(Data([1, 0, 2, 0])))
        #expect(RealtimeCodec.decode(#"{"type":"response.output_audio_transcript.delta","delta":"你好"}"#) == .transcriptDelta("你好"))
        #expect(RealtimeCodec.decode(#"{"type":"response.audio_transcript.delta","delta":"x"}"#) == .transcriptDelta("x"))
        #expect(RealtimeCodec.decode(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"打开备忘录"}"#) == .userTranscript("打开备忘录"))
        #expect(RealtimeCodec.decode(#"{"type":"input_audio_buffer.speech_started"}"#) == .speechStarted)
        #expect(RealtimeCodec.decode(#"{"type":"session.updated"}"#) == .sessionReady)
        #expect(RealtimeCodec.decode(#"{"type":"error","error":{"message":"bad model"}}"#) == .error("bad model"))
        #expect(RealtimeCodec.decode("not json") == .other("unparsable"))
    }

    @Test func urlConversion() {
        #expect(RealtimeCodec.url(base: "https://api.openai.com/v1", model: "gpt-realtime")?.absoluteString
                == "wss://api.openai.com/v1/realtime?model=gpt-realtime")
        #expect(RealtimeCodec.url(base: "http://10.0.0.2:8317/v1/", model: "m")?.absoluteString == "ws://10.0.0.2:8317/v1/realtime?model=m")
    }

    @Test func clientEvents() throws {
        let a = try #require(JSON.dict(String(decoding: RealtimeCodec.appendAudio(Data([9, 9])), as: UTF8.self)))
        #expect(a["type"] as? String == "input_audio_buffer.append" && a["audio"] as? String == Data([9, 9]).base64EncodedString())
        let img = try #require(JSON.dict(String(decoding: RealtimeCodec.userImage(Data([0xFF])), as: UTF8.self)))
        let content = ((img["item"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        #expect(content?["type"] as? String == "input_image")
    }

    @Test func pcm16ToFloat() throws {
        var pcm = Data()
        for v: Int16 in [0, 16384, -32768, 32767] { withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) } }
        let buf = try #require(RealtimeVoice.floatBuffer(fromPCM16: pcm))
        #expect(buf.frameLength == 4 && buf.format.sampleRate == 24000)
        let f = buf.floatChannelData![0]
        #expect(f[0] == 0 && abs(f[1] - 0.5) < 1e-4 && f[2] == -1 && abs(f[3] - 1) < 1e-4)
        #expect(RealtimeVoice.floatBuffer(fromPCM16: Data()) == nil)
    }
}

@Suite struct DebriefTests {
    func e(_ app: String, _ minutesFromStart: Double, private p: Bool = false) -> Journal.Entry {
        .init(id: 0, ts: Date(timeIntervalSince1970: 1_800_000_000 + minutesFromStart * 60), app: app, bundleID: app,
              title: "t", url: nil, focus: nil, summary: nil, isPrivate: p)
    }

    @Test func timeByAppCapsIdleGaps() {
        let entries = [e("Code", 0), e("Chrome", 30), e("Code", 40), e("Slack", 120)]
        let end = Date(timeIntervalSince1970: 1_800_000_000 + 125 * 60)
        let t = Dictionary(uniqueKeysWithValues: Debrief.timeByApp(entries, until: end).map { ($0.app, $0.seconds / 60) })
        #expect(t["Code"] == 30)          // a 30-min and an 80-min stretch, each capped at 15
        #expect(t["Chrome"] == 10)
        #expect(t["Slack"] == 5)
        #expect(Debrief.timeByApp(entries, until: end).first?.app == "Code")
    }

    @Test func scheduling() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: h, minute: m))! }
        // Not enough history: the configured time starts the window, two hours later it's due regardless.
        let w = Debrief.window(fallback: "18:30", usage: .fallback)!
        #expect(w.from == 18 * 60 + 30 && w.latest == 20 * 60 + 30)
        #expect(!Debrief.isDue(now: at(18, 40), window: w, windingDown: false, lastDay: nil, calendar: cal))   // still working
        #expect(Debrief.isDue(now: at(18, 40), window: w, windingDown: true, lastDay: "2026-12-14", calendar: cal))
        #expect(!Debrief.isDue(now: at(18, 40), window: w, windingDown: true, lastDay: "2026-12-15", calendar: cal))
        #expect(Debrief.isDue(now: at(20, 31), window: w, windingDown: false, lastDay: nil, calendar: cal))    // never winds down
        #expect(!Debrief.isDue(now: at(15), window: w, windingDown: true, lastDay: nil, calendar: cal))
        #expect(!Debrief.isDue(now: at(19), window: nil, windingDown: true, lastDay: nil, calendar: cal))       // off
        #expect(Debrief.window(fallback: nil, usage: .fallback) == nil)
        // Learned: work usually ends at 21:00 → from 20:30, at the latest 22:30.
        var u = UsageProfile.fallback
        u.workEnd = 21 * 60
        let lw = Debrief.window(fallback: "18:30", usage: u)!
        #expect(lw.from == 20 * 60 + 30 && lw.latest == 22 * 60 + 30)
        u.workEnd = 23 * 60 + 30
        #expect(Debrief.window(fallback: "18:30", usage: u)!.latest == 24 * 60 - 1)                     // capped at midnight
        #expect(Debrief.parse("25:00") == nil && Debrief.parse("7:05")! == (7, 5))
    }

    @Test func debriefTimeNullMeansOff() throws {
        #expect(try ConfigCodec.decode(Data(#"{"watcher":{"debriefTime":null}}"#.utf8)).watcher.debriefTime == nil)
        #expect(try ConfigCodec.decode(Data("{}".utf8)).watcher.debriefTime == "18:30")
    }
}

@Suite struct RecallTests {
    @Test func detectsRecallQuestions() {
        #expect(Prompting.isRecallQuestion("我刚才看的那个网页叫什么？"))
        #expect(Prompting.isRecallQuestion("今天上午我都在干嘛"))
        #expect(Prompting.isRecallQuestion("What was that doc I had open earlier?"))
        #expect(!Prompting.isRecallQuestion("这行代码为什么报错"))
    }

    @Test func journalLimitControlsTimelineLength() {
        let entries = (0..<50).map { i in
            Journal.Entry(id: Int64(i), ts: Date().addingTimeInterval(Double(i)), app: "App\(i)", bundleID: "b",
                          title: "T\(i)", url: nil, focus: nil, summary: nil, isPrivate: false)
        }
        var ctx = ScreenContext(); ctx.appName = "Code"
        let short = Prompting.contextBlock(ctx, journal: entries, privacy: .allow, hasImage: true)
        let long = Prompting.contextBlock(ctx, journal: entries, privacy: .allow, hasImage: true, journalLimit: 40)
        #expect(!short.contains("App30") && long.contains("App30") && long.contains("App49"))
    }

    @Test func timelineSpellsOutHowLongEachActivityLasted() {
        let now = Date()
        func e(_ i: Int, _ minAgo: Double, _ app: String) -> Journal.Entry {
            Journal.Entry(id: Int64(i), ts: now.addingTimeInterval(-minAgo * 60), app: app, bundleID: "b",
                          title: "t", url: nil, focus: nil, summary: nil, isPrivate: false)
        }
        var ctx = ScreenContext(); ctx.appName = "Chrome"
        let block = Prompting.contextBlock(ctx, journal: [e(0, 130, "Word"), e(1, 5, "Chrome")], privacy: .allow,
                                           hasImage: true, now: now)
        #expect(block.contains("Word — t（2 小时 5 分钟）") && block.contains("Chrome — t（至今 5 分钟）"))
        #expect(Prompting.stay(from: now, to: now.addingTimeInterval(20), current: false) == "")
        #expect(Prompting.stay(from: now, to: now.addingTimeInterval(20), current: true) == "（刚刚）")
        #expect(Prompting.stay(from: now, to: now.addingTimeInterval(3600), current: false) == "（1 小时）")
    }
}

@Suite struct MCPResourceTests {
    @Test func readsResources() async throws {
        let script = #"""
        import sys, json
        for line in sys.stdin:
            m = json.loads(line); mid = m.get("id")
            if mid is None: continue
            meth = m.get("method")
            if meth == "initialize": res = {"protocolVersion": "2025-06-18", "capabilities": {"resources": {}}}
            elif meth == "tools/list": res = {"tools": []}
            elif meth == "resources/read": res = {"contents": [{"uri": m["params"]["uri"], "text": "10:00 周会\n15:00 面试"}]}
            else: res = {}
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": mid, "result": res}) + "\n"); sys.stdout.flush()
        """#
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-res-\(UUID().uuidString).py")
        try Data(script.utf8).write(to: url)
        let client = try MCPClient.make(name: "cal", config: MCPServerConfig(command: "python3", args: [url.path]))
        try await client.connect()
        #expect(await client.readResource("calendar://today") == "10:00 周会\n15:00 面试")
        await client.close()
    }
}

@Suite struct ExtraBodyTests {
    @Test func decodesAndMergesIntoBody() throws {
        let json = #"{"roles":{"watcher":{"provider":"deepseek","model":"m","extraBody":{"thinking":{"type":"disabled"},"top_k":5,"flag":true}}}}"#
        let cfg = try ConfigCodec.decode(Data(json.utf8))
        let extra = try #require(cfg.roles.watcher.extraBody)
        #expect(extra["thinking"] == .object(["type": .string("disabled")]))
        // Round-trips through config encoding.
        #expect(try ConfigCodec.decode(ConfigCodec.encode(cfg)).roles.watcher.extraBody == extra)

        var req = LLMRequest(model: "m", system: "s", messages: [.user("hi")])
        req.extraBodyJSON = String(decoding: try JSON.data(extra.mapValues(\.any)), as: UTF8.self)
        let body = req.merged(into: OpenAICompatibleProvider.body(req, vision: true, tools: true, jsonSchema: false))
        #expect((body["thinking"] as? [String: Any])?["type"] as? String == "disabled")
        #expect(body["top_k"] as? Int == 5 && body["flag"] as? Bool == true)
        #expect(body["model"] as? String == "m" && body["stream"] as? Bool == true)   // original fields intact
    }

    @Test func noExtraBodyLeavesBodyUnchanged() {
        let req = LLMRequest(model: "m", system: "", messages: [.user("x")])
        let b = AnthropicProvider.body(req)
        #expect(NSDictionary(dictionary: req.merged(into: b)).isEqual(to: b))
    }
}
