import CoreGraphics
import Foundation

/// The iPhone Home charts' geometry, in the design's own 402 × 354 pt chart space
/// (Months: 402 × 380, for its row of year buttons).
///
/// Every number here comes from the approved boards (`PhoneRailLive`, `PhoneRailMonths`,
/// `PhoneRailRing`), so a view can be checked against them point by point. Nothing in
/// this file draws: it is plain maths, unit-tested without a simulator.
enum ChartSpace {
    static let width: CGFloat = 402
    static let height: CGFloat = 354
    /// Months is 26 pt taller: its year buttons sit under the month letters.
    static let monthsHeight: CGFloat = 380
    /// The chart area is as tall on every chart, so nothing under it moves between them.
    static let tallest: CGFloat = monthsHeight

    /// How much a chart `height` tall is scaled to fit `size`.
    static func scale(in size: CGSize, height: CGFloat = ChartSpace.height) -> CGFloat {
        min(size.width / width, size.height / height)
    }

    /// The chart-space point under `point`, for a chart `height` tall fitted and centred in `frame`.
    static func point(at point: CGPoint, in frame: CGRect, height: CGFloat = ChartSpace.height) -> CGPoint {
        let scale = max(0.01, scale(in: frame.size, height: height))
        return CGPoint(
            x: (point.x - frame.midX) / scale + width / 2,
            y: (point.y - frame.midY) / scale + height / 2
        )
    }
}

// MARK: - Rail

/// The vertical scrub rail: one tick per subscription, grouped by category, with a
/// fisheye that opens around the thumb.
struct RailGeometry: Equatable {
    /// The top and bottom tick, in chart space: centred on the ring's centre (y 186).
    static let top: CGFloat = 92
    static let bottom: CGFloat = 280
    /// Where the ticks end, on the right.
    static let x: CGFloat = 384
    /// A tick of the category picked by its arc on the ring.
    static let categoryLength: CGFloat = 18
    /// How far the touch strip reaches past either end of the rail.
    static let touchOverhang: CGFloat = 24
    /// Where a rail's touch strip starts: just past the ring's edge, a grown segment and
    /// its outline included, so the whole ring can be tapped. It clears the cube's open
    /// pieces as well, so both charts use it.
    static var touchX: CGFloat { RingGeometry.centre.x + RingGeometry.pickedOuter + 1 }
    /// The rail's touch strip beside the ring, in chart space: what the rail owns, and
    /// swipes between charts leave alone.
    static var ringStrip: CGRect {
        CGRect(x: touchX, y: top - touchOverhang, width: ChartSpace.width - touchX, height: bottom - top + 2 * touchOverhang)
    }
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
    /// The most a split slab may spread, so that its pieces stay clear of the ruler's
    /// touch strip.
    static let maximumSpread: CGFloat = 36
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
    /// part around the slab's middle, 9 pt apart at most.
    static func spread(index: Int, count: Int) -> CGFloat {
        guard count > 1 else { return 0 }
        let gap = min(pieceGap, maximumSpread / CGFloat(count - 1))
        return gap * CGFloat(index) - gap * CGFloat(count - 1) / 2
    }

    /// Where a slab is at an openness of 0…1, as fractions: how far it has slid `out`,
    /// how far its pieces have `split`, and how much they look like `parts` rather than
    /// one slab. It slides first and splits after; on the way back the gaps shut first,
    /// then it slides home, and it looks like one slab only once it is there.
    static func slabPose(_ openness: Double) -> (out: Double, split: Double, parts: Double) {
        func ease(_ from: Double, _ to: Double) -> Double {
            let x = min(1, max(0, (openness - from) / (to - from)))
            return x * x * (3 - 2 * x)
        }
        return (ease(0, 0.6), ease(0.35, 1), ease(0, 0.5))
    }

    typealias Opacities = (right: Double, left: Double, top: Double)
    /// A slab's faces, closed.
    static let wholeOpacity: Opacities = (0.38, 0.2, 0.3)
    /// The light theme's closed slab: lighter washes over a white backing, so the stack
    /// reads as frosted vellum rather than grey.
    static let lightWholeOpacity: Opacities = (0.34, 0.24, 0.16)
    /// The light theme's slab edges; the dark theme's are solid.
    static let lightEdgeOpacity = 0.8
    /// The light theme's white (`bg200`) under a backed slab's colour.
    static let backingOpacity = 0.78

