import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// In-memory JPEG encoding under a byte budget. Nothing touches disk.
enum ImageCompressor {
    struct Output: Sendable {
        let data: Data
        let width: Int
        let height: Int
        let quality: Double
    }

    static func compress(_ image: CGImage, maxLongSide: Int = 1280, maxBytes: Int = 100_000) -> Output? {
        guard var img = scaled(image, maxLongSide: maxLongSide) else { return nil }
        for _ in 0..<4 {
            if let out = fit(img, maxBytes: maxBytes) { return out }
            // Even low quality is too big (very noisy content): shrink and retry.
            guard let smaller = scaled(img, maxLongSide: Int(Double(max(img.width, img.height)) * 0.75)) else { break }
            img = smaller
        }
        return nil
    }

    /// Start at 0.7; if over budget, binary-search quality down to 0.15.
    private static func fit(_ img: CGImage, maxBytes: Int) -> Output? {
        let start = 0.7
        if let d = encode(img, quality: start), d.count <= maxBytes {
            return Output(data: d, width: img.width, height: img.height, quality: start)
        }
        var lo = 0.15, hi = start
        var best: (Data, Double)?
        for _ in 0..<5 {
            let q = (lo + hi) / 2
            guard let d = encode(img, quality: q) else { return nil }
            if d.count <= maxBytes { best = (d, q); lo = q } else { hi = q }
        }
        if best == nil, let d = encode(img, quality: 0.15), d.count <= maxBytes { best = (d, 0.15) }
        return best.map { Output(data: $0.0, width: img.width, height: img.height, quality: $0.1) }
    }

    static func encode(_ img: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func scaled(_ img: CGImage, maxLongSide: Int) -> CGImage? {
        let long = max(img.width, img.height)
        guard long > maxLongSide else { return img }
        let s = Double(maxLongSide) / Double(long)
        let w = max(1, Int((Double(img.width) * s).rounded()))
        let h = max(1, Int((Double(img.height) * s).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}
