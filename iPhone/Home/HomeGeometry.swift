import CoreGraphics
import Foundation

/// The iPhone Home charts' geometry, in the design's own 402 × 354 pt chart space.
///
/// Every number here comes from the approved boards (`PhoneRailLive`, `PhoneRailMonths`,
/// `PhoneRailRing`), so a view can be checked against them point by point. Nothing in
/// this file draws: it is plain maths, unit-tested without a simulator.
enum ChartSpace {
    static let width: CGFloat = 402
    static let height: CGFloat = 354
}

// MARK: - Rail

/// The vertical scrub rail: one tick per subscription, grouped by category, with a
/// fisheye that opens around the thumb.
struct RailGeometry: Equatable {
    /// The top and bottom tick, in chart space: the cube's top and floor.
    static let top: CGFloat = 144
    static let bottom: CGFloat = 332
    /// Where the ticks end, on the right.
    static let x: CGFloat = 384
    /// The thumb ring's centre.
    static let thumbX: CGFloat = 380
    /// The touch strip: 84 pt wide, reaching 24 pt past either end of the rail.
    static let touchWidth: CGFloat = 84
    static let touchOverhang: CGFloat = 24
    /// How far the fisheye follows a thumb past either end (×0.3 of the overshoot).
    static let rubberBand: CGFloat = 0.3
    /// The extra room between two categories, in tick gaps.
    static let clusterGap: CGFloat = 0.9

    /// The category (cluster) of each tick, top to bottom.
    let clusters: [Int]
    /// The ticks' rest positions, top to bottom.
    let rest: [CGFloat]

    init(clusters: [Int]) {
        self.clusters = clusters
        rest = Self.layout(weights: Self.baseGaps(clusters), count: clusters.count)
    }

    var count: Int { clusters.count }

    /// One gap between each pair of neighbours, a little wider between categories.
    private static func baseGaps(_ clusters: [Int]) -> [CGFloat] {
        guard clusters.count > 1 else { return [] }
        return (0..<(clusters.count - 1)).map { 1 + (clusters[$0] != clusters[$0 + 1] ? clusterGap : 0) }
    }

    /// Positions from gap weights, spread over the rail's whole height. A single tick
    /// sits in the middle.
    private static func layout(weights: [CGFloat], count: Int) -> [CGFloat] {
        guard count > 0 else { return [] }
        guard count > 1 else { return [(top + bottom) / 2] }
        let sum = weights.reduce(0, +)
        var ys: [CGFloat] = [top]
        for weight in weights {
            ys.append(ys[ys.count - 1] + (bottom - top) * weight / sum)
        }
        return ys
    }

    /// The tick nearest `y` at rest: the one that locks. Past either end the end tick
    /// stays locked.
    func nearest(to y: CGFloat) -> Int? {
        guard !rest.isEmpty else { return nil }
        var best = 0
        for index in rest.indices where abs(rest[index] - y) < abs(rest[best] - y) {
            best = index
        }
        return best
    }

    /// Whether `y` is past the first or the last tick.
    func isOvershooting(_ y: CGFloat) -> Bool {
        guard let first = rest.first, let last = rest.last else { return false }
        return y < first || y > last
    }

    /// The continuous tick index under the thumb, read from the rest layout. Past
    /// either end it keeps going at 0.3× (the rubber band).
    func continuousIndex(at y: CGFloat) -> CGFloat? {
        guard let first = rest.first, let last = rest.last else { return nil }
        guard count > 1 else { return 0 }
        if y <= first {
            return -(first - y) * Self.rubberBand / (rest[1] - rest[0])
        }
        if y >= last {
            return CGFloat(count - 1) + (y - last) * Self.rubberBand / (rest[count - 1] - rest[count - 2])
        }
        for index in 0..<(count - 1) where y <= rest[index + 1] {
            return CGFloat(index) + (y - rest[index]) / (rest[index + 1] - rest[index])
        }
        return CGFloat(count - 1)
    }

    /// Where the fisheye opens: under the finger while it is down, around the picked
    /// tick once it lifts, and nowhere with nothing picked.
    func fisheyeIndex(finger: CGFloat?, active: Int?) -> CGFloat? {
        if let finger { return continuousIndex(at: finger) }
        return active.map { CGFloat($0) }
    }

    /// The thumb ring's centre: the finger, held to the rail with the rubber band.
    func thumbY(for y: CGFloat) -> CGFloat {
        if y < Self.top { return Self.top - (Self.top - y) * Self.rubberBand }
        if y > Self.bottom { return Self.bottom + (y - Self.bottom) * Self.rubberBand }
        return y
    }

