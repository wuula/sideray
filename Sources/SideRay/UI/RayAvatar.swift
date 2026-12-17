import AppKit
import SwiftUI

/// SideRay's face. Built in: a small flat coral character with two dot eyes (non-human and simple on purpose —
/// what people liked in Tolan / Copilot's Mico; the app icon is the same character peeking over a ledge). The user can swap in their own look (`AvatarSkin`, ~/.sideray/avatar/);
/// every place she appears (caption, chat window, the docked figure) draws through here, so she looks the same
/// everywhere. Static when idle (no CPU); animates only while listening / thinking / speaking / sharing.
@MainActor
final class AvatarModel: ObservableObject {
    enum Mood: Equatable {
        case idle, listening, thinking, speaking, sharing
        /// File base name in the avatar folder.
        var key: String {
            switch self {
            case .idle: "idle"
            case .listening: "listening"
            case .thinking: "thinking"
            case .speaking: "speaking"
            case .sharing: "sharing"
            }
        }
    }
    @Published var mood: Mood = .idle
    /// Observation paused → eyes closed (still static).
    @Published var sleeping = false
    /// nil = the built-in character.
    @Published var skin: AvatarSkin?
}

/// A user-supplied look: pictures in one folder. `idle.*` is the base (a folder with a single picture of any
/// name also works); `listening` / `thinking` / `speaking` / `sharing` / `sleeping` are optional — a missing one
/// falls back to idle plus the generic motion. Animated GIF / APNG / WebP play while she's in that mood; idle
/// shows the first frame (static, no CPU) and plays only while the pointer is on the docked figure.
/// Stills are decoded once at ≤256 px; animations are decoded frame by frame while playing (a 60-frame GIF
/// held decoded would cost more memory than the whole app).
struct AvatarSkin {
    static let extensions: Set<String> = ["png", "apng", "jpg", "jpeg", "gif", "heic", "heics", "webp", "tiff", "tif"]
    static let moodKeys = ["idle", "listening", "thinking", "speaking", "sharing", "sleeping"]
    static let maxPixels = 256

    let stills: [String: NSImage]
    let animations: [String: AvatarAnimation]
    /// Opaque pictures (photos, JPEGs) are cropped to a circle; ones with transparency are drawn as they are.
    let clipCircle: Bool

    var idle: NSImage { stills["idle"] ?? NSImage() }
    func has(_ key: String) -> Bool { stills[key] != nil }

    /// The picture for `key` at time `t` (nil = no picture for this mood). `play` = run the animation if any.
    @MainActor
    func frame(_ key: String, t: Double, play: Bool) -> NSImage? {
        if play, let a = animations[key] { return a.frame(at: t) }
        return stills[key]
    }

    /// Which files map to which mood (pure; tested).
    static func files(in names: [String]) -> [String: String] {
        let images = names.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
        var out: [String: String] = [:]
        for n in images {
            let base = ((n as NSString).deletingPathExtension).lowercased()
            if moodKeys.contains(base), out[base] == nil { out[base] = n }
        }
        if out["idle"] == nil {
            let others = images.filter { !moodKeys.contains((($0 as NSString).deletingPathExtension).lowercased()) }
            if let first = others.first { out["idle"] = first }
        }
        return out["idle"] == nil ? [:] : out
    }

    @MainActor
    static func load(from dir: URL) -> AvatarSkin? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var stills: [String: NSImage] = [:]
        var animations: [String: AvatarAnimation] = [:]
        var opaque = true
        for (key, name) in files(in: names) {
            guard let src = CGImageSourceCreateWithURL(dir.appendingPathComponent(name) as CFURL, nil),
                  let first = thumbnail(src, 0) else { continue }
            stills[key] = first
            if key == "idle" {
                opaque = !hasAlpha(src)
            }
            if let a = AvatarAnimation(src) { animations[key] = a }
        }
        guard stills["idle"] != nil else { return nil }
        return AvatarSkin(stills: stills, animations: animations, clipCircle: opaque)
    }

    /// Whether the picture has transparency (JPEG carries no HasAlpha key, so look at the lazily created image).
    static func hasAlpha(_ src: CGImageSource) -> Bool {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        if let a = props?[kCGImagePropertyHasAlpha] as? Bool { return a }
        let lazy: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: false]
        switch CGImageSourceCreateImageAtIndex(src, 0, lazy as CFDictionary)?.alphaInfo {
        case .none?, .noneSkipFirst?, .noneSkipLast?: return false
        default: return true
        }
    }

    /// Decode frame `i` at most `maxPixels` on the long side (never decodes the full-size bitmap).
    static func thumbnail(_ src: CGImageSource, _ i: Int) -> NSImage? {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Replace the base picture with `file` (copied into `dir` as idle.<ext>); other mood files stay.
    static func install(_ file: URL, into dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        where ((n as NSString).deletingPathExtension).lowercased() == "idle" {
            try? fm.removeItem(at: dir.appendingPathComponent(n))
        }
        let ext = file.pathExtension.isEmpty ? "png" : file.pathExtension.lowercased()
        try fm.copyItem(at: file, to: dir.appendingPathComponent("idle.\(ext)"))
    }
}

