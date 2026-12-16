import SwiftUI

/// The subscriptions sunburst: clockwise from twelve o'clock in rail order.
enum RingGeometry {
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

/// The overhead drawing on both platforms. The phone projects the guides as it tilts.
struct RingBlueprint {
    let isLight: Bool

    struct Ink {
        let backing: Double
        let fill: Double
        let edge: Double
        var width: CGFloat = 1

        func draw(_ path: Path, in context: inout GraphicsContext, color: Color, background: Color) {
            if backing > 0 { context.fill(path, with: .color(background.opacity(backing))) }
            context.fill(path, with: .color(color.opacity(fill)))
            context.stroke(path, with: .color(color.opacity(edge)), style: StrokeStyle(lineWidth: width, lineJoin: .round))
        }
    }

    func category(lit: Bool) -> Ink {
        guard lit else { return Ink(backing: 0, fill: 0.15, edge: 0.25) }
        return Ink(backing: isLight ? 0.65 : 0, fill: isLight ? 0.50 : 0.55, edge: 0.95)
    }

    func segment(lit: Bool, dimming: Bool) -> Ink {
        if dimming && !lit { return Ink(backing: 0, fill: 0.10, edge: 0.28) }
        let backing = isLight ? 0.72 : 0
        if dimming { return Ink(backing: backing, fill: isLight ? 0.56 : 0.62, edge: 1, width: 1.5) }
        return Ink(backing: backing, fill: isLight ? 0.26 : 0.30, edge: isLight ? 0.85 : 0.95)
    }

    func grid(
        in context: inout GraphicsContext, floor: Color, edge: Color, alpha: Double = 1,
        project: (CGFloat, Double) -> CGPoint
    ) {
        let line = floor.opacity((isLight ? 0.85 : 0.75) * alpha)
        let perimeter = RingGeometry.pickedOuter
        var spokes = Path()
        for index in 0..<12 {
            let angle = Double(index) * 30
            spokes.move(to: project(78, angle))
            spokes.addLine(to: project(perimeter, angle))
        }
        context.stroke(spokes, with: .color(line), lineWidth: 1)
        func circle(_ radius: CGFloat) -> Path {
            var path = Path()
            path.addLines((0..<72).map { project(radius, Double($0) * 5) })
            path.closeSubpath()
            return path
        }
        for radius: CGFloat in [78, 99, 141] {
            context.stroke(circle(radius), with: .color(line), lineWidth: 1)
        }
        context.stroke(circle(perimeter), with: .color(edge.opacity((isLight ? 0.9 : 0.8) * alpha)),
                       style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
    }

    static func origin(in context: inout GraphicsContext, accent: Color, project: (CGFloat, Double) -> CGPoint) {
        var tick = Path()
        tick.move(to: project(144, 0))
        tick.addLine(to: project(153, 0))
        context.stroke(tick, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}