    static func wholeOpacity(isLight: Bool) -> Opacities { isLight ? lightWholeOpacity : wholeOpacity }
    static func edgeOpacity(isLight: Bool) -> Double { isLight ? lightEdgeOpacity : 1 }

    /// Whether slab `index` (from the bottom) of `count` shows its roof in the light
    /// theme, with slab `lifted` slid out of the stack (`nil` with none). A roof shows
    /// only where nothing sits on it: the top slab's always, one whose slab above has not
    /// yet landed during the launch build (`aboveLanded` false), and with a slab out, its
    /// own and the one just below it, which it uncovers. Covered roofs would only stack
    /// translucent greys; their front edges come from the side faces.
    static func showsRoof(_ index: Int, count: Int, lifted: Int?, aboveLanded: Bool = true) -> Bool {
        guard (0..<count).contains(index) else { return false }
        if index == count - 1 || !aboveLanded { return true }
        guard let lifted, (0..<count).contains(lifted) else { return false }
        return index == lifted || index == lifted - 1
    }

    /// Whether slab `index` gets the light theme's white backing: every slab but the
    /// bottom one, through which the floor grid still shows.
    static func isBacked(_ index: Int) -> Bool { index > 0 }
    /// An open slab's pieces, picked as a whole.
    static let openOpacity: Opacities = (0.52, 0.34, 0.44)
    /// With one piece lit: that piece, and the others.
    static let litOpacity: Opacities = (0.85, 0.62, 0.72)
    static let dimOpacity: Opacities = (0.3, 0.16, 0.24)

    /// The opacity piece `index` of an open slab is given, with piece `lit` lit, if any.
    static func pieceOpacity(index: Int, lit: Int?) -> Opacities {
        lit.map { $0 == index ? litOpacity : dimOpacity } ?? openOpacity
    }

    /// A piece's faces on their way from the whole slab's (at `parts` 0) to its own.
    static func pieceOpacity(_ own: Opacities, parts: Double, whole: Opacities = wholeOpacity) -> Opacities {
        func mix(_ whole: Double, _ own: Double) -> Double { whole + (own - whole) * parts }
        return (mix(whole.right, own.right), mix(whole.left, own.left), mix(whole.top, own.top))
    }

    /// A piece's edges: the ones it shares with the whole slab's outline (`outer`), and
    /// the ones only its neighbours would touch (`inner`).
    ///
    /// With `roof` false, the roof's two back edges are left out: `roofEdges` has them.
    static func pieceEdges(
        u0: CGFloat, u1: CGFloat, z0: CGFloat, z1: CGFloat, isFirst: Bool, isLast: Bool, roof: Bool = true
    ) -> (outer: [(CGPoint, CGPoint)], inner: [(CGPoint, CGPoint)]) {
        let a = side
        let back = roofEdges(u0: u0, u1: u1, z1: z1, isFirst: isFirst)
        let start = [(iso(u0, a, z0), iso(u0, a, z1))] + (roof ? [(iso(u0, 0, z1), iso(u0, a, z1))] : [])
        let end = [
            (iso(u1, a, z0), iso(u1, a, z1)), (iso(u1, 0, z1), iso(u1, a, z1)),
            (iso(u1, 0, z0), iso(u1, a, z0)), (iso(u1, 0, z0), iso(u1, 0, z1)),
        ]
        var outer = [(iso(u0, a, z0), iso(u1, a, z0)), (iso(u0, a, z1), iso(u1, a, z1))] + (roof ? [back.outer[0]] : [])
        var inner: [(CGPoint, CGPoint)] = []
        if isFirst { outer += start } else { inner += start }
        if isLast { outer += end } else { inner += end }
        return (outer, inner)
    }

