import CoreGraphics
import Foundation
import Testing

@Suite("Ring taps")
struct RingHitTests {
    /// The sample library's monthly amounts, in rail order, and their categories.
    static let amounts: [Double] = [2.99, 1.67, 3.9, 3.33, 8.25, 1.02, 0.85, 7.99, 7.99, 14.99, 2.83, 0.74, 104.8, 21.96]
    static let clusters: [Int] = [5, 5, 4, 4, 3, 3, 3, 2, 2, 1, 1, 1, 0, 0]

    private func model(_ amounts: [Double], _ clusters: [Int], grown: Int? = nil) -> (hit: RingHitModel, items: [RingGeometry.Run], arcs: [RingGeometry.Run]) {
        let (items, arcs) = RingGeometry.layout(amounts: amounts, categories: clusters)
        return (RingHitModel(items: items, arcs: arcs, grown: grown), items, arcs)
    }

    /// `degrees` clockwise from twelve.
    private func point(_ degrees: Double, _ radius: CGFloat) -> CGPoint {
        let angle = degrees * .pi / 180
        return CGPoint(
            x: RingGeometry.centre.x + radius * sin(angle),
            y: RingGeometry.centre.y - radius * cos(angle)
        )
    }

    private func middle(_ run: RingGeometry.Run) -> Double { (run.start + run.end) / 2 }

    /// What the circle at `radius` picks, every quarter of a degree.
    private func round(_ model: RingHitModel, _ radius: CGFloat) -> [RingHit?] {
        stride(from: 0.125, to: 360, by: 0.25).map { model.hit(point($0, radius)) }
    }

