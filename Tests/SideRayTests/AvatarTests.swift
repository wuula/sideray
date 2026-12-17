import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SideRay

@Suite struct AvatarSkinTests {
    @Test func moodFilesByName() {
        let m = AvatarSkin.files(in: ["Speaking.GIF", "idle.png", "notes.txt", "thinking.webp", "sleeping.jpg"])
        #expect(m["idle"] == "idle.png")
        #expect(m["speaking"] == "Speaking.GIF")
        #expect(m["thinking"] == "thinking.webp")
        #expect(m["sleeping"] == "sleeping.jpg")
        #expect(m["listening"] == nil)
    }

    @Test func singleUnnamedPictureIsIdle() {
        #expect(AvatarSkin.files(in: ["my-cat.jpeg", ".DS_Store"]) == ["idle": "my-cat.jpeg"])
    }

    @Test func noIdleNoSkin() {
        // Only mood-specific files, nothing to fall back to → not usable.
        #expect(AvatarSkin.files(in: ["speaking.png"]).isEmpty)
        #expect(AvatarSkin.files(in: ["readme.md"]).isEmpty)
    }

    @Test func frameIndexLoops() {
        let ends = [0.1, 0.3, 0.4]
        #expect(AvatarAnimation.index(ends: ends, t: 0) == 0)
        #expect(AvatarAnimation.index(ends: ends, t: 0.15) == 1)
        #expect(AvatarAnimation.index(ends: ends, t: 0.35) == 2)
        #expect(AvatarAnimation.index(ends: ends, t: 0.45) == 0)
        #expect(AvatarAnimation.index(ends: [], t: 3) == 0)
    }

    @Test func tinyDelaysAreSlowedDown() {
        let gif: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 0.0]]
        #expect(AvatarAnimation.delay(gif) == 0.1)
        let ok: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]]
        #expect(AvatarAnimation.delay(ok) == 0.05)
        #expect(AvatarAnimation.delay(nil) == 0.1)
    }

    /// Writes a real 3-frame GIF + a big opaque JPEG, loads them, and checks downscaling / animation / clipping.
    @Test @MainActor func loadsFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.write(dir.appendingPathComponent("idle.jpg"), type: .jpeg, frames: 1, side: 1200)
        try Self.write(dir.appendingPathComponent("speaking.gif"), type: .gif, frames: 3, side: 64)

        let skin = try #require(AvatarSkin.load(from: dir))
        #expect(skin.clipCircle)                                   // JPEG has no alpha → circle
        #expect(max(skin.idle.size.width, skin.idle.size.height) <= CGFloat(AvatarSkin.maxPixels))
        #expect(skin.animations["speaking"] != nil)
        #expect(skin.animations["idle"] == nil)
        #expect(skin.frame("speaking", t: 0, play: true) != nil)
        #expect(skin.frame("thinking", t: 0, play: true) == nil)   // falls back to idle in the view
    }

    @Test @MainActor func installReplacesOnlyIdle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-\(UUID().uuidString)")
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(UUID().uuidString).png")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: src) }
        try Self.write(dir.appendingPathComponent("idle.jpg"), type: .jpeg, frames: 1, side: 32)
        try Self.write(dir.appendingPathComponent("speaking.gif"), type: .gif, frames: 2, side: 32)
        try Self.write(src, type: .png, frames: 1, side: 32)
        try AvatarSkin.install(src, into: dir)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        #expect(names == ["idle.png", "speaking.gif"])
    }

    private static func write(_ url: URL, type: UTType, frames: Int, side: Int) throws {
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames, nil))
        for i in 0..<frames {
            let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(red: CGFloat(i) / 3, green: 0.5, blue: 0.8, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let props: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]]
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), props as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(dest))
    }
}

@Suite struct AvatarConfigTests {
    @Test func defaultsWhenMissing() throws {
        let ui = try JSONDecoder().decode(UIConfig.self, from: Data("{}".utf8))
        #expect(ui.showAvatar)
        #expect(!ui.customAvatar)
        let off = try JSONDecoder().decode(UIConfig.self, from: Data(#"{"showAvatar": false, "customAvatar": true}"#.utf8))
        #expect(!off.showAvatar)
        #expect(off.customAvatar)
    }
}