    /// A piece's roof's back edges, which only the roof draws: along v = 0, always on the
    /// slab's outline, and along u = u0, on it for the first piece only.
    static func roofEdges(
        u0: CGFloat, u1: CGFloat, z1: CGFloat, isFirst: Bool
    ) -> (outer: [(CGPoint, CGPoint)], inner: [(CGPoint, CGPoint)]) {
        let backRight = (iso(u0, 0, z1), iso(u1, 0, z1))
        let backLeft = (iso(u0, 0, z1), iso(u0, side, z1))
        return isFirst ? ([backRight, backLeft], []) : ([backRight], [backLeft])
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

// MARK: - Ruler

/// Category's ruler: coloured ticks level with the cube's slabs at its right corner. The
/// finger on it picks the category level with it.
struct RulerGeometry: Equatable {
    struct Tick: Equatable {
        /// The slab, counted from the bottom, and the tick's place among that slab's own.
        let slab: Int
        let place: Int
        /// How many ticks the slab has.
        let count: Int
        let y: CGFloat
    }

    /// Where the ticks end, and the slabs' floor at the cube's right corner.
    static let x: CGFloat = 384
    static let floor: CGFloat = 274
    static var top: CGFloat { floor - CubeGeometry.height }
    /// What the ruler owns: what its gesture takes, and swipes between charts leave alone.
    static var strip: CGRect {
        CGRect(
            x: RailGeometry.touchX,
            y: top - RailGeometry.touchOverhang,
            width: ChartSpace.width - RailGeometry.touchX,
            height: CubeGeometry.height + 2 * RailGeometry.touchOverhang
        )
    }
    /// A tick's length and thickness at rest, and its opacity.
    static let length: CGFloat = 12
    static let thickness: CGFloat = 1.5
    static let opacity = 0.8
    /// The picked category's thickness, and the others' opacity beside it.
    static let pickedThickness: CGFloat = 2
    static let dimOpacity = 0.45

    /// Every slab's ticks, from the bottom slab up, each slab's from its floor up.
    let ticks: [Tick]
    /// What the finger picks at each height: the cube's own bands.
    private let bands: [ClosedRange<CGFloat>]

    init(slabs: [(z0: CGFloat, z1: CGFloat)], bands: [(z0: CGFloat, z1: CGFloat)]) {
        ticks = slabs.enumerated().flatMap { index, slab in
            let height = slab.z1 - slab.z0
            let count = max(2, Int((height / 4).rounded()))
            return (0..<count).map { place in
                Tick(slab: index, place: place, count: count, y: Self.floor - slab.z0 - height * (CGFloat(place) + 0.5) / CGFloat(count))
            }
        }
        self.bands = bands.map { $0.z0...max($0.z0, $0.z1) }
    }

    /// The category level with `y`; past either end, the end one.
    func slab(at y: CGFloat) -> Int? {
        guard let first = bands.first, let last = bands.last else { return nil }
        let z = min(last.upperBound, max(first.lowerBound, Self.floor - y))
        return bands.lastIndex { $0.lowerBound <= z }
    }

    /// How far `y` is past either end; 0 on the ruler.
    static func overshoot(_ y: CGFloat) -> CGFloat {
        y < top ? y - top : y > floor ? y - floor : 0
    }

    /// The length of a tick of the picked category: longest at `peak`, a place among its
    /// ticks.
    static func pickedLength(_ tick: Tick, peak: CGFloat) -> CGFloat {
        let distance = abs(CGFloat(tick.place) - peak)
        return tick.count < 8 ? max(16, 30 - 7 * distance) : 22 + 8 * exp(-distance * distance / 10)
    }

    /// Where the picked category's ticks are longest: the one nearest the finger, held to
    /// its own ticks and leaning past an end as the rubber band does; with no finger, the
    /// middle.
    func peak(slab: Int, finger: CGFloat?) -> CGFloat {
        let own = ticks.filter { $0.slab == slab }
        guard let finger, let nearest = own.min(by: { abs($0.y - finger) < abs($1.y - finger) }) else {
            return CGFloat(max(0, own.count - 1)) / 2
        }
        let spacing = own.count > 1 ? own[0].y - own[1].y : 0
        guard spacing > 0 else { return CGFloat(nearest.place) }
        // Places count upwards.
        return CGFloat(nearest.place) - Self.overshoot(finger) * RailGeometry.rubberBand / spacing
    }

    /// The heights at which the finger goes from one category to the next.
    var crossings: [CGFloat] { bands.dropFirst().map { Self.floor - $0.lowerBound } }
}

/// The light ticks a finger feels along the ruler, between the stronger ones where it
/// goes into another category: one at each line of a grid that does not move, so a place
/// feels the same from above and from below.
struct RulerBeats: Equatable {
    /// The grid: how far apart the ticks are. About every second tick of the ruler.
    static let step: CGFloat = 8
    /// A line this near a crossing gives way to it.
    static let quiet: CGFloat = 4
    /// The least time between two light ticks.
    static let least: TimeInterval = 1.0 / 30
    /// How far the finger must leave a line before that line can tick again, so that one
    /// resting on it is still.
    static let leave: CGFloat = 2

    /// The lines that tick, top to bottom.
    let lines: [CGFloat]
    private var last: CGFloat?
    private var lastTime: TimeInterval?
    private var spent: CGFloat?

    init(crossings: [CGFloat]) {
        lines = stride(from: RulerGeometry.top + Self.step, to: RulerGeometry.floor, by: Self.step)
            .filter { line in !crossings.contains { abs($0 - line) <= Self.quiet } }
    }

    /// The finger is at `y`: whether it feels a light tick. `crossed` is a category's own
    /// impact at the same moment, which is felt instead.
    mutating func moved(to y: CGFloat, at time: TimeInterval, crossed: Bool) -> Bool {
        // Past either end there is nothing more to feel.
        let y = min(RulerGeometry.floor, max(RulerGeometry.top, y))
        defer {
            last = y
            if let line = spent, abs(y - line) >= Self.leave { spent = nil }
        }
        guard let last, last != y else { return false }
        let passed = lines.last { (last < $0 && $0 <= y) || (y <= $0 && $0 < last) }
        guard let passed, passed != spent, !crossed else { return false }
        if let lastTime, time - lastTime < Self.least { return false }
        lastTime = time
        spent = passed
        return true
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
    /// How far a picked category's arc thickens, both ways.
    static let arcSwell: CGFloat = 2.5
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

    /// A run of the ring: a subscription's segment, or a category's arc.
    struct Run: Equatable {
        let category: Int
        /// The degrees it takes up, its half of the gaps included.
        let sweep: Double
        /// Where it is drawn, clockwise from twelve.
        let start: Double
        let end: Double
    }

    /// The segments, and the arcs of the categories they run through, for the amounts in
    /// rail order and the category each belongs to.
    static func layout(amounts: [Double], categories: [Int]) -> (items: [Run], arcs: [Run]) {
        let sweeps = sweeps(amounts)
        var groups: [(category: Int, sweep: Double)] = []
        for (sweep, category) in zip(sweeps, categories) {
            if groups.last?.category == category { groups[groups.count - 1].sweep += sweep } else { groups.append((category, sweep)) }
        }
        func runs(_ parts: [(category: Int, sweep: Double)], gap: Double) -> [Run] {
            zip(parts, arcs(parts.map(\.sweep), gap: gap)).map { Run(category: $0.category, sweep: $0.sweep, start: $1.start, end: $1.end) }
        }
        return (runs(Array(zip(categories, sweeps)).map { ($0, $1) }, gap: gap), runs(groups, gap: categoryGap))
    }
}

/// Continuous projection between the flat 2D Blueprint Ring (`tilt = 0`) and the
/// 3D Isometric Ring (`tilt = 1`, matching `CubeGeometry`'s 30° isometric pitch).
enum RingTilt {
    /// Isometric vertical foreshortening: `0.5 / 0.8660254` (exact match to `CubeGeometry.iso`).
    static let isometricYScale: CGFloat = 0.5 / 0.866_025_4
    /// Camera pitch angle at `tilt = 1` (~54.7356°).
    static let maxPitch: Double = acos(Double(isometricYScale))
    /// Vertical drag distance (in chart-space points) for a full 0 → 1 tilt.
    static let dragDistance: CGFloat = 110
    /// Overscroll rubber-band factor past 0 or 1 while dragging.
    static let rubberBand: Double = 0.15
    /// Minimum and maximum extruded heights (at `tilt = 1`) for subscription prisms.
    static let minimumHeight: CGFloat = 16
    static let maximumHeight: CGFloat = 42
    static let categoryHeight: CGFloat = 6
    /// Vertical lift (at `tilt = 1`) for a picked subscription or category.
    static let pickedLift: CGFloat = 24
    static let categoryLift: CGFloat = 12
    /// Half-side of the isometric floor diamond (in floor units); fits inside `x: 59…343`,
    /// staying clear of the rail's touch strip (`x >= 350`).
    static let floorHalf: CGFloat = 82
    static let floorLines = 6
    /// Outer radius of the 2D polar drafting perimeter (`201 + 148 = 349 < 350`).
    static let blueprintOuterRadius: CGFloat = 148

    /// Clamps a raw tilt (including drag rubber-band) to `0…1`.
    static func clamped(_ tilt: Double) -> Double {
        min(1, max(0, tilt))
    }

    /// Maps an active vertical drag (`dy`, positive downwards) from `start` into a tilt value
    /// with gentle rubber-banding past `0` and `1`.
    static func dragged(from start: Double, dy: CGFloat) -> Double {
        let raw = start + Double(dy / dragDistance)
        if raw < 0 { return raw * rubberBand }
        if raw > 1 { return 1 + (raw - 1) * rubberBand }
        return raw
    }

    /// Snaps a tilt gesture on release to `0` (flat) or `1` (isometric), using velocity prediction.
    static func snapped(from start: Double, dy: CGFloat, predictedDy: CGFloat) -> Double {
        let current = start + Double(dy / dragDistance)
        let predicted = start + Double(predictedDy / dragDistance)
        let target = current * 0.4 + predicted * 0.6
        return target >= 0.45 ? 1 : 0
    }

    /// Vertical foreshortening factor (`1.0` flat → `0.57735` isometric).
    static func yScale(_ tilt: Double) -> CGFloat {
        let angle = max(0, min(1.08, tilt)) * maxPitch
        return CGFloat(cos(angle))
    }

    /// Extrusion factor (`0.0` flat → `1.0` isometric); never negative during overscroll.
    static func zScale(_ tilt: Double) -> CGFloat {
        let angle = max(0, min(1.08, tilt)) * maxPitch
        return CGFloat(sin(angle) / sin(maxPitch))
    }

    /// Radius scale: `1.0` flat (preserving exact `RingGeometry` radii) → `0.95` isometric.
    static func radiusScale(_ tilt: Double) -> CGFloat {
        1 - 0.05 * CGFloat(clamped(tilt))
    }

    /// Centre shifts gently down as the prisms extrude upward, keeping the ring visually centred.
    static func centre(_ tilt: Double) -> CGPoint {
        CGPoint(x: RingGeometry.centre.x, y: RingGeometry.centre.y + 18 * CGFloat(clamped(tilt)))
    }

    /// Extruded height (at `tilt = 1`) for each subscription amount, stepped by `sqrt(amount / max)`.
    static func heights(_ amounts: [Double]) -> [CGFloat] {
        let maximum = amounts.max() ?? 0
        guard maximum > 0 else { return amounts.map { _ in minimumHeight } }
        let span = maximumHeight - minimumHeight
        return amounts.map { amount in
            let ratio = max(0, min(1, amount / maximum))
            return minimumHeight + span * CGFloat(ratio.squareRoot())
        }
    }

    /// Projects a cylindrical point `(radius, degrees clockwise from 12, z)` into chart space.
    static func project(radius: CGFloat, degrees: Double, z: CGFloat, tilt: Double) -> CGPoint {
        let rad = (degrees - 90) * .pi / 180
        let c = centre(tilt)
        let r = radius * radiusScale(tilt)
        return CGPoint(
            x: c.x + CGFloat(cos(rad)) * r,
            y: c.y + CGFloat(sin(rad)) * r * yScale(tilt) - z * zScale(tilt)
        )
    }

    /// Projects a diamond floor-grid coordinate `(u, v)` into chart space at the current `tilt`.
    static func projectFloor(_ u: CGFloat, _ v: CGFloat, tilt: Double) -> CGPoint {
        let c = centre(tilt)
        let x = (u - v) * 0.866_025_4
        let y = (u + v) * 0.866_025_4
        return CGPoint(x: c.x + x, y: c.y + y * yScale(tilt))
    }

    /// Unprojects a chart-space point onto the horizontal plane at elevation `z`, returning
    /// `(radius, degrees clockwise from 12)` in unscaled `RingGeometry` coordinates.
    static func unproject(_ point: CGPoint, atZ z: CGFloat = 0, tilt: Double) -> (radius: CGFloat, degrees: Double) {
        let c = centre(tilt)
        let rScale = max(0.01, radiusScale(tilt))
        let ys = max(0.01, yScale(tilt))
        let dx = (point.x - c.x) / rScale
        let dy = ((point.y + z * zScale(tilt)) - c.y) / (ys * rScale)
        let radius = hypot(dx, dy)
        var degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        return (radius, degrees)
    }

    /// The isometric square floor grid lines and dashed perimeter at `tilt`.
    static func floorGrid(tilt: Double) -> (lines: [(CGPoint, CGPoint)], outline: [CGPoint]) {
        let low = -floorHalf, high = floorHalf
        let step = (high - low) / CGFloat(floorLines)
        var lines: [(CGPoint, CGPoint)] = []
        for index in 0...floorLines {
            let t = low + step * CGFloat(index)
            lines.append((projectFloor(t, low, tilt: tilt), projectFloor(t, high, tilt: tilt)))
            lines.append((projectFloor(low, t, tilt: tilt), projectFloor(high, t, tilt: tilt)))
        }
        let outline = [
            projectFloor(low, low, tilt: tilt),
            projectFloor(high, low, tilt: tilt),
            projectFloor(high, high, tilt: tilt),
            projectFloor(low, high, tilt: tilt),
        ]
        return (lines, outline)
    }

    /// Splits an arc at horizontal silhouette tangents (`90°` and `270°` clockwise from 12)
    /// so back segments render strictly before front segments with no artificial seam.
    struct SubArc: Equatable {
        let start: Double
        let end: Double
        let hasStartCap: Bool
        let hasEndCap: Bool
        /// `-1` at 12 o'clock (furthest back), `+1` at 6 o'clock (closest front).
        let depth: Double
    }

    static func splitArc(start: Double, end: Double) -> [SubArc] {
        guard end > start else { return [] }
        var cuts = [start, end]
        for boundary in [90.0, 270.0] where start < boundary && boundary < end {
            cuts.append(boundary)
        }
        cuts.sort()
        return (0..<(cuts.count - 1)).map { index in
            let s = cuts[index], e = cuts[index + 1]
            let mid = (s + e) / 2
            let depth = sin((mid - 90) * .pi / 180)
            return SubArc(
                start: s,
                end: e,
                hasStartCap: index == 0,
                hasEndCap: index == cuts.count - 2,
                depth: depth
            )
        }
    }
}

extension RingTilt {
    /// The readout moves with the ring. Its amount stays a dismissal target even
    /// when a lifted front wall passes behind the text.
    static func readoutCentre(_ tilt: Double) -> CGPoint {
        let c = centre(tilt)
        return CGPoint(x: c.x, y: c.y + 6 - 8 * CGFloat(clamped(tilt)))
    }

    struct Piece {
        let index: Int
        let sub: SubArc
        let inner: CGFloat
        let outer: CGFloat
        let lift: CGFloat
        let height: CGFloat
        let isLit: Bool

        func prism(tilt: Double) -> Prism {
            Prism(sub: sub, inner: inner, outer: outer, base: lift, top: lift + height, tilt: tilt)
        }
    }

    /// The canvas draws these pieces in order. A tap visits them in reverse,
    /// at their settled positions, including any post-add highlights.
    static func pieces(
        items: [RingGeometry.Run], heights: [CGFloat], selected: Int?, category: Int?,
        highlighted: Set<Int>, is3D: Bool, sweepLimit: Double = 360,
        liftProgress: CGFloat = 1, popIndices: Set<Int> = [], popScale: CGFloat = 1,
        includeGaps: Bool = false
    ) -> [Piece] {
        var result: [Piece] = []
        for (index, item) in items.enumerated() {
            let trim = includeGaps ? (item.sweep - (item.end - item.start)) / 2 : 0
            let start = item.start - trim, end = min(item.end + trim, sweepLimit)
            guard end > start else { continue }

            let added = selected == nil && category == nil && highlighted.contains(index)
            let picked = selected == index
            let inCategory = category == item.category
            let lift = picked ? pickedLift * liftProgress
                : added ? pickedLift * 0.65 : inCategory ? categoryLift * liftProgress : 0
            let growth: CGFloat = picked ? liftProgress : added ? 1 : 0
            let pop = popIndices.contains(index) ? popScale : 1
            let outer = RingGeometry.outer + (RingGeometry.pickedOuter - RingGeometry.outer) * growth
            let parts = is3D ? splitArc(start: start, end: end)
                : [SubArc(start: start, end: end, hasStartCap: true, hasEndCap: true, depth: 0)]
            for sub in parts {
                result.append(Piece(
                    index: index, sub: sub, inner: RingGeometry.inner * pop, outer: outer * pop,
                    lift: lift, height: heights.indices.contains(index) ? heights[index] : minimumHeight,
                    isLit: picked || added || inCategory
                ))
            }
        }
        if is3D {
            result.sort { a, b in
                let aLifted = a.lift > 0.5, bLifted = b.lift > 0.5
                if aLifted != bLifted { return !aLifted }
                return a.sub.depth < b.sub.depth
            }
        }
        return result
    }

    static func arcPoints(radius: CGFloat, sub: SubArc, z: CGFloat, tilt: Double) -> [CGPoint] {
        let count = max(3, Int(((sub.end - sub.start) / 4).rounded(.up)))
        return (0...count).map { step in
            let angle = sub.start + (sub.end - sub.start) * Double(step) / Double(count)
            return project(radius: radius, degrees: angle, z: z, tilt: tilt)
        }
    }

    /// The same projected polygons feed both Canvas and Core Graphics hit testing.
    struct Prism {
        let topOut, topIn, bottomOut, bottomIn: [CGPoint]
        let startCap, endCap: [CGPoint]?

        init(sub: SubArc, inner: CGFloat, outer: CGFloat, base: CGFloat, top: CGFloat, tilt: Double) {
            topOut = arcPoints(radius: outer, sub: sub, z: top, tilt: tilt)
            topIn = arcPoints(radius: inner, sub: sub, z: top, tilt: tilt)
            bottomOut = arcPoints(radius: outer, sub: sub, z: base, tilt: tilt)
            bottomIn = arcPoints(radius: inner, sub: sub, z: base, tilt: tilt)
            let last = topOut.count - 1
            startCap = sub.hasStartCap ? [topIn[0], topOut[0], bottomOut[0], bottomIn[0]] : nil
            endCap = sub.hasEndCap ? [topIn[last], topOut[last], bottomOut[last], bottomIn[last]] : nil
        }

        var roof: [CGPoint] { topOut + topIn.reversed() }
        var outerWall: [CGPoint] { topOut + bottomOut.reversed() }
        var innerWall: [CGPoint] { topIn + bottomIn.reversed() }

        func contains(_ point: CGPoint) -> Bool {
            func hit(_ points: [CGPoint]) -> Bool {
                let path = CGMutablePath()
                path.addLines(between: points)
                path.closeSubpath()
                return path.contains(point)
            }
            return hit(roof) || hit(outerWall) || endCap.map(hit) == true
                || startCap.map(hit) == true || hit(innerWall)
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

    /// How far above a column's top a touch still counts as on it, and the least height
    /// a short column offers the finger.
    static let hitSlack: CGFloat = 8
    static let minimumHit: CGFloat = 44

    /// The month letters' centre line.
    static let letterY: CGFloat = 326
    /// The year row under the letters: the buttons' centre line, their 30 pt pills and
    /// 44 pt touch band, from the left content edge to the right one.
    static let yearRowY: CGFloat = 358
    static let yearPillHeight: CGFloat = 30
    static let yearRow = CGRect(x: 16, y: yearRowY - minimumHit / 2, width: ChartSpace.width - 32, height: minimumHit)

    /// What the Months chart owns, one rectangle a month: the column (from 8 pt above
    /// its top, and never less than 44 pt tall) down through its letter, to the year row.
    /// A month with no column (`nil` in `tops`) still has its letter.
    /// Everything else is empty chart space or the year row. The gesture's shape and the
    /// swipe between charts both read this, so a touch belongs to exactly one of them.
    static func hitRects(tops: [CGFloat?]) -> [CGRect] {
        tops.prefix(columns).enumerated().map { index, top in
            let upper = top.map { min($0 - hitSlack, baseline - minimumHit) } ?? baseline
            return CGRect(x: left + CGFloat(index) * pitch, y: upper, width: pitch, height: yearRow.minY - upper)
        }
    }

    /// The month whose column or letter holds (`x`, `y`), if any.
    static func columnHit(x: CGFloat, y: CGFloat, tops: [CGFloat?]) -> Int? {
        hitRects(tops: tops).firstIndex { $0.contains(CGPoint(x: x, y: y)) }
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
