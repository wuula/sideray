import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import SideRay

// MARK: - Synthetic images

enum TestImages {
    /// Fills a BGRA context; `draw` paints into it (CG coordinates, bottom-left origin).
    static func make(_ w: Int, _ h: Int, draw: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        draw(ctx)
        return ctx.makeImage()!
    }

    /// A "document": white background with dark text-like bars.
    static func document(_ w: Int = 1280, _ h: Int = 800, lines: Int = 30, seed: Int = 0) -> CGImage {
        make(w, h) { c in
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.setFillColor(CGColor(gray: 0.15, alpha: 1))
            for i in 0..<lines {
                let len = 200 + ((i * 7919 + seed * 104729) % 700)
                c.fill(CGRect(x: 60, y: h - 60 - i * 24, width: len, height: 12))
            }
        }
    }

    /// Worst case for JPEG: full-resolution random noise.
    static func noise(_ w: Int, _ h: Int) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        var x: UInt32 = 0x12345678
        for i in 0..<bytes.count { x ^= x << 13; x ^= x >> 17; x ^= x << 5; bytes[i] = UInt8(truncatingIfNeeded: x) }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func pixelBuffer(from img: CGImage) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, img.width, img.height, kCVPixelFormatType_32BGRA, nil, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: img.width, height: img.height,
                            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!),
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        return pb!
    }
}

// MARK: - DHash

@Suite struct DHashTests {
    @Test func identicalImagesHaveZeroDistance() throws {
        let a = try #require(DHash.compute(image: TestImages.document()))
        let b = try #require(DHash.compute(image: TestImages.document()))
        #expect(a.distance(b) == 0)
    }

    @Test func differentDocumentsAreFarApart() throws {
        let a = try #require(DHash.compute(image: TestImages.document(seed: 1)))
        let b = try #require(DHash.compute(image: TestImages.document(seed: 2)))
        #expect(a.distance(b) >= 10)
    }

    @Test func appSwitchLikeChangeIsSignificant() throws {
        let doc = try #require(DHash.compute(image: TestImages.document()))
        let dark = try #require(DHash.compute(image: TestImages.make(1280, 800) { c in
            c.setFillColor(CGColor(gray: 0.1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
            c.setFillColor(CGColor(gray: 0.8, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 400, height: 800))
        }))
        #expect(doc.distance(dark) >= 10)
    }

    @Test func pixelBufferPathMatchesImagePath() throws {
        let img = TestImages.document(seed: 3)
        let viaImage = try #require(DHash.compute(image: img))
        let viaBuffer = try #require(DHash.compute(pixelBuffer: TestImages.pixelBuffer(from: img)))
        // Different resamplers → allow a little slack, but they must agree closely.
        #expect(viaImage.distance(viaBuffer) <= 12)
    }
}

// MARK: - FrameDiff

@Suite struct FrameDiffTests {
    let a = DHash(words: (0, 0, 0, 0))
    let b = DHash(words: (0xFFFF, 0, 0, 0))          // 16 bits from a: significant
    let aNudge = DHash(words: (0b11, 0, 0, 0))       // 2 bits from a: cursor-blink noise

    /// Feeds events in order and returns which ones produced a keyframe.
    /// `.frame(hash, t)` = new content, `.tick(t)` = time passes.
    enum Step { case frame(DHash, Double), tick(Double) }
    func run(_ d: inout FrameDiff, _ steps: [Step]) -> [Bool] {
        steps.map { step in
            switch step {
            case .frame(let h, let t): d.ingest(h, at: t)
            case .tick(let t): d.tick(at: t)
            }
        }
    }

    /// A diff that already has `a` as its settled keyframe.
    func primed() -> FrameDiff {
        var d = FrameDiff(threshold: 10, settle: 1.2)
        _ = run(&d, [.frame(a, 0), .tick(2)])
        return d
    }

    @Test func firstSettledFrameIsKeyframe() {
        var d = FrameDiff(threshold: 10, settle: 1.2)
        #expect(run(&d, [.frame(a, 0), .tick(1.0), .tick(1.25), .tick(5)]) == [false, false, true, false])
    }

