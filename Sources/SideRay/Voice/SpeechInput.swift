import AVFoundation
import Speech

/// On-device speech-to-text with SpeechAnalyzer / SpeechTranscriber (macOS 26+).
/// Audio flows: AVAudioEngine tap (audio thread) → AnalyzerInputConverter → AsyncStream → analyzer.
@MainActor
final class SpeechInput {
    enum InputError: Error, CustomStringConvertible {
        case micDenied, speechDenied, unsupportedLocale(String), modelDownloadFailed(String)
        var description: String {
            switch self {
            case .micDenied: L10n.s("没有麦克风权限", "Microphone permission denied")
            case .speechDenied: L10n.s("没有语音识别权限", "Speech recognition permission denied")
            case .unsupportedLocale(let l): L10n.s("本机语音识别不支持 \(l)", "On-device speech recognition does not support \(l)")
            case .modelDownloadFailed(let m): L10n.s("语音模型下载失败：\(m)", "Failed to download speech model: \(m)")
            }
        }
    }

    var onPartial: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: ConverterBox?
    private var resultsTask: Task<Void, Never>?
    private var finalized = ""
    private var volatile = ""
    private(set) var isRunning = false

    enum Source { case microphone, external(AVAudioFormat) }

    /// `.external` = caller pushes buffers via `feed(_:)` (self-test: TTS → STT round trip).
    func start(locale: String, source: Source = .microphone) async throws {
        guard !isRunning else { return }
        if case .microphone = source { try await Self.ensurePermissions() }

        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)) else {
            throw InputError.unsupportedLocale(locale)
        }
        let transcriber = SpeechTranscriber(locale: loc, preset: .progressiveTranscription)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onStatus?(L10n.s("首次使用，正在下载本地语音模型…", "First use: downloading on-device speech model…"))
            do { try await req.downloadAndInstall() } catch { throw InputError.modelDownloadFailed("\(error)") }
        }

        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw InputError.unsupportedLocale(locale)
        }
        var engine: AVAudioEngine?
        let inFormat: AVAudioFormat
        switch source {
        case .microphone:
            engine = AVAudioEngine()
            inFormat = engine!.inputNode.outputFormat(forBus: 0)
        case .external(let f):
            inFormat = f
        }
        guard let conv = ConverterBox(from: inFormat, to: analyzerFormat) else {
            throw InputError.modelDownloadFailed(L10n.s("无法从 \(inFormat) 转换到 \(analyzerFormat)", "Cannot convert audio from \(inFormat) to \(analyzerFormat)"))
        }
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        finalized = ""
        volatile = ""
        resultsTask = Task { [weak self] in
            do {
                for try await r in transcriber.results {
                    let text = String(r.text.characters)
                    guard let self else { return }
                    if r.isFinal { self.finalized += text; self.volatile = "" } else { self.volatile = text }
                    self.onPartial?(self.finalized + self.volatile)
                }
            } catch {
                Log.app.error("transcriber results: \(String(describing: error), privacy: .public)")
            }
        }
        try await analyzer.start(inputSequence: stream)

        if let engine {
            Self.installTap(on: engine.inputNode, converter: conv, continuation: cont)
            engine.prepare()
            try engine.start()
        }

        self.engine = engine
        self.analyzer = analyzer
        self.input = cont
        self.converter = conv
        isRunning = true
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        if let out = converter?.convert(buffer) { input?.yield(AnalyzerInput(buffer: out)) }
    }

    /// Stop listening and return the final transcript.
    func stop() async -> String {
        guard isRunning else { return "" }
        isRunning = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        input?.finish()
        input = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        analyzer = nil
        resultsTask = nil
        converter = nil
        return (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        guard isRunning else { return }
        isRunning = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        input?.finish()
        input = nil
        resultsTask?.cancel()
        let a = analyzer
        Task { await a?.cancelAndFinishNow() }
        analyzer = nil
        converter = nil
    }

    /// Runs on the realtime audio thread — must not be main-actor isolated.
    nonisolated private static func installTap(on node: AVAudioInputNode, converter: ConverterBox,
                                               continuation: AsyncStream<AnalyzerInput>.Continuation) {
        let format = node.outputFormat(forBus: 0)
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
            if let out = converter.convert(buffer) { continuation.yield(AnalyzerInput(buffer: out)) }
        }
    }

    static func ensureMicPermission() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw InputError.micDenied }
        default: throw InputError.micDenied
        }
    }

    static func ensurePermissions() async throws {
        try await ensureMicPermission()
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: break
        case .notDetermined:
            let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
            guard status == .authorized else { throw InputError.speechDenied }
        default: throw InputError.speechDenied
        }
    }
}

/// Mic format → analyzer format (sample rate / channels). Only used from the audio tap thread.
/// (AnalyzerInputConverter would do this, but it requires macOS 27; we support 26.)
final class ConverterBox: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let outFormat: AVAudioFormat

    init?(from: AVAudioFormat, to: AVAudioFormat) {
        guard let c = AVAudioConverter(from: from, to: to) else { return nil }
        converter = c
        outFormat = to
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied { inputStatus.pointee = .noDataNow; return nil }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}
