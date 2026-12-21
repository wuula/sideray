import AVFoundation

/// Full-duplex voice mode: mic → 24 kHz PCM16 → Realtime session; model audio → speaker.
/// Echo cancellation via the system voice-processing I/O; speaking over the model interrupts it.
@MainActor
final class RealtimeVoice {
    var onCaption: ((String) -> Void)?
    var onEnd: ((String?) -> Void)?          // error message, or nil for a normal stop
    /// Latest screen image to share when the user starts a turn (respecting privacy upstream).
    var latestImage: () -> Keyframe? = { nil }

    private var session: RealtimeSession?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var eventsTask: Task<Void, Never>?
    private var assistantText = ""
    private var lastSentImageHash: DHash?
    private var lastError: String?
    private var generation = 0
    private(set) var isActive = false

    nonisolated private static let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: RealtimeCodec.sampleRate,
                                           channels: 1, interleaved: true)!
    nonisolated static let playback = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: RealtimeCodec.sampleRate,
                                               channels: 1, interleaved: false)!

    func start(session: RealtimeSession, instructions: String) async {
        guard !isActive else { return }
        isActive = true
        lastError = nil
        generation += 1
        let gen = generation
        do {
            try await SpeechInput.ensureMicPermission()
            guard gen == generation else { session.close(); return }
            let events = try await session.connect(instructions: instructions)
            guard gen == generation else { session.close(); return }
            self.session = session
            try startAudio(session: session)
            onCaption?(L10n.s("🔴 实时对话中（再按一次结束）", "🔴 Live call active (press again to end)"))
            if let kf = latestImage() { session.sendImage(kf.jpeg); lastSentImageHash = kf.hash }
            eventsTask = Task { [weak self] in
                for await ev in events { self?.handle(ev) }
                guard let self, self.generation == gen else { return }
                self.stop(error: self.lastError)
            }
        } catch {
            guard gen == generation else { session.close(); return }
            isActive = false
            self.session = nil
            session.close()
            onEnd?("\(error)")
        }
    }

    func stop(error: String? = nil) {
        guard isActive || session != nil else { return }
        generation += 1
        isActive = false
        lastError = nil
        eventsTask?.cancel()
        eventsTask = nil
        engine?.inputNode.removeTap(onBus: 0)
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        session?.close()
        session = nil
        onEnd?(error)
    }

    private func handle(_ ev: RealtimeEvent) {
        switch ev {
        case .audioDelta(let pcm):
            enqueue(pcm)
        case .transcriptDelta(let t):
            assistantText += t
            onCaption?(assistantText)
        case .userTranscript(let t):
            if !t.isEmpty { onCaption?("🎙 " + t) }
        case .speechStarted:
            // Barge-in: drop whatever is still queued for playback; the server cancels the response.
            player?.stop()
            player?.play()
            assistantText = ""
            if let kf = latestImage(), kf.hash != lastSentImageHash {
                session?.sendImage(kf.jpeg)
                lastSentImageHash = kf.hash
            }
        case .responseDone:
            assistantText = ""
        case .error(let m):
            Log.app.error("realtime: \(m, privacy: .public)")
            lastError = m
            onCaption?("⚠︎ " + m)
        case .sessionReady, .speechStopped, .other:
            break
        }
    }

    private func startAudio(session: RealtimeSession) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)        // AEC so the model doesn't hear itself
        let micFormat = input.outputFormat(forBus: 0)
        guard let conv = ConverterBox(from: micFormat, to: Self.wire) else { throw SpeechInput.InputError.micDenied }
        Self.installTap(on: input, converter: conv, session: session)

        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playback)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        player.play()
        self.engine = engine
        self.player = player
    }

    nonisolated private static func installTap(on node: AVAudioInputNode, converter: ConverterBox, session: RealtimeSession) {
        node.installTap(onBus: 0, bufferSize: 2400, format: node.outputFormat(forBus: 0)) { @Sendable buffer, _ in
            guard let out = converter.convert(buffer), let ch = out.int16ChannelData else { return }
            session.appendAudio(Data(bytes: ch[0], count: Int(out.frameLength) * 2))
        }
    }

    /// PCM16 → Float32 buffer → player queue.
    private func enqueue(_ pcm: Data) {
        guard let player, let buf = Self.floatBuffer(fromPCM16: pcm) else { return }
        player.scheduleBuffer(buf, completionHandler: nil)
    }

    nonisolated static func floatBuffer(fromPCM16 pcm: Data) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: playback, frameCapacity: AVAudioFrameCount(frames)),
              let dst = buf.floatChannelData?[0] else { return nil }
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<frames { dst[i] = Float(Int16(littleEndian: src[i])) / 32768 }
        }
        buf.frameLength = AVAudioFrameCount(frames)
        return buf
    }
}

