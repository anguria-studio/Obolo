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
        // The rail is centred on the ring, 188 pt tall.
        #expect((RailGeometry.top + RailGeometry.bottom) / 2 == RingGeometry.centre.y)
        #expect(RailGeometry.top == 92 && RailGeometry.bottom == 280)
        #expect(RailGeometry(clusters: []).nearest(to: 200) == nil)
        #expect(RailGeometry(clusters: []).continuousIndex(at: 200) == nil)
    }

    @Test("The nearest tick locks, and the end ticks hold past either end")
    func railLock() {
        let rail = RailGeometry(clusters: Self.boardClusters)
        #expect(rail.nearest(to: 40) == 0)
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
        // Six pieces: 36 pt in all, 7.2 each. They end clear of the ruler's strip.
        #expect(abs(CubeGeometry.spread(index: 5, count: 6) - CubeGeometry.spread(index: 0, count: 6) - 36) < 0.001)
        for count in 1...6 {
            let gaps = (1..<max(2, count)).map { CubeGeometry.spread(index: $0, count: count) - CubeGeometry.spread(index: $0 - 1, count: count) }
            if count > 1 { #expect(gaps.allSatisfy { abs($0 - min(9, 36 / CGFloat(count - 1))) < 0.001 }) }
            let end = CubeGeometry.side + CubeGeometry.pull + CubeGeometry.spread(index: count - 1, count: count)
            #expect(CubeGeometry.iso(end, 0, 100).x < RulerGeometry.strip.minX)
        }
    }

    @Test("Each chart's strip: past the ring and centred on it on Subs, along the cube's height on Category")
    func railStrips() {
        let cube = RulerGeometry.strip, ring = RailGeometry.ringStrip
        #expect(cube == CGRect(x: 350, y: 54, width: 52, height: 244))
        #expect(ring == CGRect(x: 350, y: 68, width: 52, height: 236))
        #expect(ring.width >= 44)
        // The longest tick starts inside it.
        #expect(RailGeometry.x - RailGeometry.length(tick: 0, around: 0) >= ring.minX)
        // No point of the ring, grown or not, is in it.
        for degree in stride(from: 0.0, to: 360, by: 0.5) {
            let angle = (degree - 90) * .pi / 180
            for radius in [RingGeometry.inner, RingGeometry.outer, RingGeometry.pickedOuter + 0.5] {
                let point = CGPoint(x: RingGeometry.centre.x + radius * cos(angle), y: RingGeometry.centre.y + radius * sin(angle))
                #expect(!ring.contains(point))
            }
        }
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

    @Test("The Months chart owns its columns down through their letters, and nothing else")
    func columnHit() {
        // August reaches up to y 70 in the board; December has no record.
        var tops: [CGFloat?] = Array(repeating: 200, count: 12)
        tops[7] = 70
        tops[11] = nil
        let august = MonthsGeometry.columnCentre(7), april = MonthsGeometry.columnCentre(3)
        func hit(_ x: CGFloat, _ y: CGFloat) -> Int? { MonthsGeometry.columnHit(x: x, y: y, tops: tops) }
        #expect(hit(august, 63) == 7)
        #expect(hit(august, 61) == nil)
        // Its letter belongs to it too; the year row under the letters does not.
        #expect(hit(august, MonthsGeometry.letterY) == 7)
        #expect(hit(august, MonthsGeometry.yearRow.minY - 1) == 7)
        #expect(hit(august, MonthsGeometry.yearRow.minY + 1) == nil)
        #expect(hit(august, 350) == nil)
        // The empty space above a column, beside a taller one or not, does not.
        #expect(hit(april, 180) == nil)
        #expect(hit(april, 195) == 3)
        // Nor the left gutter, nor the right edge.
        #expect(hit(MonthsGeometry.left - 1, 320) == nil)
        #expect(hit(MonthsGeometry.right + 1, 320) == nil)
        // No column: only the letter.
        #expect(hit(MonthsGeometry.columnCentre(11), 300) == nil)
        #expect(hit(MonthsGeometry.columnCentre(11), 330) == 11)
        // A tiny column is still 44 pt tall to the finger.
        tops[0] = MonthsGeometry.baseline - 2
        #expect(hit(MonthsGeometry.columnCentre(0), MonthsGeometry.baseline - 43) == 0)
        #expect(hit(MonthsGeometry.columnCentre(0), MonthsGeometry.baseline - 45) == nil)
        // The gesture's shape and the hit test are the same rectangles, side by side.
        let rects = MonthsGeometry.hitRects(tops: tops)
        #expect(rects.count == 12)
        #expect(zip(rects, rects.dropFirst()).allSatisfy { abs($0.maxX - $1.minX) < 0.001 })
    }

    @Test("Screen points map into a fitted, centred chart")
    func chartPoint() {
        // A 393 pt wide phone with a shorter chart area.
        let frame = CGRect(x: 0, y: 230, width: 393, height: 330)
        let scale = ChartSpace.scale(in: frame.size)
        #expect(abs(scale - 330.0 / 354) < 0.000_1)
        let middle = ChartSpace.point(at: CGPoint(x: frame.midX, y: frame.midY), in: frame)
        #expect(middle == CGPoint(x: 201, y: 177))
        let rail = ChartSpace.point(at: CGPoint(x: frame.midX + (384 - 201) * scale, y: frame.midY), in: frame)
        #expect(abs(rail.x - 384) < 0.001)
        #expect(RulerGeometry.strip.contains(rail))
        // Above the strips the swipe between charts has it.
        #expect(!RailGeometry.ringStrip.contains(CGPoint(x: 384, y: 60)))
        #expect(!RulerGeometry.strip.contains(CGPoint(x: 384, y: 40)))
        // Months' taller space fits the same area smaller, centred all the same.
        let months = ChartSpace.scale(in: frame.size, height: ChartSpace.monthsHeight)
        #expect(abs(months - 330.0 / 380) < 0.000_1)
        let monthsMiddle = ChartSpace.point(at: CGPoint(x: frame.midX, y: frame.midY), in: frame, height: ChartSpace.monthsHeight)
        #expect(monthsMiddle == CGPoint(x: 201, y: 190))
        let row = ChartSpace.point(
            at: CGPoint(x: frame.midX, y: frame.midY + (MonthsGeometry.yearRowY - 190) * months), in: frame, height: ChartSpace.monthsHeight
        )
        #expect(MonthsGeometry.yearRow.contains(row))
    }

    @Test("Months' year row: under the letters, a 44 pt band inside the chart, at the content edges")
    func yearRow() {
        let row = MonthsGeometry.yearRow
        #expect(row.height == 44 && row.minX == 16 && row.maxX == ChartSpace.width - 16)
        #expect(row.maxY <= ChartSpace.monthsHeight)
        #expect(row.minY > MonthsGeometry.letterY + 6)
        #expect(MonthsGeometry.yearRowY - MonthsGeometry.yearPillHeight / 2 > MonthsGeometry.letterY + 6)
    }

    @Test("A slab slides then splits, and retraces it closing with no step or overshoot")
    func slabPose() {
        let closed = CubeGeometry.slabPose(0), open = CubeGeometry.slabPose(1)
        #expect(closed.out == 0 && closed.split == 0 && closed.parts == 0)
        #expect(open.out == 1 && open.split == 1 && open.parts == 1)
        // The gaps are shut before the slab is home, and it looks whole only there.
        let late = CubeGeometry.slabPose(0.35)
        #expect(late.split == 0 && late.out > 0.3)
        #expect(CubeGeometry.slabPose(0.1).parts > 0)
        var last = closed
        for step in 1...200 {
            let pose = CubeGeometry.slabPose(Double(step) / 200)
            #expect(pose.out >= last.out && pose.split >= last.split && pose.parts >= last.parts)
            #expect(pose.out - last.out < 0.02 && pose.split - last.split < 0.02 && pose.parts - last.parts < 0.02)
            last = pose
        }
        // A spring's tail past either end stays within the pose.
        #expect(CubeGeometry.slabPose(-0.05).out == 0 && CubeGeometry.slabPose(1.05).split == 1)
    }

    @Test("Closing fades each piece straight to the whole slab: no brightness pulse")
    func pieceOpacity() {
        for own in [CubeGeometry.openOpacity, CubeGeometry.litOpacity, CubeGeometry.dimOpacity] {
            let whole = CubeGeometry.pieceOpacity(own, parts: 0)
            #expect(abs(whole.right - CubeGeometry.wholeOpacity.right) < 0.000_1)
            #expect(abs(whole.left - CubeGeometry.wholeOpacity.left) < 0.000_1)
            #expect(abs(whole.top - CubeGeometry.wholeOpacity.top) < 0.000_1)
            let tops = (0...50).map { CubeGeometry.pieceOpacity(own, parts: 1 - Double($0) / 50).top }
            let falling = zip(tops, tops.dropFirst()).allSatisfy { $0 >= $1 }
            let rising = zip(tops, tops.dropFirst()).allSatisfy { $0 <= $1 }
            #expect(falling || rising)
            #expect(abs(CubeGeometry.pieceOpacity(own, parts: 1).left - own.left) < 0.000_1)
        }
        // A whole category is lit the same; one piece stands out from the others.
        #expect((0..<6).allSatisfy { CubeGeometry.pieceOpacity(index: $0, lit: nil) == (0.52, 0.34, 0.44) })
        #expect(CubeGeometry.pieceOpacity(index: 2, lit: 2) == (0.85, 0.62, 0.72))
        #expect(CubeGeometry.pieceOpacity(index: 1, lit: 2) == (0.3, 0.16, 0.24))
    }

    @Test("A split slab's outline edges are the whole slab's; the rest fade")
    func pieceEdges() {
        let middle = CubeGeometry.pieceEdges(u0: 20, u1: 60, z0: 0, z1: 30, isFirst: false, isLast: false)
        #expect(middle.outer.count == 3 && middle.inner.count == 6)
        let alone = CubeGeometry.pieceEdges(u0: 0, u1: 124, z0: 0, z1: 30, isFirst: true, isLast: true)
        #expect(alone.inner.isEmpty && alone.outer.count == 9)
    }

    @Test("Light cube: only uncovered roofs show, at rest and with a slab slid out")
    func roofs() {
        func shown(count: Int, lifted: Int?) -> [Int] {
            (0..<count).filter { CubeGeometry.showsRoof($0, count: count, lifted: lifted) }
        }
        // At rest: the top slab's alone.
        #expect(shown(count: 6, lifted: nil) == [5])
        // A slab out: its own, the one below it, and the top.
        #expect(shown(count: 6, lifted: 2) == [1, 2, 5])
        #expect(shown(count: 6, lifted: 0) == [0, 5])
        #expect(shown(count: 6, lifted: 5) == [4, 5])
        #expect(shown(count: 6, lifted: 4) == [3, 4, 5])
        // One slab, and nonsense lifts.
        #expect(shown(count: 1, lifted: nil) == [0])
        #expect(shown(count: 1, lifted: 0) == [0])
        #expect(shown(count: 6, lifted: 9) == [5])
        #expect(shown(count: 0, lifted: nil).isEmpty)
        #expect(!CubeGeometry.showsRoof(-1, count: 6, lifted: 0))
        // While the stack builds, a roof stays until the slab above has landed on it.
        #expect(CubeGeometry.showsRoof(2, count: 6, lifted: nil, aboveLanded: false))
        #expect(!CubeGeometry.showsRoof(2, count: 6, lifted: nil, aboveLanded: true))
        #expect(CubeGeometry.showsRoof(5, count: 6, lifted: nil, aboveLanded: true))
        #expect(!CubeGeometry.showsRoof(6, count: 6, lifted: nil, aboveLanded: false))
        // The bottom slab alone has no backing.
        #expect(!CubeGeometry.isBacked(0) && (1..<6).allSatisfy(CubeGeometry.isBacked))
    }

    @Test("Light cube: lighter faces and edges; the dark ones unchanged")
    func lightShading() {
        #expect(CubeGeometry.wholeOpacity(isLight: true) == (0.34, 0.24, 0.16))
        #expect(CubeGeometry.wholeOpacity(isLight: false) == (0.38, 0.2, 0.3))
        #expect(CubeGeometry.edgeOpacity(isLight: true) == 0.8 && CubeGeometry.edgeOpacity(isLight: false) == 1)
        #expect(CubeGeometry.backingOpacity == 0.78)
        // A light piece closes to the light slab.
        let closed = CubeGeometry.pieceOpacity(CubeGeometry.litOpacity, parts: 0, whole: CubeGeometry.lightWholeOpacity)
        #expect(abs(closed.top - 0.16) < 0.000_1 && abs(closed.right - 0.34) < 0.000_1)
    }

    @Test("A piece's roof edges split off its other edges, and add back up to them")
    func roofEdges() {
        func key(_ edge: (CGPoint, CGPoint)) -> String { "\(edge.0.x),\(edge.0.y),\(edge.1.x),\(edge.1.y)" }
        for (u0, u1, isFirst, isLast) in [(CGFloat(20), CGFloat(60), false, false), (0, 124, true, true), (0, 40, true, false)] {
            let all = CubeGeometry.pieceEdges(u0: u0, u1: u1, z0: 0, z1: 30, isFirst: isFirst, isLast: isLast)
            let rest = CubeGeometry.pieceEdges(u0: u0, u1: u1, z0: 0, z1: 30, isFirst: isFirst, isLast: isLast, roof: false)
            let roof = CubeGeometry.roofEdges(u0: u0, u1: u1, z1: 30, isFirst: isFirst)
            #expect(Set((rest.outer + roof.outer).map(key)) == Set(all.outer.map(key)))
            #expect(Set((rest.inner + roof.inner).map(key)) == Set(all.inner.map(key)))
            #expect(roof.outer.count + roof.inner.count == 2)
        }
    }

    @Test("With no finger down, the fisheye stays open around a tapped tick")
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

    @Test("Ring tilt interpolates smoothly from flat Blueprint to Cube's isometric angle and stays clear of the rail")
    func ringTiltProjection() {
        #expect(abs(RingTilt.yScale(0) - 1) < 0.000_1)
        #expect(abs(RingTilt.zScale(0)) < 0.000_1)
        #expect(abs(RingTilt.yScale(1) - RingTilt.isometricYScale) < 0.000_1)
        #expect(abs(RingTilt.zScale(1) - 1) < 0.000_1)
        #expect(RingTilt.zScale(-0.1) == 0)

        // Projection & unprojection round-trip cleanly across tilts and elevations.
        for tilt in [0.0, 0.35, 0.7, 1.0] {
            for deg in [0.0, 45, 90, 180, 270, 315] {
                let p = RingTilt.project(radius: 120, degrees: deg, z: 18, tilt: tilt)
                let back = RingTilt.unproject(p, atZ: 18, tilt: tilt)
                #expect(abs(back.radius - 120) < 0.01)
                let diff = abs(back.degrees - deg)
                #expect(min(diff, 360 - diff) < 0.01)
            }
        }

        // The isometric floor grid and 2D blueprint outer ring both stay clear of the rail's touch strip.
        #expect(RingGeometry.centre.x + RingTilt.blueprintOuterRadius < RailGeometry.ringStrip.minX)
        let floor = RingTilt.floorGrid(tilt: 1)
        #expect(floor.outline.allSatisfy { !RailGeometry.ringStrip.contains($0) && $0.x > 16 })
    }

    @Test("Ring tilt drag rubber-bands past 0 and 1, and snaps using velocity prediction")
    func ringTiltGesture() {
        #expect(RingTilt.dragged(from: 0, dy: 0) == 0)
        #expect(abs(RingTilt.dragged(from: 0, dy: RingTilt.dragDistance) - 1) < 0.000_1)
        #expect(RingTilt.dragged(from: 0, dy: -40) < 0 && RingTilt.dragged(from: 0, dy: -40) > -0.1)
        #expect(RingTilt.dragged(from: 1, dy: 40) > 1 && RingTilt.dragged(from: 1, dy: 40) < 1.1)
        #expect(RingTilt.snapped(from: 0, dy: 60, predictedDy: 90) == 1)
        #expect(RingTilt.snapped(from: 0, dy: 20, predictedDy: 25) == 0)
        #expect(RingTilt.snapped(from: 1, dy: -60, predictedDy: -100) == 0)
        #expect(RingTilt.snapped(from: 1, dy: -15, predictedDy: -20) == 1)
    }

    @Test("Arc tangent splitting avoids artificial seams while ordering back-to-front")
    func ringTiltSplitArc() {
        // An arc crossing 270° splits into two contiguous pieces with end-caps only at real boundaries.
        let across = RingTilt.splitArc(start: 160, end: 320)
        #expect(across.count == 2)
        #expect(across[0].start == 160 && across[0].end == 270 && across[0].hasStartCap && !across[0].hasEndCap)
        #expect(across[1].start == 270 && across[1].end == 320 && !across[1].hasStartCap && across[1].hasEndCap)
        // Front half (160…270) is closer to viewer (higher depth) than back half (270…320).
        #expect(across[0].depth > across[1].depth)

        // An arc spanning both 90° and 270° splits into three pieces, end-caps only on outer ends.
        let wide = RingTilt.splitArc(start: 20, end: 340)
        #expect(wide.count == 3)
        #expect(wide[0].hasStartCap && !wide[0].hasEndCap)
        #expect(!wide[1].hasStartCap && !wide[1].hasEndCap)
        #expect(!wide[2].hasStartCap && wide[2].hasEndCap)
    }
}
