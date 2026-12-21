import AVFoundation

/// Splits streaming text into speakable chunks so TTS can start on the first sentence.
struct SentenceChunker {
    var softLimit = 40          // at this length, also break on commas
    var hardLimit = 90          // never hold more than this
    private var buffer = ""

    private static let hard: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "\n", "…"]
    private static let soft: Set<Character> = ["，", ",", "、", "：", ":"]

    mutating func push(_ text: String) -> [String] {
        buffer += text
        var out: [String] = []
        while let cut = nextCut() {
            let piece = String(buffer[..<cut])
            buffer = String(buffer[cut...])
            if let s = Self.speakable(piece) { out.append(s) }
        }
        return out
    }

    mutating func flush() -> [String] {
        defer { buffer = "" }
        return Self.speakable(buffer).map { [$0] } ?? []
    }

    private func nextCut() -> String.Index? {
        var count = 0
        var lastSoft: String.Index?
        for i in buffer.indices {
            count += 1
            let c = buffer[i]
            // "." only ends a sentence when followed by whitespace (avoid 3.14, file.txt).
            let isPeriod = c == "." && buffer.index(after: i) < buffer.endIndex && buffer[buffer.index(after: i)].isWhitespace
            if Self.hard.contains(c) || isPeriod { return buffer.index(after: i) }
            if Self.soft.contains(c) { lastSoft = buffer.index(after: i) }
            if count >= softLimit, let s = lastSoft { return s }
            if count >= hardLimit { return buffer.index(after: i) }
        }
        return nil
    }

    /// Drop markdown/code noise that sounds terrible when read aloud.
    static func speakable(_ s: String) -> String? {
        var t = s.replacingOccurrences(of: "```", with: " ")
        for ch in ["`", "*", "#", "_", ">", "|"] { t = t.replacingOccurrences(of: ch, with: "") }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.allSatisfy({ $0.isPunctuation || $0.isWhitespace }) ? nil : t
    }
}