enum RealtimeFactory {
    /// Builds a session from `roles.realtime` (an OpenAI-compatible provider + realtime model).
    static func make(config: SideRayConfig) throws -> RealtimeSession {
        guard let role = config.roles.realtime, role.isOn else {
            throw LLMError.stream(L10n.s("实时语音没有开启（设置 → 实时）", "Realtime voice is off (Settings → Live)"))
        }
        guard let pc = config.providers[role.provider] else { throw LLMError.unknownProvider(role.provider) }
        guard let key = KeyStore.apiKey(for: role.provider) else { throw LLMError.noAPIKey(provider: role.provider) }
        let base = pc.baseURL ?? "https://api.openai.com/v1"
        guard let url = RealtimeCodec.url(base: base, model: role.model) else { throw LLMError.stream("bad baseURL \(base)") }
        return OpenAIRealtimeSession(url: url, apiKey: key, voice: config.voice.realtimeVoice)
    }

    /// Settings "测试": connect, send one text turn (no microphone needed), time the first reply.
    static func probe(config: SideRayConfig, timeout: TimeInterval = 15) async -> String {
        var cfg = config
        cfg.roles.realtime?.enabled = true
        let session: RealtimeSession
        do { session = try make(config: cfg) } catch { return "✗ \(error)" }
        defer { session.close() }
        guard let s = session as? OpenAIRealtimeSession else { return L10n.s("✗ 不支持的会话类型", "✗ Unsupported session type") }
        let t0 = Date()
        do {
            let events = try await s.connect(instructions: L10n.s("你是 SideRay。用一句很短的中文回答。", "You are SideRay. Reply in one very short English sentence."))
            return await withTaskGroup(of: String.self) { group in
                group.addTask {
                    var asked: Date?
                    var transcript = ""
                    for await ev in events {
                        switch ev {
                        case .sessionReady where asked == nil:
                            asked = Date()
                            s.sendRaw(RealtimeCodec.userText(L10n.s("说一句“你好”。", "Say \"hello\".")))
                            s.sendRaw(RealtimeCodec.createResponse())
                        case .audioDelta, .transcriptDelta:
                            if case .transcriptDelta(let t) = ev { transcript += t }
                            if let a = asked {
                                let connect = Int(a.timeIntervalSince(t0) * 1000), first = Int(Date().timeIntervalSince(a) * 1000)
                                let snippet = transcript.isEmpty ? "" : L10n.s("（\(transcript)…）", " (\(transcript)…)")
                                return L10n.s("✓ 可用：连接 \(connect)ms，首个回复 \(first)ms", "✓ Ready: connect \(connect)ms, first reply \(first)ms") + snippet
                            }
                        case .error(let m): return "✗ \(m.prefix(160))"
                        case .responseDone:
                            return asked == nil
                                ? L10n.s("✗ 会话没有就绪", "✗ Session not ready")
                                : L10n.s("✗ 有回应但没有声音或文字", "✗ Response received without audio or text")
                        default: break
                        }
                    }
                    return L10n.s("✗ 连接被关闭", "✗ Connection closed")
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(timeout))
                    return L10n.s("✗ \(Int(timeout))s 内没有回复", "✗ No reply within \(Int(timeout))s")
                }
                let first = await group.next() ?? L10n.s("✗ 未知错误", "✗ Unknown error")
                group.cancelAll()
                s.close()                       // ends the event stream so the reader task finishes
                return first
            }
        } catch {
            return "✗ \(String(describing: error).prefix(160))"
        }
    }
}
