import CoreGraphics
import Foundation
import OboloCore
import Testing

/// The Home charts' geometry against the approved boards' numbers.
@Suite("iPhone Home geometry")
struct HomeGeometryTests {

    /// The board's 14 ticks: six categories, top to bottom 2, 2, 3, 2, 3, 2.
    private static let boardClusters = [5, 5, 4, 4, 3, 3, 3, 2, 2, 1, 1, 1, 0, 0]

    @Test("The rail spans the cube, with wider gaps between categories")
    func railRest() {
        let rail = RailGeometry(clusters: Self.boardClusters)
        #expect(rail.rest.first == RailGeometry.top)
        #expect(abs((rail.rest.last ?? 0) - RailGeometry.bottom) < 0.001)
        // 13 gaps, five of them between categories at 1.9×.
        #expect(abs((rail.rest[1] - rail.rest[0]) - 188 / 17.5) < 0.001)
        let inside = rail.rest[1] - rail.rest[0], across = rail.rest[2] - rail.rest[1]
        #expect(abs(across / inside - 1.9) < 0.001)
    }

    @Test("One tick sits in the middle; none means no rail")
    func railEdges() {
        #expect(RailGeometry(clusters: [0]).rest == [(RailGeometry.top + RailGeometry.bottom) / 2])
        #expect(RailGeometry(clusters: []).nearest(to: 200) == nil)
        #expect(RailGeometry(clusters: []).continuousIndex(at: 200) == nil)
    }

    @Test("The nearest tick locks, and the end ticks hold past either end")
    func railLock() {
        let rail = RailGeometry(clusters: Self.boardClusters)
        #expect(rail.nearest(to: 100) == 0)
        #expect(rail.nearest(to: 400) == 13)
        #expect(rail.nearest(to: rail.rest[6] + 1) == 6)
        #expect(rail.isOvershooting(RailGeometry.top - 1))
        #expect(!rail.isOvershooting(RailGeometry.top))
    }

    @Test("Past the ends the fisheye follows at 0.3×")
    func rubberBand() throws {
        let rail = RailGeometry(clusters: Self.boardClusters)
        let pitch = rail.rest[1] - rail.rest[0]
        let above = try #require(rail.continuousIndex(at: RailGeometry.top - 10))
        #expect(abs(above - (-3 / pitch)) < 0.000_1)
        #expect(rail.thumbY(for: RailGeometry.top - 10) == RailGeometry.top - 3)
        #expect(rail.thumbY(for: 200) == 200)
        #expect(rail.continuousIndex(at: rail.rest[4]) == 4)
    }

    @Test("The fisheye widens the gaps near the thumb and keeps the rail's span")
    func fisheye() {
        let rail = RailGeometry(clusters: Self.boardClusters)
        let open = rail.positions(around: 6)
        #expect(open.first == RailGeometry.top)
        #expect(abs((open.last ?? 0) - RailGeometry.bottom) < 0.001)
        let near = open[7] - open[6], far = open[1] - open[0]
        #expect(near > rail.rest[7] - rail.rest[6])
        #expect(far < rail.rest[1] - rail.rest[0])
        #expect(rail.positions(around: nil) == rail.rest)
    }

    @Test("Ticks are 30 pt under the thumb and fall back to 10 pt")
    func tickLengths() {
        #expect(RailGeometry.length(tick: 3, around: 3) == 30)
        #expect(RailGeometry.length(tick: 3, around: nil) == 10)
        let one = RailGeometry.length(tick: 4, around: 3), two = RailGeometry.length(tick: 5, around: 3)
        #expect(one > two && two > 10)
        #expect(RailGeometry.length(tick: 9, around: 3) < 10.01)
    }

    @Test("The projection and the floor grid match the board")
    func cube() {
        let origin = CubeGeometry.iso(0, 0, 0)
        #expect(origin == CGPoint(x: 201, y: 212))
        let corner = CubeGeometry.iso(-18, 142, 0)
        #expect(abs(corner.x - 62.4) < 0.1 && abs(corner.y - 274) < 0.1)
        let grid = CubeGeometry.floorGrid
        #expect(grid.lines.count == 14)
        #expect(grid.outline.count == 4)
    }

    @Test("Slabs share the height by amount, each at least 11 pt")
    func slabs() {
        // The board's AI tools and Fitness slabs: 126,76 and 18,56 of 183,31.
        let slabs = CubeGeometry.slabs([126.76, 18.56, 15.98, 10.12, 7.23, 4.66])
        #expect(slabs.count == 6)
        #expect(abs(slabs[0].z1 - 100.9) < 0.1)
        #expect(abs((slabs.last?.z1 ?? 0) - CubeGeometry.height) < 0.001)
        #expect(slabs.allSatisfy { $0.z1 - $0.z0 >= CubeGeometry.minimumSlab })
        #expect(CubeGeometry.slabs([]).isEmpty)
        #expect(CubeGeometry.slabs([0, 0]).isEmpty)
    }

