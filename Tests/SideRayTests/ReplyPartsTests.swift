import Testing
@testable import SideRay

@Suite struct ReplyPartsTests {
    @Test func plainReplyIsAllLead() {
        let p = ReplyParts("先 pull 再推。")
        #expect(p.lead == "先 pull 再推。")
        #expect(p.details == nil)
    }

    @Test func splitsOnDashLine() {
        let p = ReplyParts("用 rebase 合并。\n---\n1. git fetch\n2. git rebase origin/main\n")
        #expect(p.lead == "用 rebase 合并。")
        #expect(p.details == "1. git fetch\n2. git rebase origin/main")
    }

    @Test func onlyFirstMarkerSplits() {
        let p = ReplyParts("结论\n ---- \n上半\n---\n下半")
        #expect(p.lead == "结论")
        #expect(p.details == "上半\n---\n下半")
    }

    @Test func markerFirstOrEmptyDetails() {
        #expect(ReplyParts("---\n只有详情") == ReplyParts(lead: "只有详情"))
        #expect(ReplyParts("结论\n---\n  ") == ReplyParts(lead: "结论"))
    }

    @Test func shortDashesAreText() {
        #expect(ReplyParts("a\n--\nb").details == nil)
        #expect(ReplyParts("x---y").details == nil)
    }

    @Test func streamingHoldsBackAPartialMarker() {
        #expect(ReplyParts("结论。\n-", streaming: true).lead == "结论。")
        #expect(ReplyParts("结论。\n--", streaming: true).lead == "结论。")
        #expect(ReplyParts("结论。\n---", streaming: true) == ReplyParts(lead: "结论。"))
        #expect(ReplyParts("结论。\n--", streaming: false).lead == "结论。\n--")
    }
}
