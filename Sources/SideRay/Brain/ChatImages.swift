import AppKit
import Foundation
import ImageIO

// Pictures in small talk: a real photo from Wikimedia Commons (keyless, attributed) or an AI drawing via an
// OpenAI-compatible image API (`roles.image`). The model only says *what* picture; code fetches it, checks a
// web photo actually matches (vision yes/no) and stores it locally. Any failure → the line goes out alone.

enum ChatImageKind: String, Sendable, Equatable { case none, web, generate }

struct ChatImage: Sendable, Equatable {
    var kind: ChatImageKind
    var query: String
    var file: URL
    /// "Wikimedia Commons · 作者 · 许可证" for web photos; "AI 生成" for drawings.
    var credit: String
    /// Where to read more (the Commons file page); nil for drawings.
    var pageURL: String?
}

struct CommonsHit: Equatable, Sendable {
    var title: String
    var imageURL: String
    var pageURL: String
    var width: Int
    var height: Int
    var mime: String
    var artist: String
    var license: String
}

enum ChatImages {
    static var dir: URL { Paths.home.appendingPathComponent("images", isDirectory: true) }

    // MARK: Wikimedia Commons

    static func commonsSearchURL(_ q: String) -> URL {
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [
            .init(name: "action", value: "query"), .init(name: "format", value: "json"),
            .init(name: "generator", value: "search"), .init(name: "gsrnamespace", value: "6"),
            .init(name: "gsrsearch", value: q + " filetype:bitmap"), .init(name: "gsrlimit", value: "10"),
            .init(name: "prop", value: "imageinfo"), .init(name: "iiprop", value: "url|size|mime|extmetadata"),
            .init(name: "iiurlwidth", value: "900"), .init(name: "iiextmetadatafilter", value: "LicenseShortName|Artist"),
        ]
        return c.url!
    }

    /// Search hits in relevance order, keeping only reasonably sized, normally shaped JPEG/PNG photos.
    static func parseCommons(_ data: Data) -> [CommonsHit] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = (obj["query"] as? [String: Any])?["pages"] as? [String: [String: Any]] else { return [] }
        return pages.values
            .sorted { ($0["index"] as? Int ?? .max) < ($1["index"] as? Int ?? .max) }
            .compactMap { p -> CommonsHit? in
                guard let title = p["title"] as? String, let ii = (p["imageinfo"] as? [[String: Any]])?.first,
                      let mime = ii["mime"] as? String, ["image/jpeg", "image/png"].contains(mime),
                      let w = ii["width"] as? Int, let h = ii["height"] as? Int, w >= 500, h >= 300,
                      Double(w) / Double(h) <= 2.4, Double(h) / Double(w) <= 1.8,
                      let url = (ii["thumburl"] as? String) ?? (ii["url"] as? String),
                      let page = ii["descriptionurl"] as? String else { return nil }
                let meta = ii["extmetadata"] as? [String: Any]
                func value(_ k: String) -> String {
                    ShareSources.stripTags((meta?[k] as? [String: Any])?["value"] as? String ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return CommonsHit(title: title, imageURL: url, pageURL: page, width: w, height: h, mime: mime,
                                  artist: String(value("Artist").prefix(40)), license: value("LicenseShortName"))
            }
    }

    static func credit(_ h: CommonsHit) -> String {
        (["Wikimedia Commons", h.artist, h.license].filter { !$0.isEmpty }).joined(separator: " · ")
    }

    // MARK: AI drawing (OpenAI-compatible images API)

    struct GenerateRequest: Sendable {
        var url: URL
        var headers: [String: String]
        var body: Data
    }

    static func generateRequest(prompt: String, config: SideRayConfig) throws -> GenerateRequest {
        guard let rc = config.roles.image, rc.isOn else { throw LLMError.unknownProvider("roles.image") }
        guard let pc = config.providers[rc.provider], var base = pc.baseURL else {
            throw LLMError.stream(L10n.s("AI 画图的服务地址没有填", "AI image generation Base URL is not set"))
        }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/images/generations") else {
            throw LLMError.stream(L10n.s("AI 画图的服务地址无效", "Invalid AI image generation Base URL"))
        }
        var body: [String: Any] = ["model": rc.model.isEmpty ? (pc.model ?? "") : rc.model, "prompt": prompt, "n": 1,
                                   "size": "1024x1024"]
        for (k, v) in rc.extraBody ?? [:] { body[k] = v.any }
        var headers = pc.headers ?? [:]
        headers["Content-Type"] = "application/json"
        if let key = KeyStore.apiKey(for: rc.provider) { headers["Authorization"] = "Bearer " + key }
        return GenerateRequest(url: url, headers: headers, body: try JSON.data(body))
    }