    @Test("Inside 76 is nothing, 76 to 100 arcs, 100 to the edge segments")
    func bands() {
        let (hit, items, arcs) = model(Self.amounts, Self.clusters)
        let angle = middle(items[1])
        let category = RingHit.category(items[1].category)
        #expect(hit.hit(RingGeometry.centre) == nil)
        #expect(hit.hit(point(angle, 75.9)) == nil)
        for radius in [76.1, 88, 93, 99.9] as [CGFloat] { #expect(hit.hit(point(angle, radius)) == category) }
        for radius in [100.1, 104, 120, 137.9] as [CGFloat] { #expect(hit.hit(point(angle, radius)) == .item(1)) }
        #expect(hit.hit(point(angle, 138.1)) == nil)
        // Grown, it reaches further; its neighbours do not.
        let grown = RingHitModel(items: items, arcs: arcs, grown: 1)
        #expect(grown.hit(point(angle, 147.9)) == .item(1))
        #expect(grown.hit(point(angle, 148.1)) == nil)
        #expect(grown.hit(point(middle(items[0]), 140)) == nil)
    }

    @Test("Every segment and every arc answers in its drawn middle, and no angle is dead")
    func middles() {
        for (amounts, clusters) in Self.libraries {
            let (hit, items, arcs) = model(amounts, clusters)
            for (index, item) in items.enumerated() { #expect(hit.hit(point(middle(item), 120)) == .item(index)) }
            for arc in arcs {
                for radius in [77, 93, 99] as [CGFloat] {
                    #expect(hit.hit(point(middle(arc), radius)) == .category(arc.category))
                }
            }
            for radius in [80, 93, 110] as [CGFloat] { #expect(!round(hit, radius).contains(nil)) }
            #expect(abs(hit.shares.reduce(0) { $0 + $1.end - $1.start } - 360) < 0.001)
        }
    }

    @Test("Arcs wide enough keep their boundaries; a gap goes to its nearer side")
    func boundaries() {
        let (hit, _, arcs) = model([100, 120, 140], [0, 1, 2])
        for index in arcs.indices {
            let next = (index + 1) % arcs.count
            let edge = arcs[index].end + RingGeometry.categoryGap / 2
            #expect(hit.hit(point(edge - 0.2, 93)) == .category(arcs[index].category))
            #expect(hit.hit(point(edge + 0.2, 93)) == .category(arcs[next].category))
        }
    }

    @Test("Thin arcs borrow up to 16 degrees, from wider neighbours only")
    func thin() {
        // A 3 degree arc between two wide ones, and across twelve o'clock.
        for clusters in [[0, 1, 2], [1, 2, 0], [2, 0, 1]] {
            let amounts = clusters.map { $0 == 1 ? 3.0 : 178 }
            let (hit, _, _) = model(amounts, Array(clusters.indices))
            for (index, share) in hit.shares.sorted(by: { $0.category < $1.category }).enumerated() {
                let wide = share.end - share.start
                if clusters[index] == 1 { #expect(abs(wide - 16) < 0.3) } else { #expect(wide > 160) }
            }
        }
        for (amounts, clusters) in Self.libraries {
            let (hit, _, arcs) = model(amounts, clusters)
            for arc in arcs {
                let share = hit.shares.first { $0.category == arc.category }
                #expect((share.map { $0.end - $0.start } ?? 0) >= min(Double(RingHitModel.wantedArc), arc.sweep) - 0.001)
            }
        }
    }

    @Test("One category is the whole circle, and none is nothing")
    func one() {
        let (hit, _, _) = model([4, 5], [0, 0])
        #expect(round(hit, 93).allSatisfy { $0 == .category(0) })
        let (single, _, _) = model([9], [0])
        #expect(round(single, 93).allSatisfy { $0 == .category(0) } && round(single, 120).allSatisfy { $0 == .item(0) })
        let (none, _, _) = model([], [])
        #expect(round(none, 93).allSatisfy { $0 == nil } && round(none, 120).allSatisfy { $0 == nil })
        let (free, _, _) = model([0, 0], [0, 1])
        #expect(round(free, 120).allSatisfy { $0 == nil })
    }

    @Test("The sample library's arcs")
    func sample() {
        let (hit, _, arcs) = model(Self.amounts, Self.clusters)
        let drawn = arcs.map { String(format: "%.1f", $0.sweep) }
        let touch = arcs.map { arc in
            hit.shares.first { $0.category == arc.category }.map { String(format: "%.1f", $0.end - $0.start) } ?? ""
        }
        #expect(drawn == ["9.0", "14.0", "22.3", "31.0", "37.7", "245.9"])
        #expect(touch == ["16.0", "16.0", "16.8", "31.0", "37.7", "242.4"])
    }

    @Test("Tilted 3D isometric ring hits segments, lifted segments, and inner arcs accurately")
    func tiltedHits() {
        // 1. Even-height ring: every segment's top face is unoccluded and hits itself.
        let evenAmounts = Array(repeating: 10.0, count: 6)
        let evenClusters = Array(0..<6)
        let (evenItems, evenArcs) = RingGeometry.layout(amounts: evenAmounts, categories: evenClusters)
        let evenHeights = RingTilt.heights(evenAmounts)
        let evenTilted = RingHitModel(items: evenItems, arcs: evenArcs, tilt: 1, heights: evenHeights)
        #expect(evenTilted.hit(RingTilt.centre(1)) == nil)
        for (index, item) in evenItems.enumerated() {
            let p = RingTilt.project(radius: 120, degrees: middle(item), z: evenHeights[index], tilt: 1)
            #expect(evenTilted.hit(p) == .item(index))
        }

        // 2. Variable-height sample library: lifted picked segment wins, and exposed segments & arcs hit cleanly.
        let (items, arcs) = RingGeometry.layout(amounts: Self.amounts, categories: Self.clusters)
        let heights = RingTilt.heights(Self.amounts)
        let tilted = RingHitModel(items: items, arcs: arcs, tilt: 1, heights: heights)
        #expect(tilted.hit(RingTilt.centre(1)) == nil)
        // Biggest front-left segment (index 12) hits its own top face.
        let bigPoint = RingTilt.project(radius: 120, degrees: middle(items[12]), z: heights[12], tilt: 1)
        #expect(tilted.hit(bigPoint) == .item(12))

        // Tapping the lifted top of a picked segment hits that picked segment even when neighbours are taller.
        let picked = 9
        let liftedModel = RingHitModel(items: items, arcs: arcs, grown: picked, tilt: 1, heights: heights)
        let liftedPoint = RingTilt.project(radius: 125, degrees: middle(items[picked]), z: RingTilt.pickedLift + heights[picked], tilt: 1)
        #expect(liftedModel.hit(liftedPoint) == .item(picked))

        // Tapping an inner arc on the isometric floor hits that category.
        let arcPoint = RingTilt.project(radius: 90, degrees: middle(arcs[0]), z: RingTilt.categoryHeight, tilt: 1)
        #expect(tilted.hit(arcPoint) == .category(arcs[0].category))
    }

    @Test("The foremost wall or end cap wins even when there is another roof behind it")
    func tiltedOcclusion() {
        let amounts = Array(repeating: 10.0, count: 6)
        let (items, arcs) = RingGeometry.layout(amounts: amounts, categories: Array(amounts.indices))
        let heights = RingTilt.heights(amounts)
        let ring = RingHitModel(items: items, arcs: arcs, tilt: 1, heights: heights)
        // The visible part of item 2 here falls between the old quarter-height samples.
        #expect(ring.hit(CGPoint(x: 311, y: 206)) == .item(2))
        #expect(ring.hit(CGPoint(x: 91, y: 206)) == .item(3))

        let raised = RingHitModel(items: items, arcs: arcs, grown: 1, tilt: 1, heights: heights)
        let cap = RingTilt.project(radius: 120, degrees: items[1].end, z: 38, tilt: 1)
        #expect(ring.hit(cap) == .item(2))
        #expect(raised.hit(cap) == .item(1))
    }

    @Test("The amount dismisses a lifted front segment while the exposed wall stays tappable")
    func tiltedReadout() {
        let (items, arcs) = RingGeometry.layout(amounts: Self.amounts, categories: Self.clusters)
        let ring = RingHitModel(items: items, arcs: arcs, grown: 12, tilt: 1, heights: RingTilt.heights(Self.amounts))
        #expect(ring.hit(CGPoint(x: 201, y: 202)) == nil)
        #expect(ring.hit(RingTilt.centre(1)) == nil)
        #expect(ring.hit(CGPoint(x: 201, y: 240)) == .item(12))
    }

    @Test("A post-add highlight can be tapped on the raised roof and the expanded flat edge")
    func addedSegments() {
        let amounts = Array(repeating: 10.0, count: 6)
        let (items, arcs) = RingGeometry.layout(amounts: amounts, categories: Array(amounts.indices))
        let heights = RingTilt.heights(amounts)
        let idle = RingHitModel(items: items, arcs: arcs, tilt: 1, heights: heights)
        let single = RingHitModel(items: items, arcs: arcs, grown: 0, tilt: 1, heights: heights)
        let batch = RingHitModel(items: items, arcs: arcs, tilt: 1, heights: heights, highlighted: [0, 5])
        let flat = RingHitModel(items: items, arcs: arcs, highlighted: [0, 5])
        let top = RingTilt.project(radius: 120, degrees: 30, z: 66, tilt: 1)
        #expect(idle.hit(top) == nil)
        #expect(single.hit(top) == .item(0))
        for index in [0, 5] {
            let angle = middle(items[index])
            let roof = RingTilt.project(radius: 126, degrees: angle, z: 57.6, tilt: 1)
            #expect(idle.hit(roof) == nil)
            #expect(batch.hit(roof) == .item(index))
            #expect(flat.hit(point(angle, 145)) == .item(index))
        }
        #expect(flat.hit(point(90, 145)) == nil)
    }

    @Test("Tilt can only claim a touch after it leaves the tap tolerance", arguments: [15, 20, 21])
    func tapDrift(distance: Int) {
        let start = CGPoint(x: 80, y: 186)
        let end = CGPoint(x: 80, y: 186 + distance)
        let now = Date()
        var touch = ChartTouch()
        touch.moved(from: start, to: start, at: now)
        touch.moved(from: start, to: end, at: now.addingTimeInterval(0.1))
        #expect(touch.exceededTapDrift == (distance > 20))
        let tap = touch.lifted(from: start, to: end, at: now.addingTimeInterval(0.2))
        #expect(tap == (distance > 20 ? nil : start))
    }

    /// 1, 2, 6 and 12 categories; even, and with most of them thin.
    static let libraries: [([Double], [Int])] = [
        ([10], [0]),
        ([50, 1], [0, 1]),
        (amounts, clusters),
        ([300, 4, 3, 2, 1, 1], [0, 1, 2, 3, 4, 5]),
        (Array(repeating: 10, count: 12), Array(0..<12)),
        ([400] + Array(repeating: 2, count: 11), Array(0..<12)),
        ([60, 30, 9, 8, 7, 6, 5, 4, 3, 2, 1, 1, 1, 1], [0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 11]),
    ]
}