    @Test("Pieces fill the slab's side, none narrower than 22 pt before scaling")
    func pieces() {
        let pieces = CubeGeometry.pieces([14.99, 2.83, 0.74])
        #expect(pieces.first?.u0 == 0)
        #expect(abs((pieces.last?.u1 ?? 0) - CubeGeometry.side) < 0.001)
        let widths = pieces.map { $0.u1 - $0.u0 }
        #expect(widths[0] > widths[1])
        #expect(abs(widths[1] - widths[2]) < 0.001)
    }

    @Test("A split slab parts 9 pt per gap around its middle, capped when crowded")
    func spread() {
        #expect(CubeGeometry.spread(index: 0, count: 3) == -9)
        #expect(CubeGeometry.spread(index: 2, count: 3) == 9)
        #expect(CubeGeometry.spread(index: 0, count: 1) == 0)
        let crowded = CubeGeometry.spread(index: 20, count: 21) - CubeGeometry.spread(index: 0, count: 21)
        #expect(crowded <= CubeGeometry.maximumSpread + 0.001)
    }

    @Test("Ring segments are at least 3.2° and close the circle")
    func ring() {
        let sweeps = RingGeometry.sweeps([104.8, 21.96, 1.02, 0.85])
        #expect(abs(sweeps.reduce(0, +) - 360) < 0.000_1)
        #expect(sweeps[3] >= RingGeometry.minimumSweep * 0.95)
        let arcs = RingGeometry.arcs([90, 270], gap: 1.4)
        #expect(arcs[0].start == 0.7 && arcs[0].end == 89.3)
        #expect(arcs[1].start == 90.7)
        #expect(RingGeometry.sweeps([0, 0]) == [0, 0])
    }

    @Test("Month columns and the axis match the board")
    func months() {
        #expect(MonthsGeometry.pitch == 28)
        #expect(MonthsGeometry.columnWidth == 18)
        #expect(MonthsGeometry.columnX(0) == 55)
        #expect(MonthsGeometry.columnX(11) == 363)
        #expect(MonthsGeometry.column(at: 0) == 0)
        #expect(MonthsGeometry.column(at: 260) == 7)
        #expect(MonthsGeometry.column(at: 999) == 11)
        let scale = MonthsGeometry.scale(maximum: 347.56)
        #expect(scale.top == 360)
        #expect(scale.guides == [100, 200, 300])
        #expect(abs(MonthsGeometry.y(100, top: 360) - 242.6) < 0.1)
        #expect(MonthsGeometry.scale(maximum: 0).guides == [100, 200, 300])
        #expect(MonthsGeometry.scale(maximum: 259.72).guides == [100, 200, 300])
        #expect(MonthsGeometry.scale(maximum: 30).guides == [10, 20, 30])
        let big = MonthsGeometry.scale(maximum: 2_400)
        #expect(big.guides == [500, 1_000, 1_500])
        #expect(big.top == 2_400)
    }

    @Test("A tap lands on a column from just above its top to its letter")
    func columnHit() {
        // August reaches up to y 70 in the board; December has no record.
        var tops: [CGFloat?] = Array(repeating: 200, count: 12)
        tops[7] = 70
        tops[11] = nil
        let august = MonthsGeometry.columnCentre(7)
        #expect(MonthsGeometry.columnHit(x: august, y: 60, tops: tops) == 7)
        #expect(MonthsGeometry.columnHit(x: august, y: 330, tops: tops) == 7)
        // Empty chart space above a column, or below its letter.
        #expect(MonthsGeometry.columnHit(x: MonthsGeometry.columnCentre(3), y: 120, tops: tops) == nil)
        #expect(MonthsGeometry.columnHit(x: august, y: 345, tops: tops) == nil)
        // Outside the year, and where nothing is drawn.
        #expect(MonthsGeometry.columnHit(x: 20, y: 250, tops: tops) == nil)
        #expect(MonthsGeometry.columnHit(x: MonthsGeometry.columnCentre(11), y: 300, tops: tops) == nil)
        // A tiny column is still at least 44 pt tall to the finger.
        tops[0] = MonthsGeometry.baseline - 2
        #expect(MonthsGeometry.columnHit(x: MonthsGeometry.columnCentre(0), y: MonthsGeometry.baseline - 40, tops: tops) == 0)
    }

    @Test("Once the finger lifts, the fisheye stays open around the picked tick")
    func fisheyeAfterLift() {
        let rail = RailGeometry(clusters: Self.boardClusters)
        #expect(rail.fisheyeIndex(finger: nil, active: nil) == nil)
        #expect(rail.fisheyeIndex(finger: nil, active: 9) == 9)
        #expect(rail.fisheyeIndex(finger: rail.rest[4], active: 9) == 4)
    }

    @Test("Amounts split around the number, whichever side the symbol sits")
    func split() {
        #expect(HomeText.split("183,31 €") == ("", "183,31", "€"))
        #expect(HomeText.split("€183.31") == ("€", "183.31", ""))
        #expect(HomeText.split("-") == ("", "-", ""))
        #expect(HomeText.signedWhole(-3.2, currency: "EUR", locale: Locale(identifier: "en_IE")).hasPrefix("−"))
    }
}