    /// The image in a response: inline base64 (`data[0].b64_json`) or a URL (`data[0].url`, or `images[0].url`
    /// as some providers return) that still has to be downloaded.
    enum Generated: Equatable { case bytes(Data), url(URL) }

    static func parseGenerated(_ data: Data) -> Generated? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let first = (obj["data"] as? [[String: Any]])?.first ?? (obj["images"] as? [[String: Any]])?.first
        if let b64 = first?["b64_json"] as? String, let d = Data(base64Encoded: b64) { return .bytes(d) }
        if let s = first?["url"] as? String, let u = URL(string: s) { return .url(u) }
        return nil
    }

    static func errorMessage(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ((obj["error"] as? [String: Any])?["message"] as? String) ?? (obj["message"] as? String)
    }

    static func generate(prompt: String, config: SideRayConfig, timeout: TimeInterval = 90) async throws -> Data {
        let r = try generateRequest(prompt: prompt, config: config)
        var req = URLRequest(url: r.url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        for (k, v) in r.headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = r.body
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            let detail = errorMessage(data) ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw LLMError.stream(L10n.s("AI 画图失败（HTTP \(status)）：\(detail)", "AI image generation failed (HTTP \(status)): \(detail)"))
        }
        switch parseGenerated(data) {
        case .bytes(let d): return d
        case .url(let u): return try await ShareSources.get(u, maxBytes: 20_000_000)
        case nil: throw LLMError.stream(L10n.s("AI 画图的返回里没有图片", "AI image response contained no image"))
        }
    }

    // MARK: Checks & storage

    /// Image dimensions if `data` is a decodable image (rejects HTML error pages and the like).
    static func size(_ data: Data) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// Does this photo really show `query`? (A search hit can be anything; an off-topic picture is worse than none.)
    static func matches(_ data: Data, query: String, config: SideRayConfig) async -> (ok: Bool, subject: String) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let small = ImageCompressor.compress(cg, maxLongSide: 640, maxBytes: 80_000),
              let r = try? ProviderFactory.resolve(.watcher, config: config) else { return (false, "unreadable") }
        let req = LLMRequest(model: r.model, system: L10n.s("按要求的两行格式回答，不要多写。", "Reply in the exact two-line format requested, nothing else."),
                             messages: [LLMMessage(role: .user, content: [.text(matchQuestion(query)),
                                                                          .image(small.data, mediaType: "image/jpeg")])],
                             maxTokens: 60, effort: r.effort, extraBodyJSON: r.extraBodyJSON)
        let answer: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var t = ""
                do { for try await ev in r.provider.stream(req) { if case .textDelta(let d) = ev { t += d } } } catch { return nil }
                return t
            }
            group.addTask { try? await Task.sleep(for: .seconds(10)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let answer else { return (false, "check timed out") }
        let subject = answer.split(whereSeparator: \.isNewline).first.map { String($0.prefix(20)) } ?? ""
        return (matchVerdict(answer), subject)
    }

    /// Name the subject first, then judge — a bare yes/no let a blowfly pass as "a bee".
    static func matchQuestion(_ query: String) -> String {
        L10n.s("""
        第一行：用不超过 8 个字写出这张图的主体到底是什么（具体到物种或物件）。
        第二行：它是不是「\(query)」本身（不是长得像的别的东西），而且是一张清楚、好看的照片？只写 yes 或 no。
        """, """
        Line 1: name the main subject of this image in 5 words or fewer (be specific).
        Line 2: is it actually "\(query)" itself (not something merely similar), and a clear, good photo? Reply only yes or no.
        """)
    }

    /// The verdict is the last line's yes/no (the first line names the subject and may contain anything).
    static func matchVerdict(_ answer: String) -> Bool {
        let last = answer.split(whereSeparator: \.isNewline).last.map { $0.lowercased() } ?? ""
        return last.contains("yes") && !last.contains("no ")
    }

    static func store(_ data: Data, id: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
        let url = dir.appendingPathComponent("\(id).\(ext)")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Fetch the picture the model asked for. nil = no picture this time (the line still goes out).
    static func fetch(kind: ChatImageKind, query: String, config: SideRayConfig) async -> (ChatImage?, String) {
        let id = "chat-" + String(UUID().uuidString.prefix(8)).lowercased()
        switch kind {
        case .none:
            return (nil, "none")
        case .web:
            let q = ShareCurator.sanitize(query)
            guard !q.isEmpty, let data = try? await ShareSources.getSearch(commonsSearchURL(q)) else { return (nil, "web: search failed") }
            var rejected: [String] = []
            for hit in parseCommons(data).prefix(3) {
                guard let url = URL(string: hit.imageURL),
                      let img = try? await ShareSources.get(url, maxBytes: 8_000_000), size(img) != nil else { continue }
                let check = await matches(img, query: q, config: config)
                guard check.ok else { rejected.append(check.subject); continue }
                guard let file = try? store(img, id: id) else { return (nil, "web: store failed") }
                return (ChatImage(kind: .web, query: q, file: file, credit: credit(hit), pageURL: hit.pageURL), "web: ok")
            }
            return (nil, "web: no matching photo" + (rejected.isEmpty ? "" : L10n.s("（看到的是：\(rejected.joined(separator: "、"))）", " (saw: \(rejected.joined(separator: ", ")))")))
        case .generate:
            do {
                let img = try await generate(prompt: query, config: config)
                guard size(img) != nil else { return (nil, "generate: not an image") }
                let file = try store(img, id: id)
                return (ChatImage(kind: .generate, query: query, file: file, credit: L10n.s("AI 生成", "AI generated"), pageURL: nil), "generate: ok")
            } catch {
                return (nil, "generate: \(String(describing: error).prefix(160))")
            }
        }
    }

    /// Bounded in-memory cache for local chat/share images so SwiftUI streaming re-renders don't decode from disk on every token.
    @MainActor
    private static let imageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 40
        return c
    }()

    @MainActor
    static func cachedImage(atPath path: String) -> NSImage? {
        let key = path as NSString
        if let hit = imageCache.object(forKey: key) {
            if FileManager.default.fileExists(atPath: path) { return hit }
            imageCache.removeObject(forKey: key)
            return nil
        }
        guard let img = NSImage(contentsOfFile: path) else { return nil }
        imageCache.setObject(img, forKey: key)
        return img
    }

    /// Delete stored pictures older than `days` (called from periodic maintenance).
    static func prune(olderThan days: Double = 14, now: Date = Date()) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for f in files {
            let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(m) > days * 86400 { try? fm.removeItem(at: f) }
        }
    }

    /// Which kinds of picture are possible right now (drives the prompt).
    static func ability(_ config: SideRayConfig) -> (web: Bool, generate: Bool) {
        let on = config.watcher.companion.chatImages
        return (on, on && (config.roles.image?.isOn ?? false))
    }
}

