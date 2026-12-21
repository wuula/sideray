import AppKit
import CoreMedia
import ScreenCaptureKit
import Synchronization
import VideoToolbox

struct Keyframe: Sendable {
    let jpeg: Data
    let width: Int
    let height: Int
    let quality: Double
    let hash: DHash
    let capturedAt: Date
    /// Display the image shows, in global top-left coordinates (points) — maps image pixels to screen points.
    var displayFrame: CGRect? = nil
}

/// Low-rate ScreenCaptureKit stream. The GPU scales frames to ≤1280px; per frame we only compute a
/// 17×16 dHash. JPEG encoding happens only for keyframes (screen changed significantly, then settled)
/// or on explicit request. Nothing is written to disk.
final class ScreenSensor: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Settings: Equatable, Sendable {
        var fps: Double
        var settle: Double
        var threshold: Int
        var maxLongSide: Int
        var maxBytes: Int
        var excludedBundleIDs: [String]
    }

    private let onKeyframe: @Sendable (Keyframe) -> Void
    private let onSkip: @Sendable (String) -> Void
    private let onStop: @Sendable (Error?) -> Void

    // Main-actor owned stream control.
    @MainActor private var stream: SCStream?
    @MainActor private var starting = false
    @MainActor private var startGeneration = 0
    @MainActor private var currentDisplayID: CGDirectDisplayID?
    @MainActor private(set) var settings: Settings?

    // Shared between main actor and capture queue.
    private struct Shared {
        var privacy: PrivacyDecision = .allow
        var settings: Settings?
        var displayFrame: CGRect?
    }
    private let shared = Mutex(Shared())

    // Capture-queue-only state.
    private let queue = DispatchQueue(label: "sideray.capture", qos: .utility)
    private var diff = FrameDiff(threshold: 10, settle: 1.2)
    private var latestBuffer: CVPixelBuffer?
    private var latestHash: DHash?
    private var tickScheduled = false

    init(onKeyframe: @escaping @Sendable (Keyframe) -> Void,
         onSkip: @escaping @Sendable (String) -> Void,
         onStop: @escaping @Sendable (Error?) -> Void) {
        self.onKeyframe = onKeyframe
        self.onSkip = onSkip
        self.onStop = onStop
    }

    // MARK: Control (main actor)

    @MainActor var isRunning: Bool { stream != nil }
    @MainActor var isStarting: Bool { starting }

    @MainActor
    func start(settings: Settings, preferredFrame: CGRect?) async throws {
        guard stream == nil, !starting else { return }
        guard CGPreflightScreenCaptureAccess() else { throw SensorError.noPermission }
        starting = true
        startGeneration += 1
        let gen = startGeneration
        defer { if gen == startGeneration { starting = false } }

        self.settings = settings
        shared.withLock { $0.settings = settings }
        queue.async { [self] in
            diff = FrameDiff(threshold: settings.threshold, settle: settings.settle)
            latestBuffer = nil
            latestHash = nil
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard gen == startGeneration else { return }
        guard let display = pickDisplay(content.displays, for: preferredFrame) else { throw SensorError.noDisplay }
        let filter = makeFilter(display: display, content: content, excluded: settings.excludedBundleIDs)
        let s = SCStream(filter: filter, configuration: makeConfig(display: display, settings: settings), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        guard gen == startGeneration else {
            try? await s.stopCapture()
            return
        }
        stream = s
        currentDisplayID = display.displayID
        let frame = display.frame
        shared.withLock { $0.displayFrame = frame }
        Log.app.info("screen capture started on display \(display.displayID) at \(settings.fps) fps")
    }

    @MainActor
    func stop() async {
        startGeneration += 1
        starting = false
        guard let s = stream else {
            queue.async { [self] in latestBuffer = nil; latestHash = nil; diff.reset() }
            return
        }
        stream = nil
        currentDisplayID = nil
        try? await s.stopCapture()
        queue.async { [self] in latestBuffer = nil; latestHash = nil; diff.reset() }
        Log.app.info("screen capture stopped")
    }

    /// Re-applies fps / thresholds / exclusions without restarting the stream.
    @MainActor
    func update(settings new: Settings, preferredFrame: CGRect?) async {
        guard let s = stream, let old = settings, new != old else { return }
        settings = new
        shared.withLock { $0.settings = new }
        queue.async { [self] in diff.threshold = new.threshold; diff.settle = new.settle }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = pickDisplay(content.displays, for: preferredFrame) else { return }
            try await s.updateConfiguration(makeConfig(display: display, settings: new))
            try await s.updateContentFilter(makeFilter(display: display, content: content, excluded: new.excludedBundleIDs))
        } catch {
            Log.app.error("stream update failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Follow the focused window to another display; also refreshes app exclusions
    /// (an excluded app launched after the stream started isn't covered by the old filter).
    @MainActor
    func retarget(preferredFrame: CGRect?, force: Bool = false) async {
        guard let s = stream, let settings else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = pickDisplay(content.displays, for: preferredFrame) else { return }
            guard force || display.displayID != currentDisplayID else { return }
            try await s.updateConfiguration(makeConfig(display: display, settings: settings))
            try await s.updateContentFilter(makeFilter(display: display, content: content, excluded: settings.excludedBundleIDs))
            currentDisplayID = display.displayID
            let frame = display.frame
            shared.withLock { $0.displayFrame = frame }
            queue.async { [self] in diff.reset() }
        } catch {
            Log.app.error("retarget failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setPrivacy(_ decision: PrivacyDecision) {
        let wasBlocked = shared.withLock { s -> Bool in
            let was = s.privacy.isBlocked
            s.privacy = decision
            return was
        }
        // Entering or leaving a private moment: drop any buffered pixels so a private frame can never
        // leak via captureNow() right after switching back to a non-private app.
        if decision.isBlocked || wasBlocked {
            queue.async { [self] in
                latestBuffer = nil
                latestHash = nil
                diff.reset()
            }
        }
    }

    /// Compress the most recent frame now (for chat requests). Respects privacy.
    func captureNow() async -> Keyframe? {
        await withCheckedContinuation { cont in
            queue.async { [self] in
                guard let pb = latestBuffer, let hash = latestHash else { cont.resume(returning: nil); return }
                let (privacy, settings) = shared.withLock { ($0.privacy, $0.settings) }
                if let reason = privacy.reason { onSkip(reason); cont.resume(returning: nil); return }
                cont.resume(returning: encode(pb, hash: hash, settings: settings))
            }
        }
    }

    // MARK: SCStreamOutput (capture queue)

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let now = CACurrentMediaTime()
        guard let status = Self.frameStatus(sb) else { return }
        switch status {
        case .complete:
            let privacy = shared.withLock { $0.privacy }
            if let reason = privacy.reason {
                latestBuffer = nil
                latestHash = nil
                diff.reset()
                onSkip(reason)
                return
            }
            guard let pb = CMSampleBufferGetImageBuffer(sb), let hash = DHash.compute(pixelBuffer: pb) else { return }
            latestBuffer = pb
            latestHash = hash
            if diff.ingest(hash, at: now) { emitKeyframe() } else { scheduleTickIfNeeded(now) }
        case .idle:
            // Nothing changed on screen; SCK sends these instead of duplicate frames.
            if diff.tick(at: now) { emitKeyframe() }
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.app.error("stream stopped: \(error.localizedDescription, privacy: .public)")
        let stoppedID = ObjectIdentifier(stream)
        let message = error.localizedDescription
        Task { @MainActor [self] in
            if let s = self.stream, ObjectIdentifier(s) == stoppedID { self.stream = nil; self.currentDisplayID = nil }
            onStop(SensorError.stopped(message))
        }
    }

    // MARK: Internals (capture queue)

    private func scheduleTickIfNeeded(_ now: Double) {
        guard !tickScheduled, let wait = diff.pendingSettle(at: now) else { return }
        tickScheduled = true
        queue.asyncAfter(deadline: .now() + wait + 0.05) { [self] in
            tickScheduled = false
            let t = CACurrentMediaTime()
            if diff.tick(at: t) { emitKeyframe() } else { scheduleTickIfNeeded(t) }
        }
    }

    private func emitKeyframe() {
        guard let pb = latestBuffer, let hash = latestHash else { return }
        let (privacy, settings) = shared.withLock { ($0.privacy, $0.settings) }
        if let reason = privacy.reason { onSkip(reason); return }
        if let kf = encode(pb, hash: hash, settings: settings) { onKeyframe(kf) }
    }

    private func encode(_ pb: CVPixelBuffer, hash: DHash, settings: Settings?) -> Keyframe? {
        var cg: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cg) == noErr, let cg else { return nil }
        let out = ImageCompressor.compress(cg, maxLongSide: settings?.maxLongSide ?? 1280,
                                           maxBytes: settings?.maxBytes ?? 100_000)
        guard let out else { return nil }
        return Keyframe(jpeg: out.data, width: out.width, height: out.height, quality: out.quality,
                        hash: hash, capturedAt: Date(), displayFrame: shared.withLock { $0.displayFrame })
    }

    private static func frameStatus(_ sb: CMSampleBuffer) -> SCFrameStatus? {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = arr.first?[.status] as? Int else { return nil }
        return SCFrameStatus(rawValue: raw)
    }

    // MARK: Config builders

    private func pickDisplay(_ displays: [SCDisplay], for frame: CGRect?) -> SCDisplay? {
        if let frame {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if let d = displays.first(where: { $0.frame.contains(center) }) { return d }
        }
        return displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? displays.first
    }

    private func makeFilter(display: SCDisplay, content: SCShareableContent, excluded: [String]) -> SCContentFilter {
        let ownID = Bundle.main.bundleIdentifier
        let skip = Set(excluded)
        let apps = content.applications.filter { app in
            app.bundleIdentifier == ownID || skip.contains(app.bundleIdentifier)
                || app.processID == ProcessInfo.processInfo.processIdentifier
        }
        return SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
    }

    private func makeConfig(display: SCDisplay, settings: Settings) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        // GPU scales straight to the target size; long side = maxLongSide, aspect preserved.
        let w = Double(display.width), h = Double(display.height)
        let long = Double(settings.maxLongSide)
        let outW = w >= h ? long : long * w / h
        let outH = w >= h ? long * h / w : long
        cfg.width = Int(outW.rounded()) & ~1
        cfg.height = Int(outH.rounded()) & ~1
        cfg.minimumFrameInterval = CMTime(seconds: 1 / max(0.05, settings.fps), preferredTimescale: 600)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.showsCursor = false
        cfg.queueDepth = 3
        cfg.capturesAudio = false
        return cfg
    }

    enum SensorError: Error { case noPermission, noDisplay, stopped(String) }
}
