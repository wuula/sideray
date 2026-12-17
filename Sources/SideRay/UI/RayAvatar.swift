import AppKit
import SwiftUI

/// SideRay's face. Built in: a small flat coral character with two dot eyes (non-human and simple on purpose —
/// what people liked in Tolan / Copilot's Mico; the app icon is the same character peeking over a ledge). The user can swap in their own looks (`AvatarSkin`, `AvatarLibrary`, ~/.sideray/avatars/);
/// every place she appears (caption, chat window, the docked figure) draws through here, so she looks the same
/// everywhere. Static when idle (no CPU); animates only while listening / thinking / speaking / sharing, and — on the
/// docked figure — for the occasional short idle gesture (`AvatarFidget`).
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

/// How the docked figure is reacting to the pointer right now. Only ever set by the user's own mouse (hover,
/// press, drag, petting) and cleared when that ends, so she still never moves on her own and is still when idle.
struct AvatarPose: Equatable {
    /// Where the pointer is relative to her, -1…1 on each axis (y down); she looks that way while idle.
    var gaze: CGSize = .zero
    /// Being petted (pointer rubbed back and forth over her): eyes squeezed shut in a smile, cheeks redder.
    var happy = false
    /// Being dragged around: round eyes, little "o" mouth.
    var surprised = false
    /// Asleep (observation paused) with the pointer on her: one eye peeks open.
    var peek = false
    /// A small idle gesture in progress (docked figure only).
    var fidget: AvatarFidget?
    static let neutral = AvatarPose()
}

/// A small idle gesture on the docked figure, so she feels alive without being busy: the built-in character blinks,
/// glances, breathes or hops; a custom look plays one loop of its own idle animation — a still custom picture
/// doesn't move at all (rocking a flat picture around looks fake; real motion comes from the user's GIF / APNG).
/// Started by a one-shot timer every
/// several seconds (`DockedAvatarPanel`), over within a few seconds; she's completely still in between (no timer
/// running, TimelineView paused), so idle CPU stays ~0. Never moves her from her spot.
struct AvatarFidget: Equatable {
    enum Kind: String, CaseIterable { case blink, breathe, glance, hop, playIdle }
    var kind: Kind
    /// timeIntervalSinceReferenceDate it started.
    var start: Double
    var duration: Double
    /// Glance direction (-1 left, 1 right).
    var dir: Double = 1

    /// Seconds of quiet between gestures.
    static let gap: ClosedRange<Double> = 4...10
    /// Longest one-loop idle animation played as a gesture.
    static let maxPlay = 4.0

    /// 0…1 through the gesture at time `t`.
    func progress(_ t: Double) -> Double {
        duration > 0 ? min(max((t - start) / duration, 0), 1) : 1
    }
    /// 0 → 1 → 0 over the gesture.
    func bump(_ t: Double) -> Double { sin(progress(t) * .pi) }

    /// Gestures that suit the look: the built-in character blinks and glances; a custom look plays its idle
    /// animation if it has one, and has none otherwise (empty → no timer at all).
    static func kinds(builtIn: Bool, idleAnimation: Double?) -> [Kind] {
        if builtIn { return [.blink, .blink, .blink, .glance, .glance, .breathe, .hop] }
        return idleAnimation != nil ? [.playIdle] : []
    }

    static func duration(_ kind: Kind, idleAnimation: Double?) -> Double {
        switch kind {
        case .blink: 0.32
        case .breathe: 1.6
        case .glance: 1.8
        case .hop: 0.5
        case .playIdle: min(max(idleAnimation ?? 1, 0.5), maxPlay)
        }
    }

    static func random(builtIn: Bool, idleAnimation: Double?, at t: Double) -> AvatarFidget? {
        guard let kind = kinds(builtIn: builtIn, idleAnimation: idleAnimation).randomElement() else { return nil }
        return AvatarFidget(kind: kind, start: t, duration: duration(kind, idleAnimation: idleAnimation),
                            dir: Bool.random() ? 1 : -1)
    }
}