    @Test func significantChangeFiresOnceAfterSettling() {
        var d = primed()
        #expect(run(&d, [.frame(b, 10), .tick(10.5), .tick(11.3), .frame(b, 12), .tick(20)])
                == [false, false, true, false, false])
    }

    @Test func smallChangesNeverFire() {
        var d = primed()
        #expect(run(&d, [.frame(aNudge, 3), .tick(10)]) == [false, false])
    }

    @Test func continuousMotionDefersKeyframe() {
        var d = primed()
        // Scrolling: every frame differs from the previous one.
        // Typed step by step: as one expression it exceeds Swift 6.3's type-checker time limit.
        let scroll: [Step] = (0..<10).map { (i: Int) -> Step in
            let shift = UInt64(i * 4 + 20)
            let w0: UInt64 = (1 << shift) | 0xFFFF
            let hash = DHash(words: (w0, UInt64(i), 0, 0))
            let t: Double = 3 + Double(i)
            return .frame(hash, t)
        }
        #expect(!run(&d, scroll).contains(true))
        #expect(run(&d, [.tick(12 + 1.3)]) == [true])   // settles once motion stops
    }

    @Test func revertingBeforeSettleDoesNotFire() {
        var d = primed()
        // Brief popup that disappears again before settling.
        #expect(run(&d, [.frame(b, 3), .frame(a, 3.5), .tick(10)]) == [false, false, false])
    }

    @Test func resetMakesNextSettledFrameKey() {
        var d = primed()
        d.reset()
        #expect(run(&d, [.frame(a, 3), .tick(4.3)]) == [false, true])
    }

    @Test func pendingSettleReportsWait() {
        var d = primed()
        #expect(d.pendingSettle(at: 2.5) == nil)
        _ = run(&d, [.frame(b, 3)])
        #expect(abs((d.pendingSettle(at: 3.2) ?? -1) - 1.0) < 0.001)
    }
}

// MARK: - ImageCompressor

@Suite struct ImageCompressorTests {
    @Test func retinaScreenshotFitsBudget() throws {
        let out = try #require(ImageCompressor.compress(TestImages.document(3024, 1964, lines: 70)))
        #expect(max(out.width, out.height) == 1280)
        #expect(out.data.count <= 100_000)
        #expect(abs(Double(out.width) / Double(out.height) - 3024.0 / 1964.0) < 0.01)
        #expect(out.data.starts(with: [0xFF, 0xD8]))   // JPEG SOI
    }

    @Test func worstCaseNoiseStillFits() throws {
        let out = try #require(ImageCompressor.compress(TestImages.noise(2560, 1600)))
        #expect(out.data.count <= 100_000)
        #expect(max(out.width, out.height) <= 1280)
    }

    @Test func smallImageIsNotUpscaled() throws {
        let out = try #require(ImageCompressor.compress(TestImages.document(800, 600)))
        #expect(out.width == 800 && out.height == 600)
        #expect(out.quality == 0.7)
    }

    @Test func respectsCustomBudget() throws {
        let out = try #require(ImageCompressor.compress(TestImages.noise(1280, 800), maxLongSide: 1280, maxBytes: 40_000))
        #expect(out.data.count <= 40_000)
    }
}

// MARK: - PrivacyFilter

@Suite struct PrivacyFilterTests {
    let cfg: PrivacyConfig = {
        var c = PrivacyConfig()
        c.sensitiveDomains = ["bank.com", "*.health.org"]
        return c
    }()

    func ctx(_ bundle: String, title: String? = nil, url: String? = nil) -> ScreenContext {
        var c = ScreenContext()
        c.bundleID = bundle; c.appName = bundle; c.windowTitle = title; c.url = url
        return c
    }

    @Test func normalAppAllowed() {
        #expect(PrivacyFilter.evaluate(ctx("com.apple.Terminal", title: "zsh"), config: cfg) == .allow)
    }

    @Test func excludedAppBlocked() {
        #expect(PrivacyFilter.evaluate(ctx("com.1password.1password"), config: cfg).isBlocked)
    }

    @Test func incognitoTitleKeywords() {
        #expect(PrivacyFilter.evaluate(ctx("org.mozilla.firefox", title: "Example — Private Browsing"), config: cfg).isBlocked)
        #expect(PrivacyFilter.evaluate(ctx("com.microsoft.edgemac", title: "[InPrivate] News"), config: cfg).isBlocked)
        #expect(PrivacyFilter.evaluate(ctx("com.google.Chrome", title: "新标签页 - 无痕模式"), config: cfg).isBlocked)
        // Keywords only apply to browsers: a doc titled "Incognito" in an editor is fine.
        #expect(PrivacyFilter.evaluate(ctx("com.apple.TextEdit", title: "Incognito notes"), config: cfg) == .allow)
    }

    @Test func chromiumIncognitoMode() {
        var c = ctx("com.google.Chrome", title: "Some page", url: "https://example.com")
        c.browserPrivateMode = true
        #expect(PrivacyFilter.evaluate(c, config: cfg).isBlocked)
    }

