import AppKit
import ImageIO

/// The user's own looks, so swapping between them is one click instead of re-copying pictures: every sub-folder
/// of ~/.sideray/avatars/ is one look (pictures named by mood, see `AvatarSkin`), and `ui.avatar` in config.json
/// names the one she wears ("" = the built-in character). Looks come in from the settings gallery, the docked
/// figure's menu, or by dropping pictures / a folder on the gallery or on her.
enum AvatarLibrary {
    /// Where the old single ~/.sideray/avatar/ folder goes (and what `customAvatar: true` now means).
    static let legacyName = "My Avatar"
    /// Gallery thumbnails are small; never decode more than this.
    static let thumbnailPixels = 96

    enum Failure: LocalizedError {
        case noPicture
        var errorDescription: String? {
            L10n.s("没有能用的图片（支持 PNG、JPEG、GIF、HEIC、WebP）", "No usable picture (PNG, JPEG, GIF, HEIC, WebP)")
        }
    }

    static func dir(_ name: String, root: URL = Paths.avatarsDir) -> URL {
        root.appendingPathComponent(name, isDirectory: true)
    }

    /// Looks in the library that have a usable base picture, in Finder order.
    static func names(root: URL = Paths.avatarsDir) -> [String] {
        let fm = FileManager.default
        let all = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        return all.filter { n in
            guard !n.hasPrefix(".") else { return false }
            let files = (try? fm.contentsOfDirectory(atPath: dir(n, root: root).path)) ?? []
            return !AvatarSkin.files(in: files).isEmpty
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The base picture of look `name`, small (for the gallery / menu).
    static func thumbnail(_ name: String, root: URL = Paths.avatarsDir, pixels: Int = thumbnailPixels) -> NSImage? {
        let d = dir(name, root: root)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []
        guard let idle = AvatarSkin.files(in: files)["idle"],
              let src = CGImageSourceCreateWithURL(d.appendingPathComponent(idle) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: pixels,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// What a pick / drop holds: picture files, and folders (each folder's top-level pictures).
    static func isUsable(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
        return isDir.boolValue || AvatarSkin.extensions.contains(url.pathExtension.lowercased())
    }

    /// New look from what the user picked or dropped: one folder (its pictures, by mood name), or one or more
    /// pictures (`idle.png`, `speaking.gif` … go to their moods; a picture of any other name becomes the base).
    /// Files are copied, renamed to <mood>.<ext>. Returns the new look's name (from the folder / picture, made unique).
    @discardableResult
    static func add(_ urls: [URL], root: URL = Paths.avatarsDir) throws -> String {
        let fm = FileManager.default
        var pictures: [URL] = []
        var folderName: String?
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                folderName = folderName ?? u.lastPathComponent
                let inside = (try? fm.contentsOfDirectory(atPath: u.path)) ?? []
                pictures += inside.map { u.appendingPathComponent($0) }
            } else {
                pictures.append(u)
            }
        }
        var byName: [String: URL] = [:]
        for p in pictures { byName[p.lastPathComponent] = p }
        let mapping = AvatarSkin.files(in: Array(byName.keys))
        guard let idleFile = mapping["idle"], let idleURL = byName[idleFile], decodes(idleURL) else { throw Failure.noPicture }

        let base = folderName ?? suggestedName(for: idleURL, single: byName.count == 1)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let existing = Set((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
        let name = uniqueName(sanitize(base), existing: existing)
        let dest = dir(name, root: root)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        do {
            for (key, file) in mapping {
                guard let src = byName[file] else { continue }
                let ext = src.pathExtension.isEmpty ? "png" : src.pathExtension.lowercased()
                try fm.copyItem(at: src, to: dest.appendingPathComponent("\(key).\(ext)"))
            }
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        return name
    }

    /// Move a look to the Trash (recoverable).
    static func remove(_ name: String, root: URL = Paths.avatarsDir) throws {
        try FileManager.default.trashItem(at: dir(name, root: root), resultingItemURL: nil)
    }

    /// One-time move of the pre-library ~/.sideray/avatar/ into the library as `legacyName` (if it has pictures).
    static func migrateLegacy(from old: URL = Paths.legacyAvatarDir, root: URL = Paths.avatarsDir) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: old.path)) ?? []
        guard !AvatarSkin.files(in: files).isEmpty, !fm.fileExists(atPath: dir(legacyName, root: root).path) else { return }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.moveItem(at: old, to: dir(legacyName, root: root))
            Log.app.info("moved avatar/ into avatars/\(legacyName, privacy: .public)")
        } catch {
            Log.app.error("avatar migration failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Naming (pure; tested)

    /// A single picture is named after itself ("cat.png" → "cat"); several loose pictures after the folder they
    /// came from, unless the base picture has a name of its own.
    static func suggestedName(for idle: URL, single: Bool) -> String {
        let stem = idle.deletingPathExtension().lastPathComponent
        if single || stem.lowercased() != "idle" { return stem }
        return idle.deletingLastPathComponent().lastPathComponent
    }

    /// Safe as one folder name: no path separators, no leading dot, not empty, not absurdly long.
    static func sanitize(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        s = String(s.prefix(40)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Avatar" : s
    }

    /// `base`, or `base 2`, `base 3` … whichever isn't taken (case-insensitive, like the default macOS volume).
    static func uniqueName(_ base: String, existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var i = 2
        while taken.contains("\(base) \(i)".lowercased()) { i += 1 }
        return "\(base) \(i)"
    }

    private static func decodes(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(src) > 0 && CGImageSourceGetStatus(src) == .statusComplete
    }
}

extension AvatarLibrary {
    /// Open panel for a new look: pictures (one or several) or a folder of them.
    @MainActor
    static func pick() -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .folder]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = L10n.s("选一张图片，或一个按状态命名的图片文件夹（idle、speaking…）。透明背景的 PNG 效果最好，普通照片会裁成圆形",
                               "Choose a picture, or a folder of pictures named by mood (idle, speaking…). Transparent PNGs look best; photos are cropped to a circle")
        panel.prompt = L10n.s("添加", "Add")
        NSApp.activate()
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return nil }
        return panel.urls
    }

    /// Open panel for one mood's picture.
    @MainActor
    static func pickOne(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = message
        NSApp.activate()
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