/// A user-supplied look: pictures in one folder. `idle.*` is the base (a folder with a single picture of any
/// name also works); `listening` / `thinking` / `speaking` / `sharing` / `sleeping` / `happy` (being petted on the
/// docked figure) are optional — a missing one falls back to idle plus the generic motion. Animated GIF / APNG / WebP play while she's in that mood; idle
/// shows the first frame (static, no CPU) and plays only while the pointer is on the docked figure.
/// Stills are decoded once at ≤256 px; animations are decoded frame by frame while playing (a 60-frame GIF
/// held decoded would cost more memory than the whole app).
struct AvatarSkin {
    static let extensions: Set<String> = ["png", "apng", "jpg", "jpeg", "gif", "heic", "heics", "webp", "tiff", "tif"]
    static let moodKeys = ["idle", "listening", "thinking", "speaking", "sharing", "sleeping", "happy"]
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
        let images = names.filter { !$0.hasPrefix(".") && extensions.contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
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

    /// Use `file` as the picture for mood `key` (copied into `dir` as <key>.<ext>, replacing any earlier one for
    /// that mood); the other moods' pictures stay.
    static func install(_ file: URL, as key: String = "idle", into dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = file.pathExtension.isEmpty ? "png" : file.pathExtension.lowercased()
        let dest = dir.appendingPathComponent("\(key).\(ext)")
        // Copy to a temp name first: `file` may itself be the picture being replaced.
        let tmp = dir.appendingPathComponent(".incoming-\(UUID().uuidString).\(ext)")
        try fm.copyItem(at: file, to: tmp)
        remove(key, from: dir)
        if key == "idle" {
            // A lone picture of any name counted as idle; once idle.* exists it would just linger.
            for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where isStrayBase(n) {
                try? fm.removeItem(at: dir.appendingPathComponent(n))
            }
        }
        try fm.moveItem(at: tmp, to: dest)
    }

    /// Drop the picture for mood `key` (it falls back to idle).
    static func remove(_ key: String, from dir: URL) {
        let fm = FileManager.default
        for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        where ((n as NSString).deletingPathExtension).lowercased() == key {
            try? fm.removeItem(at: dir.appendingPathComponent(n))
        }
    }

    /// A picture whose name isn't a mood (only used as idle when there's no idle.*).
    private static func isStrayBase(_ name: String) -> Bool {
        !name.hasPrefix(".") && extensions.contains((name as NSString).pathExtension.lowercased())
            && !moodKeys.contains(((name as NSString).deletingPathExtension).lowercased())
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
    /// Reaction to the pointer (docked figure only; everywhere else she's neutral).
    var pose: AvatarPose = .neutral

    /// Her body colour (keep in sync with scripts/make-icon.swift).
    static let coral = Color(red: 0.98, green: 0.43, blue: 0.37)
    /// Eyes and mouth (same ink as the icon's eyes).
    static let ink = Color(red: 0.14, green: 0.13, blue: 0.18)
    static let blush = Color(red: 1.0, green: 0.66, blue: 0.68)

    var body: some View {
        let happyMotion = pose.happy && model.skin?.animations["happy"] != nil
        let idleMotion = (playIdle && !model.sleeping && model.skin?.animations["idle"] != nil) || happyMotion
        let fidgeting = pose.fidget != nil && model.mood == .idle
        TimelineView(.animation(minimumInterval: 1 / 24, paused: model.mood == .idle && !idleMotion && !fidgeting)) { ctx in
            Self.face(mood: model.mood, t: ctx.date.timeIntervalSinceReferenceDate, size: size,
                      sleeping: model.sleeping, skin: model.skin, playIdle: idleMotion, pose: pose)
        }
        .frame(width: size * 1.3, height: size * 1.3)
        .accessibilityLabel("SideRay")
    }

    /// Pure drawing for a mood at time `t` (also used for static rendering).
    @ViewBuilder
    static func face(mood: AvatarModel.Mood, t: Double, size: CGFloat, sleeping: Bool = false,
                     skin: AvatarSkin? = nil, playIdle: Bool = false, pose: AvatarPose = .neutral) -> some View {
        if let skin {
            custom(skin, mood: mood, t: t, size: size, sleeping: sleeping, playIdle: playIdle, pose: pose)
        } else {
            builtIn(mood: mood, t: t, size: size, sleeping: sleeping, pose: pose)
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

    @ViewBuilder
    private static func snore(size: CGFloat) -> some View {
        Text("z").font(.system(size: size * 0.3, weight: .bold, design: .rounded))
            .foregroundStyle(.secondary).offset(x: size * 0.45, y: -size * 0.42)
    }

    /// The user's picture. A mood with its own animation just plays it; a mood with its own still gets a gentle
    /// breathe; a mood with nothing of its own borrows idle plus the built-in generic motion (a ring while
    /// listening, a sway while thinking, a bounce while speaking). A star while sharing unless she has her own.
    /// Being petted shows `happy.*` if there is one (the docked figure adds a heart either way).
    @ViewBuilder
    private static func custom(_ skin: AvatarSkin, mood: AvatarModel.Mood, t: Double, size: CGFloat, sleeping: Bool,
                               playIdle: Bool, pose: AvatarPose) -> some View {
        let asleep = sleeping && mood == .idle
        let petted = pose.happy && skin.has("happy")
        let key = petted ? "happy" : asleep ? "sleeping" : mood.key
        let hasOwn = skin.has(key)
        let ownMotion = hasOwn && skin.animations[key] != nil
        let fidget = mood == .idle && !asleep && !petted ? pose.fidget : nil
        let replay = fidget?.kind == .playIdle && !playIdle        // one loop from the first frame
        let own = skin.frame(key, t: replay ? t - (fidget?.start ?? 0) : t, play: mood != .idle || playIdle || replay)
        let drowsy = asleep && !petted && own == nil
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
            .saturation(drowsy && !pose.peek ? 0.35 : 1)
            .opacity(drowsy && !pose.peek ? 0.75 : 1)
            .shadow(color: .black.opacity(0.25), radius: size * 0.08, y: size * 0.03)
            .scaleEffect(breathe * talk)
            .rotationEffect(.degrees(sway))
            if drowsy && !pose.peek { snore(size: size) }
            if mood == .sharing && !hasOwn { sparkle(t: t, size: size) }
        }
    }

    /// The built-in character: a soft coral mochi with ink eyes, rosy cheeks and a tiny mouth.
    @ViewBuilder
    private static func builtIn(mood: AvatarModel.Mood, t: Double, size: CGFloat, sleeping: Bool,
                                pose: AvatarPose) -> some View {
        let animated = mood != .idle
        let asleep = sleeping && mood == .idle
        let breathe = animated ? 1 + 0.04 * sin(t * 2.2) : 1
        let fidget = mood == .idle && !asleep && !pose.happy ? pose.fidget : nil
        let bump = fidget?.bump(t) ?? 0
        let fp = fidget?.progress(t) ?? 0
        // Blink every ~3.5 s while animated; idle, only as a gesture.
        let blink = animated && (t.truncatingRemainder(dividingBy: 3.5)) < 0.12
            || fidget?.kind == .blink && fp > 0.3 && fp < 0.7
        let breath = fidget?.kind == .breathe ? 1 + 0.045 * bump : 1
        let hop = fidget?.kind == .hop ? -size * 0.09 * bump : 0
        let glance = fidget?.kind == .glance ? (fidget?.dir ?? 1) * min(1, bump * 2.5) : 0
        let eyes = eyeStyle(mood: mood, asleep: asleep, blink: blink, pose: pose)
        // Thinking: eyes drift up and around. Idle: they follow the pointer (docked figure only).
        let look: CGSize = mood == .thinking
            ? CGSize(width: size * 0.08 * cos(t * 1.5), height: -size * 0.07)
            : mood == .idle && !asleep ? CGSize(width: size * 0.07 * (pose.gaze.width + glance), height: size * 0.05 * pose.gaze.height)
            : .zero
        let cheeks = pose.happy || mood == .sharing ? 0.95 : 0.6
        ZStack {
            if mood == .listening { listeningRing(t: t, size: size) }
            MochiShape()
                .fill(coral)
                .overlay(
                    // A soft sheen sweeps round only while she's thinking; otherwise she's flat.
                    MochiShape().fill(AngularGradient(colors: [.white.opacity(0.0), .white.opacity(0.2), .white.opacity(0.0)],
                                                      center: .center, angle: .degrees(t * 90)))
                        .blendMode(.plusLighter)
                        .opacity(mood == .thinking ? 1 : 0)
                )
                .overlay(
                    // A little gloss up top so she reads as soft and round, not a flat disc.
                    Ellipse().fill(.white.opacity(0.32))
                        .frame(width: size * 0.24, height: size * 0.12)
                        .rotationEffect(.degrees(-28))
                        .offset(x: -size * 0.26, y: -size * 0.27)
                )
                .shadow(color: animated ? coral.opacity(0.6) : .black.opacity(asleep ? 0.12 : 0.25),
                        radius: animated ? size * 0.2 : size * 0.08, y: animated ? 0 : size * 0.03)
                .frame(width: size * 1.06, height: size * 0.96)
                .saturation(asleep && !pose.peek ? 0.72 : 1)
                .opacity(asleep && !pose.peek ? 0.85 : 1)
            Group {
                HStack(spacing: size * 0.42) {
                    Ellipse().fill(blush.opacity(cheeks)).frame(width: size * 0.17, height: size * 0.1)
                    Ellipse().fill(blush.opacity(cheeks)).frame(width: size * 0.17, height: size * 0.1)
                }
                .offset(y: size * 0.13)
                .blur(radius: size * 0.012)
                HStack(spacing: size * 0.21) {
                    eye(eyes.left, size: size)
                    eye(eyes.right, size: size)
                }
                .offset(x: look.width, y: look.height - size * 0.02)
                mouth(mood: mood, t: t, size: size, asleep: asleep, pose: pose)
                    .offset(x: look.width * 0.6, y: size * 0.14 + look.height * 0.4)
            }
            .opacity(asleep && !pose.peek ? 0.85 : 1)
            if asleep && !pose.peek && !pose.happy { snore(size: size) }
            if mood == .sharing { sparkle(t: t, size: size) }
        }
        .scaleEffect(breathe * breath, anchor: .bottom)
        .offset(y: hop)
    }

    enum EyeStyle { case open, wide, closed, sleepy, smile }

    /// Which eyes to draw (pure; tested).
    static func eyeStyle(mood: AvatarModel.Mood, asleep: Bool, blink: Bool,
                         pose: AvatarPose) -> (left: EyeStyle, right: EyeStyle) {
        if pose.happy { return (.smile, .smile) }
        if pose.surprised { return (.wide, .wide) }
        if asleep { return pose.peek ? (.sleepy, .open) : (.sleepy, .sleepy) }
        if blink { return (.closed, .closed) }
        if mood == .speaking || mood == .sharing { return (.smile, .smile) }
        return (.open, .open)
    }

    @ViewBuilder
    private static func eye(_ style: EyeStyle, size: CGFloat) -> some View {
        let line = StrokeStyle(lineWidth: max(1.2, size * 0.055), lineCap: .round)
        switch style {
        case .open, .wide:
            let d = size * (style == .wide ? 0.19 : 0.15)
            ZStack(alignment: .topLeading) {
                Circle().fill(ink).frame(width: d, height: d)
                // Catchlight: what makes a dot eye look alive.
                Circle().fill(.white).frame(width: d * 0.38, height: d * 0.38).offset(x: d * 0.16, y: d * 0.14)
            }
            .frame(width: size * 0.19, height: size * 0.19)
        case .closed:
            Capsule().fill(ink).frame(width: size * 0.15, height: max(1, size * 0.045))
                .frame(width: size * 0.19, height: size * 0.19)
        case .sleepy:
            // ‿ — eyes shut, lashes down.
            Circle().trim(from: 0.05, to: 0.45).stroke(ink, style: line)
                .frame(width: size * 0.16, height: size * 0.16).offset(y: -size * 0.04)
                .frame(width: size * 0.19, height: size * 0.19)
        case .smile:
            // ^ — squeezed shut in a smile.
            Circle().trim(from: 0.55, to: 0.95).stroke(ink, style: line)
                .frame(width: size * 0.17, height: size * 0.17).offset(y: size * 0.03)
                .frame(width: size * 0.19, height: size * 0.19)
        }
    }

    @ViewBuilder
    private static func mouth(mood: AvatarModel.Mood, t: Double, size: CGFloat, asleep: Bool,
                              pose: AvatarPose) -> some View {
        let line = StrokeStyle(lineWidth: max(1, size * 0.045), lineCap: .round)
        if mood == .speaking {
            // Opens and closes as she talks.
            Ellipse().fill(ink)
                .frame(width: size * 0.11, height: size * (0.035 + 0.07 * abs(sin(t * 9))))
        } else if pose.surprised {
            Ellipse().stroke(ink, lineWidth: max(1, size * 0.04)).frame(width: size * 0.08, height: size * 0.09)
        } else if pose.happy || mood == .sharing {
            // A wide open smile.
            Circle().trim(from: 0, to: 0.5).fill(ink)
                .frame(width: size * 0.13, height: size * 0.13).offset(y: -size * 0.035)
        } else if asleep {
            Circle().fill(ink.opacity(0.8)).frame(width: size * 0.045, height: size * 0.045)
        } else {
            // A small contented curve.
            Circle().trim(from: 0.1, to: 0.4).stroke(ink, style: line)
                .frame(width: size * 0.12, height: size * 0.12).offset(y: -size * 0.04)
        }
    }
}

/// Her body: a dome with a softly flattened bottom, like a mochi sitting on a table.
struct MochiShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        let waist = r.minY + h * 0.56
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: waist))
        p.addCurve(to: CGPoint(x: r.midX, y: r.minY),
                   control1: CGPoint(x: r.minX, y: r.minY + h * 0.2), control2: CGPoint(x: r.minX + w * 0.22, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: waist),
                   control1: CGPoint(x: r.maxX - w * 0.22, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + h * 0.2))
        p.addCurve(to: CGPoint(x: r.midX, y: r.maxY),
                   control1: CGPoint(x: r.maxX, y: r.maxY - h * 0.04), control2: CGPoint(x: r.maxX - w * 0.2, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX, y: waist),
                   control1: CGPoint(x: r.minX + w * 0.2, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - h * 0.04))
        p.closeSubpath()
        return p
    }
}