/// Speaks the growing reply text sentence by sentence. Local AVSpeechSynthesizer by default (zero
/// latency); optional cloud TTS (OpenAI-compatible `/audio/speech`): every sentence is fetched as soon
/// as it is complete (in parallel) and played in order, so only the first one pays the network latency.
/// A sentence whose fetch fails is spoken by the local voice instead.
@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var chunker = SentenceChunker()
    private var fed = 0                    // characters of the reply already given to the chunker
    private var queued = 0                 // sentences not yet finished playing
    private var voice: AVSpeechSynthesisVoice?
    private var rate: Double = 1.08
    var onIdle: (() -> Void)?

    // Cloud mode
    struct Cloud: Sendable { let url: URL; let key: String?; let headers: [String: String]; let tts: CloudTTSConfig }
    private var cloud: Cloud?
    private var pending: [(text: String, audio: Task<Data?, Never>)] = []
    private var player: AVAudioPlayer?
    private var playing = false
    private var generation = 0

    var isSpeaking: Bool { queued > 0 }

    override init() {
        super.init()
        synth.delegate = self
        configure(locale: L10n.current.defaultVoiceLocale, identifier: nil)
    }

    func configure(locale: String, identifier: String?, rate: Double = 1.08, cloud: Cloud? = nil) {
        self.cloud = cloud
        self.rate = min(2, max(0.5, rate))
        if let identifier, let v = AVSpeechSynthesisVoice(identifier: identifier) { voice = v; return }
        let lang = locale.replacingOccurrences(of: "_", with: "-")
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == lang }
        voice = candidates.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: lang)
    }

    /// Start a new reply (drops anything still queued).
    func begin() {
        stop()
        chunker = SentenceChunker()
        fed = 0
    }

    func feed(fullText: String) {
        guard fullText.count > fed else { return }
        let delta = String(fullText.dropFirst(fed))
        fed = fullText.count
        chunker.push(delta).forEach(speak)
    }

    func finish() {
        chunker.flush().forEach(speak)
        if queued == 0 { onIdle?() }
    }

    func stop() {
        generation += 1
        queued = 0
        pending.forEach { $0.audio.cancel() }
        pending.removeAll()
        player?.stop()
        player = nil
        playing = false
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
    }

    private func speak(_ text: String) {
        queued += 1
        if let cloud {
            pending.append((text, Task.detached { await Self.fetch(text, cloud) }))
            if !playing { playNext() }
        } else {
            speakLocally(text)
        }
    }

    private final class TaggedUtterance: AVSpeechUtterance {
        let gen: Int
        init(string: String, gen: Int) {
            self.gen = gen
            super.init(string: string)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
    }

    private func speakLocally(_ text: String) {
        let u = TaggedUtterance(string: text, gen: generation)
        u.voice = voice
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(rate))
        u.preUtteranceDelay = 0
        u.postUtteranceDelay = 0.02
        synth.speak(u)
    }

    private func playNext() {
        guard !pending.isEmpty else { playing = false; return }
        playing = true
        let item = pending.removeFirst()
        let gen = generation
        Task {
            let data = await item.audio.value
            guard gen == self.generation else { return }
            if let data, let p = try? AVAudioPlayer(data: data) {
                p.delegate = self
                self.player = p
                if p.play() { return }
            }
            self.speakLocally(item.text)               // cloud failed → local voice for this sentence
        }
    }

    /// POST {base}/audio/speech → WAV bytes (nil on any failure; the caller falls back to local).
    nonisolated static func fetch(_ text: String, _ c: Cloud) async -> Data? {
        if case .success(let d) = await fetchResult(text, c) { return d }
        return nil
    }

    /// Same request, with a human-readable failure (for the settings "测试" button).
    nonisolated static func fetchResult(_ text: String, _ c: Cloud) async -> Result<Data, TTSFailure> {
        var body: [String: Any] = ["model": c.tts.model, "voice": c.tts.voice, "input": text, "response_format": "wav"]
        if let s = c.tts.speed { body["speed"] = s }
        if let i = c.tts.instructions, !i.isEmpty { body["instructions"] = i }
        guard let json = try? JSONSerialization.data(withJSONObject: body) else {
            return .failure(.init(L10n.s("请求编码失败", "Failed to encode request")))
        }
        var headers = c.headers
        if let key = c.key, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
        var req = HTTPStreaming.jsonRequest(url: c.url, headers: headers, body: json)
        req.timeoutInterval = 10
        let t0 = Date()
        do {
            let (data, resp) = try await HTTPStreaming.session.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, data.count > 44 else {
                let bodyText = String(decoding: data.prefix(200), as: UTF8.self)
                Metrics.log("tts_error", ["status": status, "body": bodyText])
                return .failure(.init(L10n.s("HTTP \(status)：\(bodyText.prefix(120))", "HTTP \(status): \(bodyText.prefix(120))")))
            }
            guard let probe = try? AVAudioPlayer(data: data), probe.prepareToPlay() else {
                let ct = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "unknown"
                Metrics.log("tts_error", ["error": "unplayable audio (\(ct), \(data.count) bytes)"])
                return .failure(.init(L10n.s("返回的音频格式无法播放（\(ct)）", "Returned audio format cannot be played (\(ct))")))
            }
            Metrics.log("tts", ["ms": Int(Date().timeIntervalSince(t0) * 1000), "chars": text.count, "bytes": data.count])
            return .success(data)
        } catch {
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                Metrics.log("tts_error", ["error": String(describing: error).prefix(200).description])
            }
            return .failure(.init(FallbackProvider.short(error)))
        }
    }

    struct TTSFailure: Error, Sendable {
        let message: String
        init(_ m: String) { message = m }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let gen = (u as? TaggedUtterance)?.gen
        Task { @MainActor in self.utteranceEnded(gen: gen) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        let gen = (u as? TaggedUtterance)?.gen
        Task { @MainActor in self.utteranceEnded(gen: gen) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        let pid = ObjectIdentifier(p)
        Task { @MainActor in self.playerEnded(pid) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ p: AVAudioPlayer, error: Error?) {
        let pid = ObjectIdentifier(p)
        Task { @MainActor in self.playerEnded(pid) }
    }

    private func playerEnded(_ pid: ObjectIdentifier) {
        guard let cur = player, ObjectIdentifier(cur) == pid else { return }
        player = nil
        utteranceEnded(gen: generation)
    }

    private func utteranceEnded(gen: Int?) {
        if let gen, gen != generation { return }
        guard queued > 0 else { return }
        queued -= 1
        if cloud != nil, playing { playNext() }
        if queued == 0 { playing = false; onIdle?() }
    }
}

/// Installed system voices worth offering in the menu (novelty / Eloquence voices filtered out).
enum VoiceCatalog {
    struct Entry: Equatable, Sendable {
        let identifier: String
        let name: String
        let language: String
        let quality: Int          // 1 standard, 2 enhanced, 3 premium
    }

    static var languages: [String] {
        L10n.isEnglish
            ? ["en-US", "en-GB", "zh-CN", "zh-TW", "zh-HK"]
            : ["zh-CN", "en-US", "en-GB", "zh-TW", "zh-HK"]
    }

    static func installed() -> [Entry] {
        let entries = AVSpeechSynthesisVoice.speechVoices().compactMap { v -> Entry? in
            // Skip novelty, Eloquence (Eddy/Flo/Grandma…) and the 1990s MacinTalk voices (Fred/Kathy/Ralph…).
            guard languages.contains(v.language), !v.voiceTraits.contains(.isNoveltyVoice),
                  !v.identifier.contains("eloquence"), !v.identifier.hasPrefix("com.apple.speech.synthesis.voice.")
            else { return nil }
            return Entry(identifier: v.identifier, name: v.name, language: v.language, quality: v.quality.rawValue)
        }
        return dedupe(entries.sorted(by: menuOrder))
    }

    /// Same voice in several sizes (compact / super-compact): keep the first, i.e. the best one.
    static func dedupe(_ sorted: [Entry]) -> [Entry] {
        var seen = Set<String>()
        return sorted.filter { seen.insert($0.language + "|" + $0.name).inserted }
    }

    /// Language (in `languages` order), then best quality first, then name.
    static func menuOrder(_ a: Entry, _ b: Entry) -> Bool {
        let la = languages.firstIndex(of: a.language) ?? 99, lb = languages.firstIndex(of: b.language) ?? 99
        if la != lb { return la < lb }
        if a.quality != b.quality { return a.quality > b.quality }
        if a.name != b.name { return a.name < b.name }
        return !a.identifier.contains("super-compact") && b.identifier.contains("super-compact")
    }

    static func qualityLabel(_ q: Int) -> String {
        q >= 3 ? L10n.s("高音质", "Premium") : q == 2 ? L10n.s("优化音质", "Enhanced") : L10n.s("标准", "Standard")
    }

    static func languageLabel(_ l: String) -> String {
        let map: [String: String] = L10n.isEnglish
            ? ["zh-CN": "Chinese", "en-US": "English (US)", "en-GB": "English (UK)", "zh-TW": "Chinese (TW)", "zh-HK": "Cantonese"]
            : ["zh-CN": "中文", "en-US": "英文（美）", "en-GB": "英文（英）", "zh-TW": "中文（台湾）", "zh-HK": "粤语"]
        return map[l] ?? l
    }
}