/// Daily picture budget for small talk (pictures are the "special" moments — keep them rare).
/// How many pictures small talk may carry today. `perDay` (config) is only the starting point: each reply to a
/// picture in the last three days adds one (up to twice the start), each Esc on one takes two off (down to 0, until
/// the Esc ages out). No setting.
struct ChatImageBudget {
    private(set) var sentAt: [Date] = []
    private(set) var likedAt: [Date] = []
    private(set) var dislikedAt: [Date] = []

    static let memory: TimeInterval = 3 * 86400

    func limit(perDay: Int, now: Date = Date()) -> Int {
        let recent = { (d: [Date]) in d.filter { now.timeIntervalSince($0) < Self.memory }.count }
        return min(perDay * 2, max(0, perDay + recent(likedAt) - 2 * recent(dislikedAt)))
    }

    func allows(perDay: Int, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        sentAt.filter { calendar.isDate($0, inSameDayAs: now) }.count < limit(perDay: perDay, now: now)
    }

    mutating func record(_ now: Date = Date()) {
        sentAt.append(now)
        sentAt.removeAll { now.timeIntervalSince($0) > 2 * 86400 }
    }

    /// The user's reaction to a remark that came with a picture.
    /// Replies can expand today's budget; Esc / silence never cuts the configured budget.
    mutating func record(_ reaction: Reaction, at now: Date = Date()) {
        guard reaction == .accepted else { return }
        likedAt.append(now)
        likedAt.removeAll { now.timeIntervalSince($0) > Self.memory }
    }
}
