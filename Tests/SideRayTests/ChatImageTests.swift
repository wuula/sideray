import AppKit
import Foundation
import Testing
@testable import SideRay

@Suite struct ChatImageTests {
    @Test func commonsParsingFiltersAndOrders() {
        let json = """
        {"query":{"pages":{
          "11":{"index":2,"title":"File:Go board.jpg","imageinfo":[{"mime":"image/jpeg","width":2000,"height":1500,
                "thumburl":"https://upload.wikimedia.org/thumb/go.jpg","descriptionurl":"https://commons.wikimedia.org/wiki/File:Go_board.jpg",
                "extmetadata":{"Artist":{"value":"<a href='x'>Alice</a>"},"LicenseShortName":{"value":"CC BY-SA 4.0"}}}]},
          "12":{"index":1,"title":"File:Icon.png","imageinfo":[{"mime":"image/png","width":64,"height":64,"url":"u","descriptionurl":"d"}]},
          "13":{"index":3,"title":"File:Panorama.jpg","imageinfo":[{"mime":"image/jpeg","width":6000,"height":1000,"url":"u","descriptionurl":"d"}]},
          "14":{"index":4,"title":"File:Map.svg","imageinfo":[{"mime":"image/svg+xml","width":800,"height":800,"url":"u","descriptionurl":"d"}]},
          "15":{"index":0,"title":"File:Coffee.png","imageinfo":[{"mime":"image/png","width":800,"height":600,"url":"https://x/c.png","descriptionurl":"https://c"}]}
        }}}
        """
        let hits = ChatImages.parseCommons(Data(json.utf8))
        #expect(hits.map(\.title) == ["File:Coffee.png", "File:Go board.jpg"])   // tiny, panorama, svg dropped
        #expect(hits[1].imageURL == "https://upload.wikimedia.org/thumb/go.jpg" && hits[1].artist == "Alice")
        #expect(ChatImages.credit(hits[1]) == "Wikimedia Commons · Alice · CC BY-SA 4.0")
        #expect(ChatImages.credit(hits[0]) == "Wikimedia Commons")
        #expect(ChatImages.parseCommons(Data("{}".utf8)).isEmpty)
        let url = ChatImages.commonsSearchURL("go board").absoluteString
        #expect(url.hasPrefix("https://commons.wikimedia.org/w/api.php?") && url.contains("gsrsearch=go%20board%20filetype:bitmap"))
    }

