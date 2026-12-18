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
        #expect(AvatarSkin.files(in: ["my-cat.jpeg", ".DS_Store", "._my-cat.jpeg"]) == ["idle": "my-cat.jpeg"])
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
        let dir = Self.tmp("avatar")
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

    @Test @MainActor func installReplacesOnlyThatMood() throws {
        let dir = Self.tmp("avatar")
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(UUID().uuidString).png")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: src) }
        try Self.write(dir.appendingPathComponent("my-cat.jpg"), type: .jpeg, frames: 1, side: 32)   // stray base
        try Self.write(dir.appendingPathComponent("speaking.gif"), type: .gif, frames: 2, side: 32)
        try Self.write(src, type: .png, frames: 1, side: 32)
        try AvatarSkin.install(src, into: dir)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["idle.png", "speaking.gif"])
        try AvatarSkin.install(src, as: "speaking", into: dir)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["idle.png", "speaking.png"])
        AvatarSkin.remove("speaking", from: dir)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["idle.png"])
    }

    static func tmp(_ prefix: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    }

    static func write(_ url: URL, type: UTType, frames: Int, side: Int) throws {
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
        #expect(ui.avatar.isEmpty)
        let cat = try JSONDecoder().decode(UIConfig.self, from: Data(#"{"showAvatar": false, "avatar": "cat"}"#.utf8))
        #expect(!cat.showAvatar)
        #expect(cat.avatar == "cat")
        #expect(ui.avatarIdleMotion)
        let still = try JSONDecoder().decode(UIConfig.self, from: Data(#"{"avatarIdleMotion": false}"#.utf8))
        #expect(!still.avatarIdleMotion)
    }

    @Test func legacyCustomAvatarMapsToMigratedFolder() throws {
        let old = try JSONDecoder().decode(UIConfig.self, from: Data(#"{"customAvatar": true}"#.utf8))
        #expect(old.avatar == AvatarLibrary.legacyName)
        let off = try JSONDecoder().decode(UIConfig.self, from: Data(#"{"customAvatar": false}"#.utf8))
        #expect(off.avatar.isEmpty)
        let both = try JSONDecoder().decode(UIConfig.self, from: Data(#"{"customAvatar": true, "avatar": ""}"#.utf8))
        #expect(both.avatar.isEmpty)                                // the new key wins
        let saved = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!saved.contains("customAvatar"))
    }
}

@Suite struct AvatarLibraryTests {
    @Test func naming() {
        #expect(AvatarLibrary.sanitize("  .hidden/cat:2 ") == "hidden-cat-2")
        #expect(AvatarLibrary.sanitize("...") == "Avatar")
        #expect(AvatarLibrary.uniqueName("cat", existing: ["dog"]) == "cat")
        #expect(AvatarLibrary.uniqueName("cat", existing: ["Cat", "cat 2"]) == "cat 3")
        #expect(AvatarLibrary.suggestedName(for: URL(fileURLWithPath: "/x/Pics/my-cat.png"), single: true) == "my-cat")
        #expect(AvatarLibrary.suggestedName(for: URL(fileURLWithPath: "/x/Fox/idle.png"), single: false) == "Fox")
        #expect(AvatarLibrary.suggestedName(for: URL(fileURLWithPath: "/x/Fox/idle.png"), single: true) == "idle")
    }

    @Test func addPicturesAndFolders() throws {
        let fm = FileManager.default
        let root = AvatarSkinTests.tmp("lib"), src = AvatarSkinTests.tmp("src")
        let fox = src.appendingPathComponent("Fox", isDirectory: true)
        try fm.createDirectory(at: fox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: src) }
        try AvatarSkinTests.write(src.appendingPathComponent("my-cat.png"), type: .png, frames: 1, side: 32)
        try AvatarSkinTests.write(fox.appendingPathComponent("idle.png"), type: .png, frames: 1, side: 32)
        try AvatarSkinTests.write(fox.appendingPathComponent("Speaking.gif"), type: .gif, frames: 2, side: 32)
        try Data("notes".utf8).write(to: fox.appendingPathComponent("readme.txt"))

        // A single picture of any name → its own look, stored as idle.*
        #expect(try AvatarLibrary.add([src.appendingPathComponent("my-cat.png")], root: root) == "my-cat")
        #expect(try fm.contentsOfDirectory(atPath: AvatarLibrary.dir("my-cat", root: root).path) == ["idle.png"])
        // A folder → named after it, pictures mapped to moods, junk left behind.
        #expect(try AvatarLibrary.add([fox], root: root) == "Fox")
        #expect(Set(try fm.contentsOfDirectory(atPath: AvatarLibrary.dir("Fox", root: root).path)) == ["idle.png", "speaking.gif"])
        // Same again → a second copy, not an overwrite.
        #expect(try AvatarLibrary.add([fox], root: root) == "Fox 2")
        #expect(AvatarLibrary.names(root: root) == ["Fox", "Fox 2", "my-cat"])
        #expect(AvatarLibrary.thumbnail("Fox", root: root) != nil)
        // Nothing usable → error, nothing created.
        #expect(throws: AvatarLibrary.Failure.self) { try AvatarLibrary.add([fox.appendingPathComponent("readme.txt")], root: root) }
        #expect(AvatarLibrary.names(root: root).count == 3)
    }

    @Test func migratesLegacyFolderOnce() throws {
        let fm = FileManager.default
        let home = AvatarSkinTests.tmp("home")
        let old = home.appendingPathComponent("avatar"), root = home.appendingPathComponent("avatars")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try AvatarSkinTests.write(old.appendingPathComponent("idle.png"), type: .png, frames: 1, side: 32)
        AvatarLibrary.migrateLegacy(from: old, root: root)
        #expect(!fm.fileExists(atPath: old.path))
        #expect(AvatarLibrary.names(root: root) == [AvatarLibrary.legacyName])
        // An empty old folder is left alone.
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        AvatarLibrary.migrateLegacy(from: old, root: root)
        #expect(fm.fileExists(atPath: old.path))
    }
}

@Suite struct AvatarFidgetTests {
    @Test func gestureShape() {
        let f = AvatarFidget(kind: .hop, start: 100, duration: 2)
        #expect(f.progress(99) == 0)
        #expect(f.progress(101) == 0.5)
        #expect(f.progress(200) == 1)
        #expect(f.bump(101) > 0.99)
        #expect(abs(f.bump(102)) < 1e-9)                         // ends back at rest
    }

    @Test func kindsSuitTheLook() {
        #expect(Set(AvatarFidget.kinds(builtIn: true, idleAnimation: nil)).isSuperset(of: [.blink, .glance]))
        #expect(!AvatarFidget.kinds(builtIn: true, idleAnimation: nil).contains(.playIdle))
        #expect(AvatarFidget.kinds(builtIn: false, idleAnimation: 1.2) == [.playIdle])
        // A still custom picture doesn't get rocked around: no gestures, no timer.
        #expect(AvatarFidget.kinds(builtIn: false, idleAnimation: nil).isEmpty)
        #expect(AvatarFidget.random(builtIn: false, idleAnimation: nil, at: 0) == nil)
    }

    @Test func gesturesAreShort() {
        for k in AvatarFidget.Kind.allCases {
            #expect(AvatarFidget.duration(k, idleAnimation: 60) <= AvatarFidget.maxPlay)
        }
        #expect(AvatarFidget.duration(.playIdle, idleAnimation: 0.1) == 0.5)
        #expect(AvatarFidget.gap.lowerBound >= 4)
    }
}

@Suite struct AvatarReactionTests {
    @Test func rubbingBackAndForthIsPetting() {
        var d = PetDetector()
        var fired = false
        // Right, left, right, left in strokes of 12 px, within a second.
        let xs: [CGFloat] = [40, 46, 52, 46, 40, 46, 52, 46, 40]
        for (i, x) in xs.enumerated() where d.move(x: x, at: Double(i) * 0.08) { fired = true }
        #expect(fired)
    }

    @Test func passingOverOrJitterIsNotPetting() {
        var pass = PetDetector()
        var fired = false
        for x in stride(from: 0, through: 90, by: 3) where pass.move(x: CGFloat(x), at: Double(x) / 100) { fired = true }
        #expect(!fired)
        var jitter = PetDetector()
        let xs: [CGFloat] = [40, 42, 40, 42, 40, 42, 40, 42, 40]
        for (i, x) in xs.enumerated() where jitter.move(x: x, at: Double(i) * 0.05) { fired = true }
        #expect(!fired)
    }

    @Test func slowStrokesDoNotAddUp() {
        var d = PetDetector()
        var fired = false
        let xs: [CGFloat] = [40, 52, 40, 52, 40]
        for (i, x) in xs.enumerated() where d.move(x: x, at: Double(i) * 1.0) { fired = true }
        #expect(!fired)
    }

    @Test func squashByPointerState() {
        let idle = DockedAvatarPanel.squash(pressed: false, dragging: false, hovering: false)
        #expect(idle == CGSize(width: 1, height: 1))
        let pressed = DockedAvatarPanel.squash(pressed: true, dragging: false, hovering: true)
        #expect(pressed.width > 1 && pressed.height < 1)
        let dragged = DockedAvatarPanel.squash(pressed: false, dragging: true, hovering: true)
        #expect(dragged.width < 1 && dragged.height > 1)
    }

    @Test func eyesFollowState() {
        let n = AvatarPose.neutral
        #expect(RayAvatar.eyeStyle(mood: .idle, asleep: false, blink: false, pose: n) == (.open, .open))
        #expect(RayAvatar.eyeStyle(mood: .idle, asleep: true, blink: false, pose: n) == (.sleepy, .sleepy))
        var peek = n; peek.peek = true
        #expect(RayAvatar.eyeStyle(mood: .idle, asleep: true, blink: false, pose: peek) == (.sleepy, .open))
        var happy = n; happy.happy = true
        #expect(RayAvatar.eyeStyle(mood: .idle, asleep: true, blink: false, pose: happy) == (.smile, .smile))
        var drag = n; drag.surprised = true
        #expect(RayAvatar.eyeStyle(mood: .thinking, asleep: false, blink: false, pose: drag) == (.wide, .wide))
        #expect(RayAvatar.eyeStyle(mood: .thinking, asleep: false, blink: true, pose: n) == (.closed, .closed))
    }

    @Test func happyPictureIsAMood() {
        #expect(AvatarSkin.files(in: ["idle.png", "happy.gif"])["happy"] == "happy.gif")
    }
}

@Suite struct ThinkingIndicatorTests {
    @Test func dotsRippleInTurn() {
        // Each dot rises and settles once per 1.2 s cycle, the next one a little later.
        for i in 0..<3 {
            let values = stride(from: 0.0, to: 1.2, by: 0.01).map { ThinkingBubble.wave(t: $0, index: i) }
            #expect(values.allSatisfy { $0 >= 0 && $0 <= 1 })
            #expect(values.max()! > 0.99)
            #expect(values.contains(0))
        }
        // At the first dot's peak the third hasn't started yet.
        #expect(ThinkingBubble.wave(t: 0.24, index: 0) > 0.99)
        #expect(ThinkingBubble.wave(t: 0.24, index: 2) == 0)
    }
}
