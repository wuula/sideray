import AppKit
import Testing
@testable import SideRay

@Suite struct BubbleGeometryTests {
    let area = NSRect(x: 0, y: 0, width: 1440, height: 875)

    @Test func goesToHerRightWhenSheIsOnTheLeft() {
        let a = DockAnchor(figure: NSRect(x: 20, y: 800, width: 60, height: 60), area: area)
        let p = BubbleGeometry.place(body: NSSize(width: 300, height: 34), anchor: a, radius: 17)
        #expect(p.tailOnLeft)
        #expect(p.frame.minX == 80 + BubbleGeometry.gap)
        #expect(p.body.minX == p.frame.minX + BubbleGeometry.tail)
        #expect(p.frame.maxY <= area.maxY - 4)
    }

    @Test func goesToHerLeftWhenSheIsOnTheRight() {
        let a = DockAnchor(figure: NSRect(x: 1370, y: 190, width: 60, height: 60), area: area)
        let p = BubbleGeometry.place(body: NSSize(width: 420, height: 70), anchor: a, radius: 17)
        #expect(!p.tailOnLeft)
        #expect(p.frame.maxX == 1370 - BubbleGeometry.gap)
        #expect(p.frame.midY == 220)                 // centred on her
        #expect(p.tailY == 35)
    }

    @Test func staysOnScreenAndTailStillPointsAtHer() {
        // Pushed against the top: the bubble is clamped, the tail moves toward her but stays off the corners.
        let a = DockAnchor(figure: NSRect(x: 20, y: 815, width: 60, height: 60), area: area)
        let p = BubbleGeometry.place(body: NSSize(width: 300, height: 70), anchor: a, radius: 17)
        #expect(p.frame.maxY == area.maxY - 4)
        #expect(p.tailY <= 70 - 17)
        #expect(p.tailY >= 17)
    }

    @Test func pictureStacksUnderTheBubbleOrAboveWhenNoRoom() {
        let low = DockAnchor(figure: NSRect(x: 20, y: 400, width: 60, height: 60), area: area)
        let p = BubbleGeometry.place(body: NSSize(width: 300, height: 34), anchor: low, radius: 17)
        let pic = BubbleGeometry.stack(NSSize(width: 200, height: 150), under: p, area: area)
        #expect(pic.maxY == p.body.minY - 8)
        #expect(pic.minX == p.body.minX)             // flush with the edge nearest her

        let bottom = DockAnchor(figure: NSRect(x: 1370, y: 10, width: 60, height: 60), area: area)
        let q = BubbleGeometry.place(body: NSSize(width: 300, height: 34), anchor: bottom, radius: 17)
        let pic2 = BubbleGeometry.stack(NSSize(width: 200, height: 150), under: q, area: area)
        #expect(pic2.minY == q.body.maxY + 8)
        #expect(pic2.maxX == q.body.maxX)
    }

    @Test func inputGrowsIntoTheScreenAndStopsAtTheEdge() {
        // She's on the lower half: the input row stays level with her, the transcript grows upward.
        let low = DockAnchor(figure: NSRect(x: 1370, y: 190, width: 60, height: 60), area: area)
        let g = BubbleGeometry.placeGrowing(width: 460, row: 44, extra: 200, spacing: 12, anchor: low, radius: 14)
        #expect(g.growsUp)
        #expect(g.placement.frame.minY == CGFloat(198))
        #expect(g.placement.frame.height == CGFloat(256))
        #expect(g.placement.tailY == CGFloat(22))                 // tail at the input row
        #expect(!g.placement.tailOnLeft)

        // Upper half: grows downward, and a long transcript is cut at the bottom of the screen.
        let high = DockAnchor(figure: NSRect(x: 20, y: 600, width: 60, height: 60), area: area)
        let h = BubbleGeometry.placeGrowing(width: 460, row: 44, extra: 2000, spacing: 12, anchor: high, radius: 14)
        #expect(!h.growsUp)
        #expect(h.placement.frame.maxY == CGFloat(652))
        #expect(h.placement.frame.minY == area.minY + 4)
        #expect(h.extra < 2000)

        let empty = BubbleGeometry.placeGrowing(width: 460, row: 44, extra: 0, spacing: 12, anchor: high, radius: 14)
        #expect(empty.placement.frame.height == CGFloat(44))
    }

    @Test func captionMovesOutOfTheInputBubblesWay() {
        let a = DockAnchor(figure: NSRect(x: 1370, y: 190, width: 60, height: 60), area: area)
        let input = BubbleGeometry.placeGrowing(width: 460, row: 44, extra: 150, spacing: 12, anchor: a, radius: 14)
        let cap = BubbleGeometry.place(body: NSSize(width: 300, height: 34), anchor: a, radius: 17)
        let (moved, tail) = BubbleGeometry.avoiding(cap, input.placement.frame, area: area)
        #expect(!tail)
        #expect(!moved.frame.intersects(input.placement.frame))
        #expect(moved.frame.minX == cap.frame.minX)

        let far = BubbleGeometry.Placement(frame: NSRect(x: 0, y: 700, width: 100, height: 34), tailOnLeft: true, tailY: 17)
        let (same, keepsTail) = BubbleGeometry.avoiding(far, input.placement.frame, area: area)
        #expect(keepsTail)
        #expect(same == far)
    }
}