/// An animated picture (GIF / APNG / WebP / HEICS), decoded one frame at a time while playing.
@MainActor
final class AvatarAnimation {
    private let source: CGImageSource
    /// End time of each frame within one loop.
    private let ends: [Double]
    private var cached: (index: Int, image: NSImage)?

    init?(_ source: CGImageSource) {
        let n = CGImageSourceGetCount(source)
        guard n > 1 else { return nil }
        self.source = source
        var t = 0.0
        ends = (0..<n).map { i in
            t += Self.delay(CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any])
            return t
        }
    }

    var duration: Double { ends.last ?? 0 }

    /// Frame index at time `t` (looping). Pure; tested via `index(ends:t:)`.
    nonisolated static func index(ends: [Double], t: Double) -> Int {
        guard let total = ends.last, total > 0 else { return 0 }
        let p = t.truncatingRemainder(dividingBy: total)
        return ends.firstIndex { p < $0 } ?? ends.count - 1
    }

    func frame(at t: Double) -> NSImage? {
        let i = Self.index(ends: ends, t: max(0, t))
        if let c = cached, c.index == i { return c.image }
        guard let img = AvatarSkin.thumbnail(source, i) else { return cached?.image }
        cached = (i, img)
        return img
    }

    /// Per-frame delay from GIF / PNG / WebP / HEICS metadata; very short delays are treated as 0.1 s
    /// like browsers do.
    nonisolated static func delay(_ props: [CFString: Any]?) -> Double {
        let dicts: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (dict, unclamped, clamped) in dicts {
            guard let d = props?[dict] as? [CFString: Any] else { continue }
            let v = (d[unclamped] as? Double) ?? (d[clamped] as? Double) ?? 0
            return v < 0.011 ? 0.1 : v
        }
        return 0.1
    }
}

struct RayAvatar: View {
    @ObservedObject var model: AvatarModel
    var size: CGFloat = 22
    /// Docked figure under the pointer: play the custom idle animation (if any). Otherwise idle stays still.
    var playIdle = false

    /// Her body colour (keep in sync with scripts/make-icon.swift).
    static let coral = Color(red: 0.98, green: 0.43, blue: 0.37)

    var body: some View {
        let idleMotion = playIdle && !model.sleeping && model.skin?.animations["idle"] != nil
        TimelineView(.animation(minimumInterval: 1 / 24, paused: model.mood == .idle && !idleMotion)) { ctx in
            Self.face(mood: model.mood, t: ctx.date.timeIntervalSinceReferenceDate, size: size,
                      sleeping: model.sleeping, skin: model.skin, playIdle: idleMotion)
        }
        .frame(width: size * 1.3, height: size * 1.3)
        .accessibilityLabel("SideRay")
    }

    /// Pure drawing for a mood at time `t` (also used for static rendering).
    @ViewBuilder
    static func face(mood: AvatarModel.Mood, t: Double, size: CGFloat, sleeping: Bool = false,
                     skin: AvatarSkin? = nil, playIdle: Bool = false) -> some View {
        if let skin {
            custom(skin, mood: mood, t: t, size: size, sleeping: sleeping, playIdle: playIdle)
        } else {
            builtIn(mood: mood, t: t, size: size, sleeping: sleeping)
        }
    }

