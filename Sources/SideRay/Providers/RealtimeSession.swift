import Foundation

/// Full-duplex speech-to-speech session (OpenAI Realtime over WebSocket). The `RealtimeSession`
/// protocol is the extension point for other live APIs (e.g. Gemini Live).
enum RealtimeEvent: Equatable, Sendable {
    case sessionReady
    case audioDelta(Data)            // PCM16 mono 24 kHz
    case transcriptDelta(String)     // assistant speech/text, incremental
    case userTranscript(String)      // what the user said (final)
    case speechStarted               // user began talking → barge-in
    case speechStopped
    case responseDone
    case error(String)
    case other(String)
}

protocol RealtimeSession: AnyObject, Sendable {
    func connect(instructions: String) async throws -> AsyncStream<RealtimeEvent>
    func appendAudio(_ pcm16: Data)
    func sendImage(_ jpeg: Data)
    func cancelResponse()
    func close()
}

/// Pure JSON encoding/decoding of Realtime messages (unit-tested).
enum RealtimeCodec {
    static let sampleRate: Double = 24_000

    static func sessionUpdate(instructions: String, voice: String, transcriptionModel: String = "gpt-4o-mini-transcribe") -> Data {
        json([
            "type": "session.update",
            "session": [
                "type": "realtime",
                "instructions": instructions,
                "output_modalities": ["audio"],
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24000],
                        "transcription": ["model": transcriptionModel],
                        "turn_detection": ["type": "server_vad", "create_response": true, "interrupt_response": true,
                                           "silence_duration_ms": 450],
                    ],
                    "output": ["format": ["type": "audio/pcm", "rate": 24000], "voice": voice],
                ],
            ] as [String: Any],
        ])
    }

    static func appendAudio(_ pcm16: Data) -> Data {
        json(["type": "input_audio_buffer.append", "audio": pcm16.base64EncodedString()])
    }

    static func cancelResponse() -> Data { json(["type": "response.cancel"]) }

    static func userImage(_ jpeg: Data) -> Data {
        json(["type": "conversation.item.create",
              "item": ["type": "message", "role": "user",
                       "content": [["type": "input_image", "image_url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]]] as [String: Any]])
    }

    static func userText(_ text: String) -> Data {
        json(["type": "conversation.item.create",
              "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]] as [String: Any]])
    }

    static func createResponse() -> Data { json(["type": "response.create"]) }

    /// Accepts both GA names (`response.output_audio.delta`) and beta names (`response.audio.delta`).
    static func decode(_ text: String) -> RealtimeEvent {
        guard let o = JSON.dict(text), let type = o["type"] as? String else { return .other("unparsable") }
        switch type {
        case "session.created", "session.updated": return .sessionReady
        case "response.output_audio.delta", "response.audio.delta":
            return (o["delta"] as? String).flatMap { Data(base64Encoded: $0) }.map(RealtimeEvent.audioDelta) ?? .other(type)
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta", "response.output_text.delta", "response.text.delta":
            return .transcriptDelta(o["delta"] as? String ?? "")
        case "conversation.item.input_audio_transcription.completed":
            return .userTranscript(o["transcript"] as? String ?? "")
        case "input_audio_buffer.speech_started": return .speechStarted
        case "input_audio_buffer.speech_stopped": return .speechStopped
        case "response.done": return .responseDone
        case "error":
            let e = o["error"] as? [String: Any]
            return .error((e?["message"] as? String) ?? (e?["code"] as? String) ?? text)
        default: return .other(type)
        }
    }

    /// https://…/v1 + model → wss://…/v1/realtime?model=…
    static func url(base: String, model: String) -> URL? {
        var b = base
        while b.hasSuffix("/") { b.removeLast() }
        if b.hasPrefix("https://") { b = "wss://" + b.dropFirst(8) } else if b.hasPrefix("http://") { b = "ws://" + b.dropFirst(7) }
        var c = URLComponents(string: b + "/realtime")
        c?.queryItems = [URLQueryItem(name: "model", value: model)]
        return c?.url
    }

    private static func json(_ o: [String: Any]) -> Data { (try? JSON.data(o)) ?? Data() }
}

final class OpenAIRealtimeSession: RealtimeSession, @unchecked Sendable {
    private let url: URL
    private let apiKey: String
    private let voice: String
    private let session = URLSession(configuration: .ephemeral)
    private var task: URLSessionWebSocketTask?
    private let lock = NSLock()

    init(url: URL, apiKey: String, voice: String) {
        self.url = url
        self.apiKey = apiKey
        self.voice = voice
    }

    func connect(instructions: String) async throws -> AsyncStream<RealtimeEvent> {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let t = session.webSocketTask(with: req)
        t.maximumMessageSize = 16 * 1024 * 1024
        lock.withLock { task = t }
        t.resume()
        let (stream, cont) = AsyncStream<RealtimeEvent>.makeStream()
        receive(t, cont)
        try await t.send(.string(String(decoding: RealtimeCodec.sessionUpdate(instructions: instructions, voice: voice), as: UTF8.self)))
        return stream
    }

    private func receive(_ t: URLSessionWebSocketTask, _ cont: AsyncStream<RealtimeEvent>.Continuation) {
        t.receive { [weak self] result in
            switch result {
            case .success(.string(let s)):
                cont.yield(RealtimeCodec.decode(s))
                self?.receive(t, cont)
            case .success(.data(let d)):
                cont.yield(RealtimeCodec.decode(String(decoding: d, as: UTF8.self)))
                self?.receive(t, cont)
            case .success:
                self?.receive(t, cont)
            case .failure(let e):
                cont.yield(.error(e.localizedDescription))
                cont.finish()
            }
        }
    }

    /// Diagnostics: send an already-encoded client event.
    func sendRaw(_ data: Data) { send(data) }

    private func send(_ data: Data) {
        guard let t = lock.withLock({ task }) else { return }
        t.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    func appendAudio(_ pcm16: Data) { send(RealtimeCodec.appendAudio(pcm16)) }
    func sendImage(_ jpeg: Data) { send(RealtimeCodec.userImage(jpeg)) }
    func cancelResponse() { send(RealtimeCodec.cancelResponse()) }

    func close() {
        lock.withLock { task }?.cancel(with: .normalClosure, reason: nil)
        lock.withLock { task = nil }
        session.invalidateAndCancel()
    }
}
