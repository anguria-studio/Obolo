import CoreGraphics
import Foundation

/// What a tap on the subscriptions ring picks.
enum RingHit: Equatable {
    /// A segment, in rail order.
    case item(Int)
    /// A category's inner arc.
    case category(Int)
}

/// The ring for hit testing: the segments from the arcs' edge outwards, and inside them the
/// arcs, which are too thin to touch as drawn. One function answers for both.
struct RingHitModel: Equatable {
    /// The arcs' touch, from inside to where the segments' begins.
    static let arcInner: CGFloat = 76
    static let arcOuter: CGFloat = 100
    /// The least an arc offers the finger, in degrees, when its neighbours have it to give.
    static let wantedArc: CGFloat = 16
    static let ownMiddle: CGFloat = 4

    /// An arc's share of the circle for the finger, clockwise from twelve; `start` can be
    /// below 0, and `end` past 360.
    struct Share: Equatable {
        let category: Int
        let start: Double
        let end: Double
    }

    let items: [RingGeometry.Run]
    let shares: [Share]
    /// The segment that has grown, if one has.
    let grown: Int?
    /// Current 3D tilt (`0` flat Blueprint → `1` Isometric).
    let tilt: Double
    /// Extruded height of each item at `tilt = 1` (parallel to `items`).
    let heights: [CGFloat]
    /// Picked category arc, if one is lifted in 3D.
    let category: Int?

    init(
        items: [RingGeometry.Run],
        arcs: [RingGeometry.Run],
        grown: Int? = nil,
        tilt: Double = 0,
        heights: [CGFloat] = [],
        category: Int? = nil
    ) {
        self.items = items
        self.grown = grown
        self.tilt = tilt
        self.heights = heights
        self.category = category
        shares = Self.shares(arcs)
    }

    func hit(_ point: CGPoint) -> RingHit? {
        if tilt <= 0.001 {
            return hitFlat(point)
        }
        return hitTilted(point)
    }

    private func hitFlat(_ point: CGPoint) -> RingHit? {
        let dx = point.x - RingGeometry.centre.x, dy = point.y - RingGeometry.centre.y
        let radius = hypot(dx, dy)
        var degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        guard radius >= Self.arcInner else { return nil }
        if radius < Self.arcOuter {
            return arcHit(degrees: degrees)
        }
        return itemHit(radius: radius, degrees: degrees)
    }

    private func hitTilted(_ point: CGPoint) -> RingHit? {
        let catLift: CGFloat = category != nil ? RingTilt.categoryLift : 0
        // Build angular intervals matching itemHit (gaps split half to each neighbour).
        var ranges: [(start: Double, end: Double)] = []
        var cursor = 0.0
        for run in items {
            ranges.append((cursor, cursor + run.sweep))
            cursor += run.sweep
        }

        // Order front-to-back (exact reverse of painter's order): lifted slices first, then closest depth.
        let ordered: [(index: Int, lift: CGFloat, height: CGFloat, depth: Double)] = items.indices.map { index in
            let item = items[index]
            let h = heights.indices.contains(index) ? heights[index] : RingTilt.minimumHeight
            let lift: CGFloat = if index == grown {
                RingTilt.pickedLift
            } else if let category, category == item.category {
                catLift
            } else {
                0
            }
            let mid = (item.start + item.end) / 2
            let depth = sin((mid - 90) * .pi / 180)
            return (index, lift, h, depth)
        }.sorted { a, b in
            let aLifted = a.lift > 0.5, bLifted = b.lift > 0.5
            if aLifted != bLifted { return aLifted }
            return a.depth > b.depth
        }

        func matchesItem(_ index: Int, atZ z: CGFloat) -> Bool {
            guard items[index].sweep > 0 else { return false }
            let polar = RingTilt.unproject(point, atZ: z, tilt: tilt)
            let maxR = index == grown ? RingGeometry.pickedOuter : RingGeometry.outer
            guard polar.radius >= RingGeometry.inner, polar.radius <= maxR else { return false }
            let range = ranges[index]
            return polar.degrees >= range.start && (polar.degrees < range.end || index == items.count - 1)
        }

        // 1. Check each prism's top face first (front-to-back).
        for entry in ordered where matchesItem(entry.index, atZ: entry.lift + entry.height) {
            return .item(entry.index)
        }
        // 2. Check each prism's extruded walls (front-to-back, top down to base).
        for entry in ordered {
            for fraction in [0.75, 0.5, 0.25, 0.0] as [CGFloat] {
                if matchesItem(entry.index, atZ: entry.lift + entry.height * fraction) {
                    return .item(entry.index)
                }
            }
        }
        // 3. Check inner category arcs on the floor collar.
        for z in [RingTilt.categoryHeight, RingTilt.categoryHeight * 0.5, 0] as [CGFloat] {
            let arcPolar = RingTilt.unproject(point, atZ: z, tilt: tilt)
            if arcPolar.radius >= Self.arcInner, arcPolar.radius < Self.arcOuter {
                return arcHit(degrees: arcPolar.degrees)
            }
        }
        return nil
    }

    private func arcHit(degrees: Double) -> RingHit? {
        shares.first { share in
            [degrees - 360, degrees, degrees + 360].contains { share.start <= $0 && $0 < share.end }
        }.map { .category($0.category) }
    }

    private func itemHit(radius: CGFloat, degrees: Double) -> RingHit? {
        // The gaps go half to either neighbour.
        var cursor = 0.0
        for (index, run) in items.enumerated() {
            defer { cursor += run.sweep }
            guard run.sweep > 0, degrees >= cursor, degrees < cursor + run.sweep || index == items.count - 1 else { continue }
            return radius <= (index == grown ? RingGeometry.pickedOuter : RingGeometry.outer) ? .item(index) : nil
        }
        return nil
    }

    /// The arcs' own boundaries, with thin arcs given more. The circle is cut open in the
    /// middle of the widest arc, which no boundary comes near, and shared out as a line.
    private static func shares(_ arcs: [RingGeometry.Run]) -> [Share] {
        guard let widest = arcs.indices.max(by: { arcs[$0].sweep < arcs[$1].sweep }) else { return [] }
        guard arcs.count > 1 else { return [Share(category: arcs[0].category, start: 0, end: 360)] }
        // From the cut: half the widest, the others in order, its other half.
        let order = (1..<arcs.count).map { arcs[(widest + $0) % arcs.count] }
        let half = CGFloat(arcs[widest].sweep / 2)
        var line: [(CGFloat, CGFloat)] = [], cursor: CGFloat = 0
        for length in [half] + order.map({ CGFloat($0.sweep) }) + [half] {
            line.append((cursor, cursor + length))
            cursor += length
        }
        let shared = BandShare.share(line, wanted: wantedArc, ownMiddle: ownMiddle) { $0 > 0 && $0 < line.count - 1 }
        let cut = arcs[..<widest].reduce(0) { $0 + $1.sweep } + arcs[widest].sweep / 2
        func angle(_ place: CGFloat) -> Double { cut + Double(place) }
        let others = order.indices.map { Share(category: order[$0].category, start: angle(shared[$0 + 1].0), end: angle(shared[$0 + 1].1)) }
        let whole = Share(
            category: arcs[widest].category,
            start: angle(shared[shared.count - 1].0), end: angle(shared[0].1) + 360
        )
        // Back around by whole turns, so that the widest one starts where it did.
        return (others + [whole]).map { share in
            let turn = (share.start / 360).rounded(.down) * 360
            return Share(category: share.category, start: share.start - turn, end: share.end - turn)
        }
    }
}
