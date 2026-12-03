import CoreGraphics
import Testing

/// Resize handles of a pending area: hit-testing and resizing.
@Suite struct SelectionHandleTests {
    let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func hitsCornersAndEdges() {
        #expect(SelectionHandle.hit(CGPoint(x: 100, y: 200), in: rect) == .topLeft)
        #expect(SelectionHandle.hit(CGPoint(x: 304, y: 96), in: rect) == .bottomRight)
        #expect(SelectionHandle.hit(CGPoint(x: 200, y: 202), in: rect) == .top)
        #expect(SelectionHandle.hit(CGPoint(x: 98, y: 150), in: rect) == .left)
        #expect(SelectionHandle.hit(CGPoint(x: 300, y: 150), in: rect) == .right)
        #expect(SelectionHandle.hit(CGPoint(x: 200, y: 100), in: rect) == .bottom)
    }

    @Test func missesInsideAndFarAway() {
        #expect(SelectionHandle.hit(CGPoint(x: 200, y: 150), in: rect) == nil)
        #expect(SelectionHandle.hit(CGPoint(x: 50, y: 150), in: rect) == nil)
        #expect(SelectionHandle.hit(CGPoint(x: 100, y: 260), in: rect) == nil)
    }

    @Test func tinyAreaPicksTheClosestEdge() {
        let tiny = CGRect(x: 100, y: 100, width: 10, height: 10)
        #expect(SelectionHandle.hit(CGPoint(x: 101, y: 105), in: tiny) == .left)
        #expect(SelectionHandle.hit(CGPoint(x: 109, y: 105), in: tiny) == .right)
        #expect(SelectionHandle.hit(CGPoint(x: 109, y: 109), in: tiny) == .topRight)
    }

    @Test func edgeMovesOnlyItsSide() {
        let r = SelectionHandle.right.resize(rect, dx: 50, dy: 30, within: screen)
        #expect(r == CGRect(x: 100, y: 100, width: 250, height: 100))
        let t = SelectionHandle.top.resize(rect, dx: 50, dy: 30, within: screen)
        #expect(t == CGRect(x: 100, y: 100, width: 200, height: 130))
    }

    @Test func cornerKeepsTheOppositeCorner() {
        let r = SelectionHandle.bottomLeft.resize(rect, dx: -20, dy: -40, within: screen)
        #expect(r == CGRect(x: 80, y: 60, width: 220, height: 140))
        #expect(r.maxX == rect.maxX && r.maxY == rect.maxY)
    }

    @Test func staysOnScreen() {
        let r = SelectionHandle.topLeft.resize(rect, dx: -500, dy: 2000, within: screen)
        #expect(r == CGRect(x: 0, y: 100, width: 300, height: 700))
    }

    @Test func neverCollapsesOrFlips() {
        let r = SelectionHandle.left.resize(rect, dx: 400, dy: 0, within: screen)
        #expect(r.width == SelectionHandle.minimumSize)
        #expect(r.maxX == rect.maxX)
        let b = SelectionHandle.bottom.resize(rect, dx: 0, dy: 500, within: screen)
        #expect(b.height == SelectionHandle.minimumSize)
        #expect(b.maxY == rect.maxY)
    }
}

extension SelectionHandleTests {
    @Test func tinyAreaKeepsItsMiddleMovable() {
        let tiny = CGRect(x: 100, y: 100, width: 10, height: 10)
        #expect(SelectionHandle.hit(CGPoint(x: 105, y: 105), in: tiny) == nil)
    }
}

extension SelectionHandleTests {
    @Test func tinyAreaBracketsStayGrabbable() {
        let tiny = CGRect(x: 100, y: 100, width: 10, height: 10)
        #expect(SelectionHandle.hit(CGPoint(x: 94, y: 94), in: tiny) == .bottomLeft)
        #expect(SelectionHandle.hit(CGPoint(x: 116, y: 105), in: tiny) == .right)
    }
}
