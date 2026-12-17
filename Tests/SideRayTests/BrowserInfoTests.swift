import Foundation
import Testing
@testable import SideRay

/// URL lookup answers must describe the window we're looking at (several Chrome instances can run at once).
@Suite struct BrowserInfoTests {
    let ax = "LINUX DO - 新的理想型社区 - 内存用量高 - 1.0 GB - Google Chrome - Beer"

    @Test func acceptsMatchingWindow() {
        let r = BrowserInfo.parse(url: "https://linux.do/", mode: "normal", windowName: "LINUX DO - 新的理想型社区", axWindowTitle: ax)
        #expect(r == .init(url: "https://linux.do/", privateMode: false))
    }

    /// The real bug: an automation Chrome (--remote-debugging-port) answered instead of the user's one.
    @Test func dropsAnswerFromAnotherWindow() {
        #expect(BrowserInfo.parse(url: "https://www.douyin.com/search/x", mode: "normal",
                                  windowName: "发现更多精彩视频 - 抖音搜索", axWindowTitle: ax) == nil)
    }

    @Test func incognitoAndMissingValues() {
        let r = BrowserInfo.parse(url: "missing value", mode: "incognito", windowName: nil, axWindowTitle: ax)
        #expect(r == .init(url: nil, privateMode: true))
        #expect(BrowserInfo.parse(url: "", mode: nil, windowName: "", axWindowTitle: nil) == .init(url: nil, privateMode: false))
    }

    @Test func consistencyRules() {
        #expect(BrowserInfo.consistent(axTitle: "GitHub", windowName: "GitHub"))                       // Safari: identical
        #expect(BrowserInfo.consistent(axTitle: "GitHub - Google Chrome - Beer", windowName: "GitHub"))
        #expect(BrowserInfo.consistent(axTitle: "", windowName: "x") && BrowserInfo.consistent(axTitle: "x", windowName: ""))
        #expect(!BrowserInfo.consistent(axTitle: "GitHub - Google Chrome", windowName: "Gmail"))
    }

    @Test func fourCharCodes() {
        #expect(AE.code("core") == 0x636F_7265 && AE.code("URL ") == 0x5552_4C20)
    }
}

@Suite struct TestIsolationTests {
    @Test func testsNeverUseTheRealDataDir() {
        #expect(Paths.isTestRun)
        #expect(!Paths.home.path.hasSuffix("/.sideray"))
    }
}