    @Test func generatedResponseShapes() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        #expect(ChatImages.parseGenerated(Data(#"{"data":[{"b64_json":"\#(png.base64EncodedString())"}]}"#.utf8)) == .bytes(png))
        #expect(ChatImages.parseGenerated(Data(#"{"data":[{"url":"https://img/x.png"}]}"#.utf8)) == .url(URL(string: "https://img/x.png")!))
        #expect(ChatImages.parseGenerated(Data(#"{"images":[{"url":"https://img/y.png"}]}"#.utf8)) == .url(URL(string: "https://img/y.png")!))
        #expect(ChatImages.parseGenerated(Data(#"{"data":[]}"#.utf8)) == nil)
        #expect(ChatImages.errorMessage(Data(#"{"error":{"message":"bad key"}}"#.utf8)) == "bad key")
    }

    @Test func generateRequestFromConfig() throws {
        var cfg = SideRayConfig.default
        #expect(throws: (any Error).self) { try ChatImages.generateRequest(prompt: "p", config: cfg) }   // not configured
        cfg.providers["image"] = ProviderConfig(type: .openaiChat, baseURL: "https://img.example.com/v1/")
        cfg.roles.image = RoleConfig(provider: "image", model: "flux-1", extraBody: ["size": .string("768x768"), "steps": .number(20)])
        let r = try ChatImages.generateRequest(prompt: "一只猫", config: cfg)
        #expect(r.url.absoluteString == "https://img.example.com/v1/images/generations")
        let body = try #require(JSON.dict(String(decoding: r.body, as: UTF8.self)))
        #expect(body["model"] as? String == "flux-1" && body["prompt"] as? String == "一只猫")
        #expect(body["size"] as? String == "768x768" && body["steps"] as? Int == 20 && body["n"] as? Int == 1)
        cfg.roles.image?.enabled = false
        #expect(throws: (any Error).self) { try ChatImages.generateRequest(prompt: "p", config: cfg) }
    }

    @Test func imageSizeAndFit() throws {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = try #require(rep.representation(using: .png, properties: [:]))
        #expect(ChatImages.size(png)! == (40, 20))
        #expect(ChatImages.size(Data("<html>".utf8)) == nil)
        #expect(ImageBubble.fitted(NSSize(width: 1024, height: 1024)) == NSSize(width: 260, height: 260))
        #expect(ImageBubble.fitted(NSSize(width: 2000, height: 1000)) == NSSize(width: 340, height: 170))
        #expect(ImageBubble.fitted(NSSize(width: 100, height: 50)) == NSSize(width: 100, height: 50))   // never upscaled
    }

    @Test func visionVerdictAndBusySearch() {
        #expect(ChatImages.matchVerdict("蜜蜂\nyes"))
        #expect(!ChatImages.matchVerdict("食蚜蝇\nno"))
        #expect(!ChatImages.matchVerdict("yes 是蜜蜂吗\nno"))          // the verdict is the last line
        #expect(ChatImages.matchQuestion("bee").contains("「bee」本身"))
        #expect(ShareSources.isBusy(Data(#"{"error":{"code":"cirrussearch-too-busy-error","info":"busy"}}"#.utf8)))
        #expect(!ShareSources.isBusy(Data(#"{"query":{"pages":{}}}"#.utf8)))
        #expect(!ShareSources.isBusy(Data(#"{"error":{"code":"badvalue"}}"#.utf8)))
    }

    @Test func budget() {
        var b = ChatImageBudget()
        let now = Date()
        #expect(b.allows(perDay: 2, now: now))
        b.record(now); b.record(now)
        #expect(!b.allows(perDay: 2, now: now))
        #expect(b.allows(perDay: 2, now: now.addingTimeInterval(86400 * 1.5)))
    }

    @Test func abilityFollowsSwitches() {
        var cfg = SideRayConfig.default
        #expect(ChatImages.ability(cfg) == (false, false))
        cfg.watcher.companion.chatImages = true
        #expect(ChatImages.ability(cfg) == (true, false))
        cfg.roles.image = RoleConfig(provider: "image", model: "m")
        #expect(ChatImages.ability(cfg) == (true, true))
    }

    @Test func decisionCarriesPicture() {
        let raw = #"{"seen":"x","speak":true,"needsDeepLook":false,"topic":"围棋","sameAs":0,"image":"web","imageQuery":"go board endgame","reason":"r","line":"给你看个收官"}"#
        let d = WatcherDecision.parse(raw)
        #expect(d?.image == .web && d?.imageQuery == "go board endgame" && d?.urgency == .low)
        var p = WatcherStreamParser()
        var state = WatcherStreamParser.State.undecided
        for ch in raw { state = p.feed(String(ch)); if state != .undecided { break } }
        guard case .remark(let r) = state else { Issue.record("expected remark"); return }
        #expect(r.image == .web && r.imageQuery == "go board endgame" && r.line == "给你看个收官")
        #expect(WatcherDecision.parse(#"{"speak":true,"line":"a","image":"weird"}"#)?.image == ChatImageKind.none)
    }

    @Test func promptRulesDependOnAbility() {
        let none = Persona.companionImageRules(web: false, generate: false)
        #expect(none.contains("image 一律填 \"none\""))
        let web = Persona.companionImageRules(web: true, generate: false)
        #expect(web.contains("image=\"web\"") && !web.contains("image=\"generate\""))
        let both = Persona.companionImageRules(web: true, generate: true)
        #expect(both.contains("image=\"generate\"") && both.contains("不画你自己的“自拍”") && both.contains("不画真实存在的人"))
        let full = Persona.companionInstructions(images: (true, true))
        #expect(full.contains(Persona.companionFormat) && full.contains(Persona.companionRules))
        // Picture fields come before `line` in the format and the schema (the stream parser stops at `line`).
        for text in [Persona.companionFormat, WatcherDecision.companionSchemaJSON] {
            let img = try! #require(text.range(of: "\"imageQuery\"")), line = try! #require(text.range(of: "\"line\"", options: .backwards))
            #expect(img.lowerBound < line.lowerBound)
        }
    }

    @Test @MainActor func chatPicturesLandInInboxButAreNotShares() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(url: dir.appendingPathComponent("config.json"))
        let file = dir.appendingPathComponent("chat-abc.png")
        try Data([0x89, 0x50]).write(to: file)
        let c = ShareCenter(configStore: store, memory: MemoryStore(dir: dir), url: dir.appendingPathComponent("shares.json"))
        c.addChatImage(line: "给你看个收官", image: ChatImage(kind: .web, query: "go board", file: file,
                                                         credit: "Wikimedia Commons", pageURL: "https://c/p"))
        #expect(c.inbox.count == 1 && c.unread == 0 && c.inbox[0].kind == .image && c.inbox[0].url == "https://c/p")
        let again = ShareCenter(configStore: store, memory: MemoryStore(dir: dir), url: dir.appendingPathComponent("shares.json"))
        #expect(again.gate.deliveredAt.isEmpty)               // doesn't eat the share budget
        again.delete("chat-abc")
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func configDefaults() throws {
        let cfg = try ConfigCodec.decode(Data("{}".utf8))
        #expect(!cfg.watcher.companion.chatImages && cfg.watcher.companion.imagesPerDay == 3 && cfg.roles.image == nil)
        let on = try ConfigCodec.decode(Data(#"{"roles":{"image":{"provider":"image","model":"gpt-image-1"}},"watcher":{"companion":{"chatImages":true}}}"#.utf8))
        #expect(on.roles.image?.model == "gpt-image-1" && on.watcher.companion.chatImages)
        #expect(try ConfigCodec.decode(try ConfigCodec.encode(on)) == on)
    }
}