    @Test func sensitiveDomainsSuffixMatch() {
        #expect(PrivacyFilter.evaluate(ctx("com.apple.Safari", url: "https://bank.com/login"), config: cfg).isBlocked)
        #expect(PrivacyFilter.evaluate(ctx("com.apple.Safari", url: "https://www.bank.com/x"), config: cfg).isBlocked)
        #expect(PrivacyFilter.evaluate(ctx("com.apple.Safari", url: "https://my.health.org"), config: cfg).isBlocked)
        #expect(PrivacyFilter.evaluate(ctx("com.apple.Safari", url: "https://notbank.com"), config: cfg) == .allow)
        #expect(PrivacyFilter.evaluate(ctx("com.apple.Safari", url: "https://bank.com.evil.io"), config: cfg) == .allow)
    }

    @Test func pendingLookupBlocksUntilKnown() {
        var c = ctx("com.google.Chrome", title: "Loading")
        c.browserLookupPending = true
        #expect(PrivacyFilter.evaluate(c, config: cfg).isBlocked)
    }
}

// MARK: - Journal

@Suite struct JournalTests {
    func makeJournal() throws -> Journal {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString).sqlite")
        return try Journal(url: url)
    }

    func ctx(_ app: String, title: String, url: String? = nil, focus: String? = nil) -> ScreenContext {
        var c = ScreenContext()
        c.appName = app; c.bundleID = "test.\(app)"; c.windowTitle = title; c.url = url; c.focusedValue = focus
        return c
    }

    @Test func recordsAndReadsChronologically() async throws {
        let j = try makeJournal()
        let now = Date()
        await j.record(ctx("Terminal", title: "zsh"), isPrivate: false, at: now.addingTimeInterval(-120))
        await j.record(ctx("Safari", title: "Docs", url: "https://swift.org"), isPrivate: false, at: now.addingTimeInterval(-60))
        let rows = await j.recent(minutes: 15, now: now)
        #expect(rows.map(\.app) == ["Terminal", "Safari"])
        #expect(rows[1].url == "https://swift.org")
    }

    @Test func privateRowsAreRedacted() async throws {
        let j = try makeJournal()
        await j.record(ctx("Chrome", title: "secret page", url: "https://bank.com", focus: "password hint"), isPrivate: true)
        let row = try #require(await j.recent(minutes: 1).first)
        #expect(row.isPrivate)
        #expect(row.title == "[private]")
        #expect(row.url == nil && row.focus == nil)
        #expect(row.app == "Chrome")
    }

    @Test func focusIsTruncated() async throws {
        let j = try makeJournal()
        await j.record(ctx("Notes", title: "n", focus: String(repeating: "字", count: 1000)), isPrivate: false)
        let row = try #require(await j.recent(minutes: 1).first)
        #expect((row.focus?.count ?? 0) <= 301)
    }

    @Test func pruneRemovesOldRows() async throws {
        let j = try makeJournal()
        let now = Date()
        await j.record(ctx("Old", title: "x"), isPrivate: false, at: now.addingTimeInterval(-8 * 86400))
        await j.record(ctx("New", title: "y"), isPrivate: false, at: now)
        #expect(await j.prune(olderThanDays: 7, now: now) == 1)
        #expect(await j.recent(minutes: 60 * 24 * 30, now: now).map(\.app) == ["New"])
    }

    @Test func urlQueryAndFragmentAreStripped() async throws {
        let j = try makeJournal()
        await j.record(ctx("Chrome", title: "t", url: "https://u:p@example.com/search/x?q=secret&token=abc#frag"), isPrivate: false)
        let row = try #require(await j.recent(minutes: 1).first)
        #expect(row.url == "https://example.com/search/x")
    }

    @Test func sanitizeRejectsNonURLs() {
        #expect(ScreenContext.sanitizeURL("not a url") == nil)
        #expect(ScreenContext.sanitizeURL(nil) == nil)
        #expect(ScreenContext.sanitizeURL("https://a.com") == "https://a.com")
    }

    @Test func summaryUpdatesOnlyNonPrivate() async throws {
        let j = try makeJournal()
        let a = try #require(await j.record(ctx("A", title: "a"), isPrivate: false))
        let b = try #require(await j.record(ctx("B", title: "b"), isPrivate: true))
        await j.setSummary(a, "在写代码")
        await j.setSummary(b, "should not stick")
        let rows = await j.recent(minutes: 1)
        #expect(rows.first { $0.id == a }?.summary == "在写代码")
        #expect(rows.first { $0.id == b }?.summary == nil)
    }
}
