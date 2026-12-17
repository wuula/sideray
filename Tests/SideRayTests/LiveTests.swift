import Foundation
import Testing
@testable import SideRay

// MARK: - Codec

@Suite struct LiveCodecTests {
    @Test func urlDefaultsToGoogleAndAcceptsCustomBase() {
        let u = LiveCodec.url(base: nil, key: "K")!.absoluteString
        #expect(u == "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=K")
        let c = LiveCodec.url(base: "https://proxy.example.com/v1beta/", key: "K")!.absoluteString
        #expect(c.hasPrefix("wss://proxy.example.com/ws/google.ai.") && c.hasSuffix("?key=K"))
        #expect(LiveCodec.url(base: "http://127.0.0.1:9000", key: "K")!.absoluteString.hasPrefix("ws://127.0.0.1:9000/ws/"))
    }

    @Test func setupAsksForTextAndCarriesResumeHandle() throws {
        let o = try #require(JSON.dict(LiveCodec.setup(model: "gemini-4-live", system: "SYS", resumeHandle: "h1")))
        let setup = try #require(o["setup"] as? [String: Any])
        #expect(setup["model"] as? String == "models/gemini-4-live")
        #expect((setup["generationConfig"] as? [String: Any])?["responseModalities"] as? [String] == ["TEXT"])
        #expect(((setup["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String == "SYS")
        #expect((setup["sessionResumption"] as? [String: Any])?["handle"] as? String == "h1")
        #expect(setup["contextWindowCompression"] != nil)
        let fresh = try #require(JSON.dict(LiveCodec.setup(model: "models/x", system: "", resumeHandle: nil))?["setup"] as? [String: Any])
        #expect(fresh["model"] as? String == "models/x" && (fresh["sessionResumption"] as? [String: Any])?.isEmpty == true)
    }

    @Test func frameAndTurnShapes() throws {
        let f = try #require(JSON.dict(LiveCodec.frame(Data([1, 2, 3])))?["realtimeInput"] as? [String: Any])
        #expect((f["video"] as? [String: Any])?["mimeType"] as? String == "image/jpeg")
        #expect((f["video"] as? [String: Any])?["data"] as? String == "AQID")
        let t = try #require(JSON.dict(LiveCodec.turn("hi"))?["clientContent"] as? [String: Any])
        #expect(t["turnComplete"] as? Bool == true)
    }

    @Test func decodesServerMessages() {
        #expect(LiveCodec.decode(#"{"setupComplete":{}}"#) == [.setupComplete])
        #expect(LiveCodec.decode(#"{"serverContent":{"modelTurn":{"parts":[{"text":"想一下","thought":true},{"text":"{\"speak\":"}]}}}"#)
                == [.text(#"{"speak":"#)])                                   // thoughts are dropped
        #expect(LiveCodec.decode(#"{"serverContent":{"turnComplete":true},"usageMetadata":{"promptTokenCount":900,"totalTokenCount":950}}"#)
                == [.turnComplete, .usage(prompt: 900, total: 950)])
        #expect(LiveCodec.decode(#"{"goAway":{"timeLeft":"10s"}}"#) == [.goAway])
        #expect(LiveCodec.decode(#"{"sessionResumptionUpdate":{"newHandle":"h2","resumable":true}}"#) == [.resumeHandle("h2")])
        #expect(LiveCodec.decode(#"{"sessionResumptionUpdate":{"newHandle":"","resumable":false}}"#).isEmpty)
        #expect(LiveCodec.decode("not json").isEmpty)
    }
}

// MARK: - Session (fake transport)

final class FakeLive: LiveTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var cont: AsyncStream<String>.Continuation?
    private(set) var sent: [String] = []
    /// Scripted server: called for every client message.
    var onSend: (String, FakeLive) -> Void

    init(onSend: @escaping (String, FakeLive) -> Void) { self.onSend = onSend }

    func open() async throws -> AsyncStream<String> {
        let (s, c) = AsyncStream<String>.makeStream()
        lock.withLock { cont = c }
        return s
    }
    func send(_ text: String) async throws {
        lock.withLock { sent.append(text) }
        onSend(text, self)
    }
    func push(_ s: String) { lock.withLock { cont }?.yield(s) }
    func end() { lock.withLock { cont }?.finish() }
    func close() { end() }
    var closeInfo: String? { "close 1000 test" }
    var sentKinds: [String] {
        lock.withLock { sent }.map { $0.contains("\"setup\"") ? "setup" : $0.contains("realtimeInput") ? "frame" : "turn" }
    }
}

