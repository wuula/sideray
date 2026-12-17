import Foundation
import Testing
@testable import SideRay

/// "Look before deciding" (`seen`) and the second-opinion verifier.
@Suite struct VerifierTests {
    func cand(_ line: String = "effectshow.com 不是 Google 域名，别输 API key", urgency: Urgency = .medium) -> WatcherDecision {
        WatcherDecision(speak: true, urgency: urgency, line: line, topic: "可疑站点", reason: "域名不对",
                        needsDeepLook: false, sameAs: 0, prevHandled: .unclear, seen: "Chrome 停在 effectshow.com")
    }

    @Test func onlyNonUrgentScreenshotRemarksAreVerified() {
        func v(_ t: WatchTrigger, image: Bool = true, _ u: Urgency = .medium) -> Bool { WatcherPolicy.shouldVerify(t, hasImage: image, urgency: u) }
        #expect(v(.keyframe) && v(.appSettled, .low) && v(.heartbeat))
        #expect(!v(.keyframe, image: false))
        #expect(!v(.errorText("x")) && !v(.preSend("x")))
        #expect(!v(.keyframe, .high))                  // "先别回车" can't wait 5–8 s for a second opinion
    }

    @Test func vetoKeepsCandidateForReview() {
        let veto = WatcherDecision.silent(seen: "GitHub 仓库设置页")
        let out = WatcherPolicy.applyVerification(first: cand(), second: veto)
        guard case .vetoed(let r) = out else { Issue.record("expected veto"); return }
        #expect(r.contains("[初判]") && r.contains("Chrome 停在 effectshow.com") && r.contains("否决，看到：GitHub 仓库设置页"))
    }

    @Test func keptTakesVerifierWordingAndUrgency() {
        var v = cand("别在这个页面输 key", urgency: .high)
        v.topic = "其他"; v.reason = "地址栏是陌生域名"
        guard case .kept(let d) = WatcherPolicy.applyVerification(first: cand(), second: v) else { Issue.record("expected kept"); return }
        #expect(d.line == "别在这个页面输 key" && d.urgency == .high && d.topic == "可疑站点")   // "其他" doesn't replace a real topic
        #expect(d.reason.contains("[初判] effectshow.com") && d.reason.contains("地址栏是陌生域名"))
    }

    @Test func timeoutFailsOpen() {
        let out = WatcherPolicy.applyVerification(first: cand(), second: nil)
        #expect(out == .unverified(cand()) && out.logReason.hasSuffix("超时或失败"))
    }

    @Test func verifyMessageCarriesCandidateAndEndsWithJSONInstruction() {
        let user = WatcherPolicy.userMessage(trigger: .keyframe, context: "<屏幕信息>…</屏幕信息>")
        let m = WatcherPolicy.verifyMessage(user: user, candidate: cand())
        #expect(m.contains("<屏幕信息>…</屏幕信息>") && m.contains("「effectshow.com 不是 Google 域名，别输 API key」"))
        #expect(m.contains("它看到：Chrome 停在 effectshow.com") && m.contains("用户自己有意在做的事"))
        #expect(m.components(separatedBy: "按要求只输出 JSON。").count == 2 && m.hasSuffix("按要求只输出 JSON。"))
    }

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

    @Test func configDecodesVerifierRole() throws {
        let c = try JSONDecoder().decode(SideRayConfig.self, from: Data(#"""
        {"roles":{"verifier":{"provider":"localproxy","model":"my/gpt-6.1-sol","extraBody":{"reasoning_effort":"none"}}},
         "watcher":{"verifyTimeoutSeconds":6}}
        """#.utf8))
        #expect(c.roles.verifier?.model == "my/gpt-6.1-sol" && c.watcher.verifyTimeoutSeconds == 6)
        let d = try JSONDecoder().decode(SideRayConfig.self, from: Data("{}".utf8))
        #expect(d.roles.verifier == nil && d.watcher.verifyTimeoutSeconds == 12)
        // Survives a settings save (encode → decode).
        let again = try JSONDecoder().decode(SideRayConfig.self, from: JSONEncoder().encode(c))
        #expect(again.roles.verifier == c.roles.verifier)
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
