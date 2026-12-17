import Foundation
import Testing
@testable import SideRay

/// "Look before deciding" (`seen`), field order, and the deep-look deadline.
@Suite struct DecisionTests {
    @Test func seenIsParsedBeforeTheDecision() {
        var p = WatcherStreamParser()
        #expect(p.feed(#"{"prevHandled":"unclear","seen":"终端 ssh 连 8123 被拒","speak":false,"needsDeepLook":false"#) == .silent)
        #expect(p.seen == "终端 ssh 连 8123 被拒")
        var q = WatcherStreamParser()
        let json = #"{"prevHandled":"unclear","seen":"第41行明文密码","speak":true,"needsDeepLook":false,"urgency":"high","topic":"密码明文","sameAs":0,"reason":"发出去会泄露","line":"第41行有明文密码，发之前删掉","x":"#
        guard case .remark(let d) = q.feed(json) else { Issue.record("expected remark"); return }
        #expect(d.seen == "第41行明文密码" && d.reason == "发出去会泄露")              // reason now comes before line
        #expect(d.logReason == "[看到] 第41行明文密码｜[理由] 发出去会泄露")
        #expect(WatcherDecision.parse(json + "1}")?.seen == "第41行明文密码")
    }

    @Test func schemaOrderPutsReasoningFirst() throws {
        let obj = try #require(JSON.dict(WatcherDecision.schemaJSON))
        let req = obj["required"] as? [String] ?? []
        #expect(req.firstIndex(of: "seen")! < req.firstIndex(of: "speak")!)
        #expect(req.firstIndex(of: "reason")! < req.firstIndex(of: "line")!)
    }

    @Test func oldConfigsWithAVerifierStillLoad() throws {
        // The verifier role was removed; configs that still carry it must decode (the key is just ignored).
        let c = try JSONDecoder().decode(SideRayConfig.self, from: Data(#"""
        {"roles":{"verifier":{"provider":"localproxy","model":"my/gpt-6.1-sol"}},
         "watcher":{"verifyTimeoutSeconds":6,"deepLookTimeoutSeconds":8}}
        """#.utf8))
        #expect(c.watcher.deepLookTimeoutSeconds == 8)
        let d = try JSONDecoder().decode(SideRayConfig.self, from: Data("{}".utf8))
        #expect(d.watcher.deepLookTimeoutSeconds == 12)
        let saved = String(decoding: try JSONEncoder().encode(c), as: UTF8.self)
        #expect(!saved.contains("verifier") && !saved.contains("verifyTimeoutSeconds"))
    }

    @Test @MainActor func askWithinTimesOut() async {
        struct Hang: LLMProvider {
            let name = "hang"
            func stream(_ r: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
                AsyncThrowingStream { c in
                    let t = Task { try? await Task.sleep(for: .seconds(30)); c.finish() }
                    c.onTermination = { _ in t.cancel() }
                }
            }
        }
        let r = ProviderFactory.Resolved(provider: Hang(), model: "m", effort: nil,
                                         config: ProviderConfig(type: .openaiChat), extraBodyJSON: nil)
        let t0 = Date()
        let d = await Watcher.ask(within: 1, r, system: "", user: "", image: nil, maxTokens: 10)
        #expect(d == nil && Date().timeIntervalSince(t0) < 5)
    }
}