    @ViewBuilder
    private static func listeningRing(t: Double, size: CGFloat) -> some View {
        Circle().stroke(coral.opacity(0.55), lineWidth: max(1, size * 0.06))
            .scaleEffect(1 + 0.25 * CGFloat((t * 1.2).truncatingRemainder(dividingBy: 1)))
            .opacity(1 - (t * 1.2).truncatingRemainder(dividingBy: 1))
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private static func sparkle(t: Double, size: CGFloat) -> some View {
        Image(systemName: "sparkle")
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(.yellow)
            .offset(x: size * 0.48, y: -size * 0.46)
            .scaleEffect(0.85 + 0.2 * abs(sin(t * 3)))
    }

    /// The user's picture. A mood with its own animation just plays it; a mood with its own still gets a gentle
    /// breathe; a mood with nothing of its own borrows idle plus the built-in generic motion (a ring while
    /// listening, a sway while thinking, a bounce while speaking). A star while sharing unless she has her own.
    @ViewBuilder
    private static func custom(_ skin: AvatarSkin, mood: AvatarModel.Mood, t: Double, size: CGFloat, sleeping: Bool,
                               playIdle: Bool) -> some View {
        let asleep = sleeping && mood == .idle
        let key = asleep ? "sleeping" : mood.key
        let hasOwn = skin.has(key)
        let ownMotion = hasOwn && skin.animations[key] != nil
        let own = skin.frame(key, t: t, play: mood != .idle || playIdle)
        let generic = mood != .idle && !hasOwn        // borrowed idle picture → add motion
        let breathe = mood != .idle && !ownMotion ? 1 + 0.03 * sin(t * 2.2) : 1
        let talk = generic && mood == .speaking ? 1 + 0.05 * abs(sin(t * 9)) : 1
        let sway = generic && mood == .thinking ? 4 * sin(t * 1.5) : 0
        let picture = Image(nsImage: own ?? skin.idle).resizable().interpolation(.high)
        ZStack {
            if generic && mood == .listening { listeningRing(t: t, size: size * 1.05) }
            Group {
                if skin.clipCircle { picture.scaledToFill().frame(width: size, height: size).clipShape(Circle()) }
                else { picture.scaledToFit().frame(width: size, height: size) }
            }
            .saturation(asleep && own == nil ? 0.35 : 1)
            .opacity(asleep && own == nil ? 0.75 : 1)
            .shadow(color: .black.opacity(0.25), radius: size * 0.08, y: size * 0.03)
            .scaleEffect(breathe * talk)
            .rotationEffect(.degrees(sway))
            if asleep && own == nil {
                Text("z").font(.system(size: size * 0.3, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary).offset(x: size * 0.45, y: -size * 0.42)
            }
            if mood == .sharing && !hasOwn { sparkle(t: t, size: size) }
        }
    }

    @ViewBuilder
    private static func builtIn(mood: AvatarModel.Mood, t: Double, size: CGFloat, sleeping: Bool) -> some View {
        let animated = mood != .idle
        let asleep = sleeping && mood == .idle
        let breathe = animated ? 1 + 0.04 * sin(t * 2.2) : 1
        let talk = mood == .speaking ? 1 + 0.06 * abs(sin(t * 9)) : 1
        // Blink every ~3.5 s while animated.
        let blink = asleep || (animated && (t.truncatingRemainder(dividingBy: 3.5)) < 0.12)
        let look: CGSize = mood == .thinking ? CGSize(width: size * 0.08 * cos(t * 1.5), height: -size * 0.07) : .zero
        ZStack {
            if mood == .listening { listeningRing(t: t, size: size) }
            Circle()
                .fill(coral)
                .overlay(
                    // A soft sheen sweeps round only while she's thinking; otherwise she's flat.
                    Circle().fill(AngularGradient(colors: [.white.opacity(0.0), .white.opacity(0.2), .white.opacity(0.0)],
                                                  center: .center, angle: .degrees(t * 90)))
                        .blendMode(.plusLighter)
                        .opacity(mood == .thinking ? 1 : 0)
                )
                .shadow(color: animated ? coral.opacity(0.6) : .black.opacity(asleep ? 0.12 : 0.25),
                        radius: animated ? size * 0.2 : size * 0.08, y: animated ? 0 : size * 0.03)
                .frame(width: size, height: size)
                .saturation(asleep ? 0.35 : 1)
                .scaleEffect(breathe * talk)
            HStack(spacing: size * 0.2) {
                eye(size: size, closed: blink, happy: mood == .speaking || mood == .sharing)
                eye(size: size, closed: blink, happy: mood == .speaking || mood == .sharing)
            }
            .offset(x: look.width, y: look.height - size * 0.02)
            if mood == .sharing { sparkle(t: t, size: size) }
        }
    }

    @ViewBuilder
    private static func eye(size: CGFloat, closed: Bool, happy: Bool) -> some View {
        if closed {
            Capsule().fill(.white).frame(width: size * 0.16, height: max(1, size * 0.04))
        } else if happy {
            // ^ ^ — a small upward arc
            Circle().trim(from: 0.55, to: 0.95)
                .stroke(.white, style: StrokeStyle(lineWidth: max(1.2, size * 0.06), lineCap: .round))
                .frame(width: size * 0.18, height: size * 0.18)
                .rotationEffect(.degrees(-15))
        } else {
            Circle().fill(.white).frame(width: size * 0.17, height: size * 0.17)
        }
    }
}