    /// The ticks' positions with the fisheye open around `index`: each gap weighted
    /// `1 + 1.1·exp(−d²/3)` by its distance from the thumb.
    func positions(around index: CGFloat?) -> [CGFloat] {
        guard let index else { return rest }
        let weights = Self.baseGaps(clusters).enumerated().map { gap, base in
            let distance = CGFloat(gap) + 0.5 - index
            return base * (1 + 1.1 * exp(-distance * distance / 3))
        }
        return Self.layout(weights: weights, count: count)
    }

    /// A tick's length: 10 pt at rest, up to 30 pt under the thumb.
    static func length(tick: Int, around index: CGFloat?) -> CGFloat {
        guard let index else { return 10 }
        let distance = CGFloat(tick) - index
        return 10 + 20 * exp(-distance * distance / 2.2)
    }
}

// MARK: - Cube

/// The isometric category stack: one slab per category, the largest at the bottom.
enum CubeGeometry {
    static let centre = CGPoint(x: 201, y: 212)
    /// The footprint's side and the stack's full height.
    static let side: CGFloat = 124
    static let height: CGFloat = 196
    static let minimumSlab: CGFloat = 11
    /// How far the touched slab slides out, along u.
    static let pull: CGFloat = 24
    /// The gap between the pieces of a split slab, along u.
    static let pieceGap: CGFloat = 9
    /// The narrowest a piece gets before the pieces are scaled back to the slab's width.
    static let minimumPiece: CGFloat = 22
    /// The most a split slab may spread, so a crowded category stays on screen.
    static let maximumSpread: CGFloat = 72
    /// The floor grid reaches this far past the footprint, with 6 lines a side.
    static let floorOverhang: CGFloat = 18
    static let floorLines = 6

    /// `iso(u, v, z)`: chart-space point of a footprint position at a height.
    static func iso(_ u: CGFloat, _ v: CGFloat, _ z: CGFloat) -> CGPoint {
        CGPoint(x: centre.x + (u - v) * 0.866, y: centre.y + (u + v) * 0.5 - z)
    }

    /// A move of `distance` along u, in chart space.
    static func alongU(_ distance: CGFloat) -> CGSize {
        CGSize(width: distance * 0.866, height: distance * 0.5)
    }

    /// Each slab's floor and top, bottom to top. Every slab gets the minimum height
    /// and the rest of the stack is shared by amount.
    static func slabs(_ amounts: [Double]) -> [(z0: CGFloat, z1: CGFloat)] {
        let total = amounts.reduce(0, +)
        guard total > 0 else { return [] }
        let minimum = min(minimumSlab, height / CGFloat(max(1, amounts.count)) / 2)
        let shared = max(0, height - CGFloat(amounts.count) * minimum)
        var z0: CGFloat = 0
        return amounts.map { amount in
            let z1 = z0 + minimum + shared * CGFloat(amount / total)
            defer { z0 = z1 }
            return (z0, z1)
        }
    }

    /// The pieces of a split slab along u, as (u0, u1): widths by amount, none narrower
    /// than 22 pt before the whole is scaled back to the slab's side.
    static func pieces(_ amounts: [Double]) -> [(u0: CGFloat, u1: CGFloat)] {
        let total = amounts.reduce(0, +)
        guard total > 0 else { return [] }
        let raw = amounts.map { max(minimumPiece, side * CGFloat($0 / total)) }
        let scale = side / raw.reduce(0, +)
        var u: CGFloat = 0
        return raw.map { width in
            let u0 = u
            u += width * scale
            return (u0, u)
        }
    }

    /// How far piece `index` of `count` moves along u when the slab splits: the pieces
    /// part around the slab's middle, 9 pt apart.
    static func spread(index: Int, count: Int) -> CGFloat {
        guard count > 1 else { return 0 }
        let gap = min(pieceGap, maximumSpread / CGFloat(count - 1))
        return gap * CGFloat(index) - gap * CGFloat(count - 1) / 2
    }

    /// The three visible faces of a box spanning `u0…u1` across the footprint and
    /// `z0…z1` in height: right (the u = u1 plane), left (v = side) and top.
    static func faces(u0: CGFloat, u1: CGFloat, z0: CGFloat, z1: CGFloat) -> (right: [CGPoint], left: [CGPoint], top: [CGPoint]) {
        let a = side
        return (
            right: [iso(u1, 0, z0), iso(u1, a, z0), iso(u1, a, z1), iso(u1, 0, z1)],
            left: [iso(u0, a, z0), iso(u1, a, z0), iso(u1, a, z1), iso(u0, a, z1)],
            top: [iso(u0, 0, z1), iso(u1, 0, z1), iso(u1, a, z1), iso(u0, a, z1)]
        )
    }

