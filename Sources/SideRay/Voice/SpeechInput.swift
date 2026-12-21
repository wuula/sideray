import AVFoundation
import Speech

/// On-device speech-to-text: uses SpeechAnalyzer / SpeechTranscriber on macOS 26+,
/// and falls back to SFSpeechRecognizer (preferring on-device) on macOS 15.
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

    enum Source { case microphone, external(AVAudioFormat) }

    private var backend: (any SpeechBackend)?
    private(set) var isRunning = false
    private var starting = false
    private var generation = 0

    /// `.external` = caller pushes buffers via `feed(_:)` (self-test: TTS → STT round trip).
    func start(locale: String, source: Source = .microphone) async throws {
        guard !isRunning, !starting else { return }
        starting = true
        generation += 1
        let gen = generation
        defer { if gen == generation { starting = false } }

        if case .microphone = source { try await Self.ensurePermissions() }
        guard gen == generation else { return }

        let engine: any SpeechBackend
        if #available(macOS 26, *) {
            engine = ModernSpeechBackend()
        } else {
            engine = LegacySpeechBackend()
        }
        try await engine.start(
            locale: locale, source: source,
            onPartial: { [weak self] t in self?.onPartial?(t) },
            onStatus: { [weak self] s in self?.onStatus?(s) }
        )
        guard gen == generation else {
            engine.cancel()
            return
        }
        backend = engine
        isRunning = true
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        backend?.feed(buffer)
    }

    /// Stop listening and return the final transcript.
    func stop() async -> String {
        generation += 1
        starting = false
        guard isRunning, let b = backend else { return "" }
        isRunning = false
        backend = nil
        return await b.stop()
    }

    func cancel() {
        generation += 1
        starting = false
        guard isRunning, let b = backend else { return }
        isRunning = false
        backend = nil
        b.cancel()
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

@MainActor
private protocol SpeechBackend: AnyObject {
    func start(locale: String, source: SpeechInput.Source,
               onPartial: @escaping @MainActor (String) -> Void,
               onStatus: @escaping @MainActor (String) -> Void) async throws
    func feed(_ buffer: AVAudioPCMBuffer)
    func stop() async -> String
    func cancel()
}

// MARK: - macOS 26+ (SpeechAnalyzer / SpeechTranscriber)

@available(macOS 26, *)
@MainActor
private final class ModernSpeechBackend: SpeechBackend {
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: ConverterBox?
    private var resultsTask: Task<Void, Never>?
    private var finalized = ""
    private var volatile = ""

    func start(locale: String, source: SpeechInput.Source,
               onPartial: @escaping @MainActor (String) -> Void,
               onStatus: @escaping @MainActor (String) -> Void) async throws {
        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)) else {
            throw SpeechInput.InputError.unsupportedLocale(locale)
        }
        let transcriber = SpeechTranscriber(locale: loc, preset: .progressiveTranscription)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onStatus(L10n.s("首次使用，正在下载本地语音模型…", "First use: downloading on-device speech model…"))
            do { try await req.downloadAndInstall() } catch { throw SpeechInput.InputError.modelDownloadFailed("\(error)") }
        }

        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechInput.InputError.unsupportedLocale(locale)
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
            throw SpeechInput.InputError.modelDownloadFailed(L10n.s("无法从 \(inFormat) 转换到 \(analyzerFormat)", "Cannot convert audio from \(inFormat) to \(analyzerFormat)"))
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
                    onPartial(self.finalized + self.volatile)
                }
            } catch {
                Log.app.error("transcriber results: \(String(describing: error), privacy: .public)")
            }
        }
        try await analyzer.start(inputSequence: stream)

        if let engine {
            Self.installTap(on: engine.inputNode, converter: conv, continuation: cont)
            engine.prepare()
            do {
                try engine.start()
            } catch {
                engine.inputNode.removeTap(onBus: 0)
                cont.finish()
                resultsTask?.cancel()
                resultsTask = nil
                Task { await analyzer.cancelAndFinishNow() }
                throw error
            }
        }

        self.engine = engine
        self.analyzer = analyzer
        self.input = cont
        self.converter = conv
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        if let out = converter?.convert(buffer) { input?.yield(AnalyzerInput(buffer: out)) }
    }

    func stop() async -> String {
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
}

// MARK: - macOS 15 fallback (SFSpeechRecognizer)

@MainActor
private final class LegacySpeechBackend: SpeechBackend {
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latestText = ""
    private var finished = false
    private var finishWaiter: CheckedContinuation<Void, Never>?

    func start(locale: String, source: SpeechInput.Source,
               onPartial: @escaping @MainActor (String) -> Void,
               onStatus: @escaping @MainActor (String) -> Void) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw SpeechInput.InputError.unsupportedLocale(locale)
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        latestText = ""
        finished = false
        self.recognizer = recognizer
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = (result?.isFinal ?? false) || error != nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let text, !text.isEmpty {
                    self.latestText = text
                    onPartial(text)
                }
                if isFinal {
                    self.finished = true
                    self.resumeFinishWaiter()
                }
            }
        }
        if case .microphone = source {
            let eng = AVAudioEngine()
            Self.installTap(on: eng.inputNode, request: RequestBox(req))
            eng.prepare()
            do {
                try eng.start()
            } catch {
                eng.inputNode.removeTap(onBus: 0)
                req.endAudio()
                task?.cancel()
                task = nil
                self.recognizer = nil
                throw error
            }
            engine = eng
        }
        request = req
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        request?.append(buffer)
    }

    func stop() async -> String {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        if !finished {
            let timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                self?.resumeFinishWaiter()
            }
            await withCheckedContinuation { c in
                if finished {
                    c.resume()
                } else {
                    finishWaiter = c
                }
            }
            timeout.cancel()
        }
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        return latestText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resumeFinishWaiter() {
        let w = finishWaiter
        finishWaiter = nil
        w?.resume()
    }

    func cancel() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        finished = true
        resumeFinishWaiter()
    }

    nonisolated private static func installTap(on node: AVAudioInputNode, request: RequestBox) {
        let format = node.outputFormat(forBus: 0)
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
            request.append(buffer)
        }
    }
}

private final class RequestBox: @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest
    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
}

/// Mic format → analyzer format (sample rate / channels). Only used from the audio tap thread.
/// (AnalyzerInputConverter would do this, but it requires macOS 27; we support 15+.)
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
