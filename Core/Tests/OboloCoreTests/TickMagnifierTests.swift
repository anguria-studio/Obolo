import Testing
@testable import OboloCore

@Suite("Tick magnifier")
struct TickMagnifierTests {
    @Test("Every tick is 20 points at rest")
    func rest() {
        #expect((0..<100).allSatisfy { TickMagnifier.height(tick: $0, hovered: nil) == 20 })
        #expect(TickMagnifier.restHeight == 20 && TickMagnifier.fullHeight == 34)
    }

    @Test("The hovered tick is 34 points and its neighbours step down by distance")
    func stepsByDistance() {
        let heights = (40...60).map { TickMagnifier.height(tick: $0, hovered: 50) }
        #expect(heights == [20, 20, 20, 20, 20, 21, 22, 24, 27, 30, 34, 30, 27, 24, 22, 21, 20, 20, 20, 20, 20])
        #expect((0...5).map { TickMagnifier.lift(distance: $0) } == [14, 10, 7, 4, 2, 1])
        #expect(TickMagnifier.lift(distance: 6) == 0 && TickMagnifier.lift(distance: 99) == 0)
    }

    @Test("Both sides rise the same, and the ends of the meter have no special case")
    func symmetricAndAtTheEdges() {
        for distance in 0...8 {
            #expect(TickMagnifier.lift(distance: distance) == TickMagnifier.lift(distance: -distance))
        }
        #expect((0...6).map { TickMagnifier.height(tick: $0, hovered: 0) } == [34, 30, 27, 24, 22, 21, 20])
        #expect((93...99).map { TickMagnifier.height(tick: $0, hovered: 99) } == [20, 21, 22, 24, 27, 30, 34])
    }

    @Test("The pointer's tick follows its position, and is nothing outside the meter")
    func tickUnderThePointer() {
        #expect(TickMagnifier.tick(at: 0, width: 500, count: 100) == 0)
        #expect(TickMagnifier.tick(at: 4.9, width: 500, count: 100) == 0)
        #expect(TickMagnifier.tick(at: 5, width: 500, count: 100) == 1)
        #expect(TickMagnifier.tick(at: 252, width: 500, count: 100) == 50)
        #expect(TickMagnifier.tick(at: 499.9, width: 500, count: 100) == 99)
        #expect(TickMagnifier.tick(at: 500, width: 500, count: 100) == nil)
        #expect(TickMagnifier.tick(at: -1, width: 500, count: 100) == nil)
        #expect(TickMagnifier.tick(at: 10, width: 0, count: 100) == nil)
        #expect(TickMagnifier.tick(at: 10, width: 500, count: 0) == nil)
    }
}
