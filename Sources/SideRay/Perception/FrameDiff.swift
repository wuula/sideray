import Accelerate
import CoreGraphics
import CoreVideo

/// 256-bit difference hash: downscale to 17×16 grayscale, compare horizontally adjacent pixels.
/// Robust to compression noise and tiny cursor-blink changes, cheap to compute (one vImage scale).
struct DHash: Equatable, Sendable, CustomStringConvertible {
    static let cols = 17, rows = 16
    var words: (UInt64, UInt64, UInt64, UInt64)

    static func == (a: DHash, b: DHash) -> Bool { a.words == b.words }

    func distance(_ o: DHash) -> Int {
        (words.0 ^ o.words.0).nonzeroBitCount + (words.1 ^ o.words.1).nonzeroBitCount
            + (words.2 ^ o.words.2).nonzeroBitCount + (words.3 ^ o.words.3).nonzeroBitCount
    }

    var description: String {
        [words.0, words.1, words.2, words.3].map { String($0, radix: 16) }.joined(separator: "-")
    }

    /// `gray` is row-major 17×16.
    static func compute(gray: [UInt8]) -> DHash {
        precondition(gray.count == cols * rows)
        var w: [UInt64] = [0, 0, 0, 0]
        var bit = 0
        for r in 0..<rows {
            for c in 0..<(cols - 1) {
                if gray[r * cols + c] > gray[r * cols + c + 1] { w[bit >> 6] |= 1 << UInt64(bit & 63) }
                bit += 1
            }
        }
        return DHash(words: (w[0], w[1], w[2], w[3]))
    }

    /// Hot path: straight from a ScreenCaptureKit BGRA pixel buffer.
    static func compute(pixelBuffer pb: CVPixelBuffer) -> DHash? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let src = vImage_Buffer(data: base,
                                height: vImagePixelCount(CVPixelBufferGetHeight(pb)),
                                width: vImagePixelCount(CVPixelBufferGetWidth(pb)),
                                rowBytes: CVPixelBufferGetBytesPerRow(pb))
        return compute(bgra: src)
    }

    /// Arbitrary images (tests, other sources): decode to BGRA, then the same vImage path,
    /// so both routes produce identical hashes for identical pixels.
    static func compute(image: CGImage) -> DHash? {
        var format = vImage_CGImageFormat(
            bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: nil,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            version: 0, decode: nil, renderingIntent: .defaultIntent)
        var buf = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&buf, &format, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        else { return nil }
        defer { free(buf.data) }
        return compute(bgra: buf)
    }

    /// Area-correct (Lanczos) downscale to 17×16 — point sampling would alias on thin text strokes.
    private static func compute(bgra src: vImage_Buffer) -> DHash? {
        var src = src
        var small = [UInt8](repeating: 0, count: cols * rows * 4)
        let err = small.withUnsafeMutableBytes { ptr -> vImage_Error in
            var dst = vImage_Buffer(data: ptr.baseAddress, height: vImagePixelCount(rows),
                                    width: vImagePixelCount(cols), rowBytes: cols * 4)
            return vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
        }
        guard err == kvImageNoError else { return nil }
        var gray = [UInt8](repeating: 0, count: cols * rows)
        for i in 0..<(cols * rows) {
            let b = Int(small[i * 4]), g = Int(small[i * 4 + 1]), r = Int(small[i * 4 + 2])
            gray[i] = UInt8((r * 299 + g * 587 + b * 114) / 1000)
        }
        return compute(gray: gray)
    }
}

/// Decides when a new frame is a *keyframe*: significantly different from the last keyframe,
/// and the screen has stopped moving for `settle` seconds (so scrolling / video / typing bursts
/// don't fire repeatedly). Pure state machine — time is injected.
struct FrameDiff {
    var threshold: Int
    var settle: Double
    /// Frame-to-frame distance that counts as "still moving".
    var motionThreshold = 3

    private(set) var lastKeyHash: DHash?
    private var lastHash: DHash?
    private var lastMotion: Double = -.infinity
    private var dirty = false

    init(threshold: Int, settle: Double) {
        self.threshold = threshold
        self.settle = settle
    }

    /// Feed a new frame. Returns true if this moment is a keyframe.
    /// After start/reset there is no keyframe yet, so the first settled frame always becomes one.
    mutating func ingest(_ hash: DHash, at t: Double) -> Bool {
        if let prev = lastHash {
            if prev.distance(hash) >= motionThreshold { lastMotion = t }
        } else {
            lastMotion = t
        }
        lastHash = hash
        if let key = lastKeyHash {
            dirty = key.distance(hash) >= threshold
        } else {
            dirty = true
        }
        return check(at: t)
    }

    /// Time passes without new content (idle frame or timer).
    mutating func tick(at t: Double) -> Bool { check(at: t) }

    /// Next settled frame becomes a keyframe (after resume, display switch, privacy unblock).
    mutating func reset() {
        lastKeyHash = nil
        lastHash = nil
        lastMotion = -.infinity
        dirty = false
    }

    /// Seconds until a pending change could settle (for scheduling a tick), nil if nothing pending.
    func pendingSettle(at t: Double) -> Double? {
        guard dirty else { return nil }
        return max(0, lastMotion + settle - t)
    }

    private mutating func check(at t: Double) -> Bool {
        guard dirty, let h = lastHash, t - lastMotion >= settle else { return false }
        lastKeyHash = h
        dirty = false
        return true
    }
}