    /// The floor grid's lines and its dashed outline.
    static var floorGrid: (lines: [(CGPoint, CGPoint)], outline: [CGPoint]) {
        let low = -floorOverhang, high = side + floorOverhang
        let step = (high - low) / CGFloat(floorLines)
        var lines: [(CGPoint, CGPoint)] = []
        for index in 0...floorLines {
            let t = low + step * CGFloat(index)
            lines.append((iso(t, low, 0), iso(t, high, 0)))
            lines.append((iso(low, t, 0), iso(high, t, 0)))
        }
        let outline = [iso(low, low, 0), iso(high, low, 0), iso(high, high, 0), iso(low, high, 0)]
        return (lines, outline)
    }
}

// MARK: - Ring

/// The subscriptions sunburst: clockwise from twelve o'clock in rail order.
enum RingGeometry {
    static let centre = CGPoint(x: 201, y: 186)
    static let inner: CGFloat = 104
    static let outer: CGFloat = 138
    static let pickedOuter: CGFloat = 148
    static let categoryInner: CGFloat = 90
    static let categoryOuter: CGFloat = 96
    /// The narrowest a segment is drawn, gap included.
    static let minimumSweep = 3.2
    /// The gaps between segments and between categories, in degrees.
    static let gap = 1.4
    static let categoryGap = 2.3

    /// Each item's sweep in degrees: its share of 360°, never below 3.2°, scaled back
    /// so the ring closes.
    static func sweeps(_ amounts: [Double]) -> [Double] {
        let total = amounts.reduce(0, +)
        guard total > 0 else { return amounts.map { _ in 0 } }
        let raw = amounts.map { max(minimumSweep, 360 * $0 / total) }
        let scale = 360 / raw.reduce(0, +)
        return raw.map { $0 * scale }
    }

    /// Start and end angles (degrees clockwise from twelve) for consecutive sweeps,
    /// each trimmed by half a gap at both ends.
    static func arcs(_ sweeps: [Double], gap: Double) -> [(start: Double, end: Double)] {
        var cursor = 0.0
        return sweeps.map { sweep in
            defer { cursor += sweep }
            let trim = min(gap, sweep / 3) / 2
            return (cursor + trim, cursor + sweep - trim)
        }
    }
}

// MARK: - Months

/// Twelve columns along the year, sized by what each month charges.
enum MonthsGeometry {
    static let left: CGFloat = 50
    static let right: CGFloat = 386
    static let baseline: CGFloat = 312
    /// The tallest a column may grow: 250 pt for 360 € in the board.
    static let plotHeight: CGFloat = 250
    static let columns = 12
    static var pitch: CGFloat { (right - left) / CGFloat(columns) }
    static var columnWidth: CGFloat { pitch - 10 }

    /// Column `index`'s left edge and centre.
    static func columnX(_ index: Int) -> CGFloat { left + CGFloat(index) * pitch + 5 }
    static func columnCentre(_ index: Int) -> CGFloat { left + (CGFloat(index) + 0.5) * pitch }

    /// The column under `x`, held to the year.
    static func column(at x: CGFloat) -> Int {
        let index = Int(((x - left) / pitch).rounded(.down))
        return min(columns - 1, max(0, index))
    }

    /// The column a tap at (`x`, `y`) lands on: within the year's columns, from 20 pt
    /// above the column's top (and never less than 44 pt tall) down to its letter.
    /// `tops` holds each column's top, `nil` where none is drawn. Anything else is
    /// empty chart space.
    static func columnHit(x: CGFloat, y: CGFloat, tops: [CGFloat?]) -> Int? {
        guard x >= left, x <= right else { return nil }
        let index = column(at: x)
        guard tops.indices.contains(index), let top = tops[index] else { return nil }
        let upper = min(top - 20, baseline - 44)
        return y >= upper && y <= baseline + 26 ? index : nil
    }

    /// The axis: three guide values and the amount the plot's full height stands for.
    /// Guides step by the 1, 2 or 5 × a power of ten nearest a third of the tallest
    /// column, and the plot reaches 3.6 steps (or the tallest column, if higher): the
    /// board's 100/200/300 over 360 € is the case it was drawn for.
    static func scale(maximum: Double) -> (top: Double, guides: [Double]) {
        guard maximum > 0 else { return (360, [100, 200, 300]) }
        let rough = maximum / 3.4
        let magnitude = pow(10, floor(log10(rough)))
        let step = [1.0, 2.0, 5.0, 10.0].map { $0 * magnitude }.min { abs($0 - rough) < abs($1 - rough) } ?? magnitude
        return (max(step * 3.6, maximum), [step, step * 2, step * 3])
    }

    /// The y of `value` on an axis topping out at `top`.
    static func y(_ value: Double, top: Double) -> CGFloat {
        guard top > 0 else { return baseline }
        return baseline - plotHeight * CGFloat(value / top)
    }
}