/// Creates a new FakeLive per connection and remembers them.
final class FakeLiveFactory: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var made: [FakeLive] = []
    var answer = #"{"prevHandled":"unclear","seen":"终端 ssh 被拒","speak":true,"needsDeepLook":false,"urgency":"medium","topic":"报错","sameAs":0,"reason":"r","line":"8123 端口被拒"}"#
    var replySetup = true
    var replyTurns = true

    func make() -> LiveTransport {
        let t = FakeLive { [self] msg, t in
            if msg.contains("\"setup\""), replySetup {
                t.push(#"{"setupComplete":{}}"#)
                t.push(#"{"sessionResumptionUpdate":{"newHandle":"H\#(lock.withLock { made.count })","resumable":true}}"#)
            } else if msg.contains("clientContent"), replyTurns {
                // Stream the answer in small pieces, like the real server.
                var rest = Substring(answer)
                while !rest.isEmpty {
                    let piece = rest.prefix(17); rest = rest.dropFirst(17)
                    let escaped = String(data: try! JSONSerialization.data(withJSONObject: [String(piece)]), encoding: .utf8)!.dropFirst().dropLast()
                    t.push(#"{"serverContent":{"modelTurn":{"parts":[{"text":\#(escaped)}]}}}"#)
                }
                t.push(#"{"serverContent":{"turnComplete":true}}"#)
            }
        }
        lock.withLock { made.append(t) }
        return t
    }
}

@Suite struct LiveSessionTests {
    func session(_ f: FakeLiveFactory, setupTimeout: Double = 2) -> LiveWatchSession {
        LiveWatchSession(model: "m", setupTimeout: setupTimeout) { f.make() }
    }

    @Test func frameThenDecisionOverOneConnection() async throws {
        let f = FakeLiveFactory()
        let s = session(f)
        await s.pushFrame(Data([0xFF]), system: "SYS")
        let d = try #require(await s.ask("[触发原因] keyframe", system: "SYS", timeout: 3))
        #expect(d.speak && d.line == "8123 端口被拒" && d.seen == "终端 ssh 被拒")
        #expect(f.made.count == 1 && f.made[0].sentKinds == ["setup", "frame", "turn"])
        #expect(await s.framesSent == 1)
    }

    @Test func resumesWithHandleAfterIdleDisconnect() async throws {
        let f = FakeLiveFactory()
        let s = session(f)
        await s.pushFrame(Data([1]), system: "SYS")
        try await Task.sleep(for: .milliseconds(50))
        f.made[0].end()                                         // server dropped us (120 s idle)
        try await Task.sleep(for: .milliseconds(50))
        await s.pushFrame(Data([2]), system: "SYS")
        #expect(f.made.count == 2)
        let setup2 = f.made[1].sent.first ?? ""
        #expect(setup2.contains(#""handle":"H1""#))              // context continues where it left off
        #expect(await s.lastError == nil)
    }

    @Test func setupTimeoutFailsFastAndBacksOff() async {
        let f = FakeLiveFactory()
        f.replySetup = false
        let s = session(f, setupTimeout: 1)
        let t0 = Date()
        #expect(await s.ask("x", system: "SYS", timeout: 3) == nil)
        #expect(Date().timeIntervalSince(t0) < 2.5)
        #expect(await s.lastError?.contains("超时") == true)
        // Within the back-off window no new connection is attempted on every keyframe.
        await s.pushFrame(Data([1]), system: "SYS")
        #expect(await s.ask("x", system: "SYS", timeout: 1) == nil)
        #expect(f.made.count == 1)
    }

    @Test func turnTimeoutReturnsNilAndBusyUntilTurnCompletes() async {
        let f = FakeLiveFactory()
        f.replyTurns = false
        let s = session(f)
        #expect(await s.ask("x", system: "SYS", timeout: 1) == nil)       // no answer within the deadline
        #expect(await s.ask("y", system: "SYS", timeout: 1) == nil)       // previous turn still open → busy
        f.made[0].push(#"{"serverContent":{"turnComplete":true}}"#)
        try? await Task.sleep(for: .milliseconds(50))
        f.replyTurns = true
        #expect(await s.ask("z", system: "SYS", timeout: 2)?.speak == true)
    }

    @Test func goAwayReconnectsOnNextCall() async throws {
        let f = FakeLiveFactory()
        let s = session(f)
        await s.pushFrame(Data([1]), system: "SYS")
        f.made[0].push(#"{"goAway":{"timeLeft":"5s"}}"#)
        try await Task.sleep(for: .milliseconds(50))
        _ = await s.ask("x", system: "SYS", timeout: 2)
        #expect(f.made.count == 2 && f.made[1].sent.first?.contains(#""handle":"H1""#) == true)
    }

    @Test func closeDropsEverything() async {
        let f = FakeLiveFactory()
        let s = session(f)
        await s.pushFrame(Data([1]), system: "SYS")
        await s.close()
        #expect(await s.isReady == false)
        await s.pushFrame(Data([2]), system: "SYS")
        #expect(f.made.count == 2 && !(f.made[1].sent.first ?? "").contains("handle\":"))   // fresh session after a pause
    }
}

// MARK: - Config, factories, settings

@Suite struct OptionalRoleTests {
    @Test func enabledFlagDefaultsToOnAndRoundTrips() throws {
        let c = try JSONDecoder().decode(SideRayConfig.self, from: Data(#"""
        {"roles":{"realtime":{"provider":"openai","model":"gpt-realtime"},
                  "live":{"provider":"gemini-live","model":"gemini-4-live","enabled":false}}}
        """#.utf8))
        #expect(c.roles.realtime?.isOn == true)                 // configs from before the flag keep working
        #expect(c.roles.live?.isOn == false && c.roles.live?.model == "gemini-4-live")
        let again = try JSONDecoder().decode(SideRayConfig.self, from: JSONEncoder().encode(c))
        #expect(again.roles.live == c.roles.live && again.roles.realtime == c.roles.realtime)
        #expect(try JSONDecoder().decode(SideRayConfig.self, from: Data("{}".utf8)).roles.live == nil)
    }

    @Test func factoriesRespectTheSwitch() throws {
        var c = try JSONDecoder().decode(SideRayConfig.self, from: Data("{}".utf8))
        #expect(try LiveFactory.make(config: c) == nil)
        c.roles.live = RoleConfig(provider: "nokey-\(UUID().uuidString)", model: "", enabled: false)
        #expect(try LiveFactory.make(config: c) == nil)          // off → never even looks for a key
        c.roles.live?.enabled = true
        #expect(throws: LLMError.self) { try LiveFactory.make(config: c) }   // on but no key → reported
        c.roles.realtime = RoleConfig(provider: "openai", model: "gpt-realtime", enabled: false)
        #expect(throws: LLMError.self) { try RealtimeFactory.make(config: c) }
    }

    @Test func helpTextsCoverWhatCostsAndWhatLeavesTheMachine() {
        for h in [SettingsHelp.realtimeVoice, .liveScreen] {
            #expect(!h.title.isEmpty && h.text.contains("费用") && h.text.contains("隐私") && h.text.contains("需要"))
        }
        #expect(SettingsHelp.liveScreen.text.contains("自动退回"))
    }
}

@Suite @MainActor struct LiveSettingsTests {
    func model() throws -> SettingsModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("srlive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return SettingsModel(store: ConfigStore(url: dir.appendingPathComponent("config.json")), state: AppState())
    }

    @Test func offByDefault() throws {
        let m = try model()
        #expect(!m.realtimeOn && !m.liveOn && m.config.roles.realtime == nil && m.config.roles.live == nil)
    }

    @Test func switchingOnCreatesDefaultsAndOffKeepsThem() throws {
        let m = try model()
        m.liveOn = true
        #expect(m.config.roles.live?.model == LiveCodec.defaultModel && m.config.providers[SettingsModel.liveName]?.type == .gemini)
        m.liveModel = "gemini-4-live"
        m.liveOn = false
        #expect(!m.liveOn && m.config.roles.live?.model == "gemini-4-live")   // settings survive switching off
        m.liveOn = true
        #expect(m.liveModel == "gemini-4-live")

        m.realtimeOn = true
        #expect(m.realtimeURL == "https://api.openai.com/v1" && m.realtimeModel == "gpt-realtime")
        #expect(m.usages(of: SettingsModel.realtimeName) == ["实时语音"] && m.usages(of: SettingsModel.liveName) == ["实时画面"])
        m.realtimeOn = false
        #expect(m.config.roles.realtime?.enabled == false && m.realtimeModel == "gpt-realtime")
    }
}
