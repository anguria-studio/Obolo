import CoreGraphics
import Foundation

/// What a tap on the category cube picks.
///
/// The whole cube asks this one function, at the positions its slabs rest at, so a tap
/// never depends on an animation, on how the views overlap, or on how faded they are
/// (SwiftUI's own hit test does: with the closed slabs at 28% it reached past the one in
/// front).
struct CubeHit: Equatable {
    /// The slab, counted from the bottom.
    let slab: Int
    /// The piece of the open slab; `nil` for a closed one.
    let piece: Int?

    init(slab: Int, piece: Int? = nil) {
        self.slab = slab
        self.piece = piece
    }
}

/// The touch on a chart, so that a tap picks where the finger went down: by the time it
/// lifts it may have drifted onto a neighbour.
struct ChartTouch: Equatable {
    private var start: CGPoint?
    private var last: CGPoint?

    /// The finger is down, or has moved: each report carries where it went down.
    mutating func moved(from start: CGPoint, to point: CGPoint) {
        self.start = start
        last = point
    }

    /// A tap lifted at `point`: where its finger went down. The touch is then over. A
    /// start kept from another touch (one that was cancelled, say) is recognised by not
    /// ending where this tap did, and left out.
    mutating func tapped(at point: CGPoint) -> CGPoint {
        defer { self = ChartTouch() }
        guard let start, let last, abs(last.x - point.x) < 1, abs(last.y - point.y) < 1 else { return point }
        return start
    }
}

/// The cube's shape for hit testing.
struct CubeHitModel: Equatable {
    /// Each slab's floor and top as drawn, bottom to top.
    let drawn: [(z0: CGFloat, z1: CGFloat)]
    /// Each slab's share of the side for the finger, bottom to top: `drawn` with the thin
    /// ones given more of their taller neighbours.
    let bands: [(z0: CGFloat, z1: CGFloat)]
    /// The open slab, and its pieces where they rest, parted.
    let open: Int?
    let pieces: [(u0: CGFloat, u1: CGFloat)]

    /// The least a side band offers the finger, when its neighbours have it to give.
    static let wantedBand: CGFloat = 24
    /// How near a slab's drawn middle must stay its own (less for a very thin slab).
    static let ownMiddle: CGFloat = 4
    /// How far the side bands reach beyond the cube's left and right edges.
    static let overhang: CGFloat = 16

    init(drawn: [(z0: CGFloat, z1: CGFloat)], open: Int? = nil, pieces: [(u0: CGFloat, u1: CGFloat)] = [], parted: Bool = true) {
        self.drawn = drawn
        self.open = open
        bands = Self.bands(drawn)
        let count = pieces.count
        self.pieces = pieces.enumerated().map { index, piece in
            let move = parted ? CubeGeometry.pull + CubeGeometry.spread(index: index, count: count) : 0
            return (piece.u0 + move, piece.u1 + move)
        }
    }

    /// The ruler beside the cube, whose finger picks by the same bands.
    var ruler: RulerGeometry { RulerGeometry(slabs: drawn, bands: bands) }

    static func == (lhs: CubeHitModel, rhs: CubeHitModel) -> Bool {
        func same(_ a: [(z0: CGFloat, z1: CGFloat)], _ b: [(z0: CGFloat, z1: CGFloat)]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0.z0 == $1.z0 && $0.z1 == $1.z1 }
        }
        return same(lhs.drawn, rhs.drawn) && lhs.open == rhs.open && lhs.pieces.count == rhs.pieces.count
            && zip(lhs.pieces, rhs.pieces).allSatisfy { $0.u0 == $1.u0 && $0.u1 == $1.u1 }
    }

    // MARK: Hit

    /// What a tap at `point` (chart space) picks; `nil` is outside the cube.
    func hit(_ point: CGPoint) -> CubeHit? {
        guard !drawn.isEmpty, !RulerGeometry.strip.contains(point) else { return nil }
        // The open slab's pieces, wherever nothing closed is drawn in front of them.
        if let open, let piece = piece(at: point),
           !drawn.indices.contains(where: { $0 > open && silhouette($0, contains: point) }) {
            return CubeHit(slab: open, piece: piece)
        }
        if let side = side(at: point), let slab = band(at: side.z) {
            if slab != open { return CubeHit(slab: slab) }
            // Between the open slab's pieces: the nearest one.
            if let piece = nearestPiece(side) { return CubeHit(slab: slab, piece: piece) }
        } else if open != drawn.count - 1, let top = drawn.last, Self.diamond(z: top.z1, contains: point) {
            return CubeHit(slab: drawn.count - 1)
        }
        // Where the open slab has moved away, the closed slab drawn there, if any.
        guard open != nil else { return nil }
        return drawn.indices.reversed()
            .first { $0 != open && silhouette($0, contains: point) }
            .map { CubeHit(slab: $0) }
    }

    /// The piece drawn at `point`, the nearest to the eye first.
    private func piece(at point: CGPoint) -> Int? {
        guard let open, drawn.indices.contains(open) else { return nil }
        return pieces.indices.reversed().first { index in
            Self.box(u0: pieces[index].u0, u1: pieces[index].u1, z: drawn[open], contains: point)
        }
    }

    private func silhouette(_ slab: Int, contains point: CGPoint) -> Bool {
        Self.box(u0: 0, u1: CubeGeometry.side, z: drawn[slab], contains: point)
    }

    /// Where `point` is on the cube's sides: the left face from its edge to the front
    /// corner, then the right face, with the overhang beyond either edge.
    private struct Side {
        /// Along u on the left face; `nil` on the right one.
        let u: CGFloat?
        let z: CGFloat
    }

    private func side(at point: CGPoint) -> Side? {
        let a = CubeGeometry.side, centre = CubeGeometry.centre
        let along = (point.x - centre.x) / 0.866
        guard abs(along) * 0.866 <= a * 0.866 + Self.overhang else { return nil }
        // From the front corner (0) to either edge (`a`); the overhang reads as the edge.
        let away = min(a, abs(along))
        let z = centre.y + a - away * 0.5 - point.y
        guard z >= 0, z <= CubeGeometry.height else { return nil }
        return Side(u: along <= 0 ? a - abs(along) : nil, z: z)
    }

    private func band(at z: CGFloat) -> Int? {
        bands.indices.first { z >= bands[$0].z0 && z < bands[$0].z1 }
            ?? (z == bands.last?.z1 ? bands.count - 1 : nil)
    }

    private func nearestPiece(_ side: Side) -> Int? {
        guard let u = side.u, let first = pieces.first, let last = pieces.last, u >= first.u0, u <= last.u1 else { return nil }
        func distance(_ piece: (u0: CGFloat, u1: CGFloat)) -> CGFloat { max(piece.u0 - u, u - piece.u1, 0) }
        return pieces.indices.min { distance(pieces[$0]) < distance(pieces[$1]) }
    }

    /// Whether the box over `u0…u1`, drawn from `z.z0` to `z.z1`, covers `point`.
    private static func box(u0: CGFloat, u1: CGFloat, z: (z0: CGFloat, z1: CGFloat), contains point: CGPoint) -> Bool {
        let faces = CubeGeometry.faces(u0: u0, u1: u1, z0: z.z0, z1: z.z1)
        return [faces.right, faces.left, faces.top].contains { polygon($0, contains: point) }
    }

    /// Whether the footprint raised to `z` covers `point`.
    private static func diamond(z: CGFloat, contains point: CGPoint) -> Bool {
        let a = CubeGeometry.side
        return polygon(
            [CubeGeometry.iso(0, 0, z), CubeGeometry.iso(a, 0, z), CubeGeometry.iso(a, a, z), CubeGeometry.iso(0, a, z)],
            contains: point
        )
    }

    /// A convex polygon, its edges included.
    private static func polygon(_ points: [CGPoint], contains p: CGPoint) -> Bool {
        var positive = false, negative = false
        for index in points.indices {
            let a = points[index], b = points[(index + 1) % points.count]
            let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if cross > 0.001 { positive = true }
            if cross < -0.001 { negative = true }
        }
        return !(positive && negative)
    }

    // MARK: Bands

    /// The sides shared out for the finger. The top slab has its top face besides, so it
    /// leaves the room to the others.
    static func bands(_ drawn: [(z0: CGFloat, z1: CGFloat)]) -> [(z0: CGFloat, z1: CGFloat)] {
        BandShare.share(drawn.map { ($0.z0, $0.z1) }, wanted: wantedBand, ownMiddle: ownMiddle) { $0 < drawn.count - 1 }
            .map { (z0: $0.0, z1: $0.1) }
    }
}

/// Shares a line out between neighbours for the finger: a thin one grows towards `wanted`
/// into what its neighbours can spare. Nothing under `wanted` ever shrinks, and around its
/// drawn middle each stays its own: without that, taps on a thin one would pick its
/// neighbour.
enum BandShare {
    /// `drawn` runs from one end to the other without gaps; `grows` says which may.
    static func share(
        _ drawn: [(CGFloat, CGFloat)], wanted: CGFloat, ownMiddle: CGFloat, grows: (Int) -> Bool
    ) -> [(CGFloat, CGFloat)] {
        let count = drawn.count
        guard count > 1, let bottom = drawn.first?.0, let top = drawn.last?.1 else { return drawn }
        let heights = drawn.map { $0.1 - $0.0 }
        let middles = drawn.map { ($0.0 + $0.1) / 2 }
        let own = heights.map { min(ownMiddle, $0 / 4) }
        // The boundary over slab i: above its own middle, below the next one's.
        let lowest = (0..<count - 1).map { middles[$0] + own[$0] }
        let highest = (0..<count - 1).map { middles[$0 + 1] - own[$0 + 1] }

        /// The lowest each boundary can be, and the highest, for slabs at least `needs`
        /// tall; `nil` when they do not fit.
        func room(_ needs: [CGFloat]) -> (low: [CGFloat], high: [CGFloat])? {
            var low = lowest, high = highest
            for i in 0..<count - 1 {
                low[i] = max(low[i], (i == 0 ? bottom : low[i - 1]) + needs[i])
            }
            for i in (0..<count - 1).reversed() {
                high[i] = min(high[i], (i == count - 2 ? top : high[i + 1]) - needs[i + 1])
            }
            return zip(low, high).allSatisfy { $0 <= $1 + 0.000_1 } ? (low, high) : nil
        }

        // Raise the thin ones together, a little at a time, while they all still fit.
        var needs = heights.map { min($0, wanted) }
        var growing = Set((0..<count).filter { heights[$0] < wanted && grows($0) })
        while let next = growing.min(by: { (needs[$0], $0) < (needs[$1], $1) }) {
            let before = needs[next]
            needs[next] = min(wanted, before + 0.25)
            if room(needs) == nil {
                needs[next] = before
                growing.remove(next)
            } else if needs[next] >= wanted {
                growing.remove(next)
            }
        }

        // Each boundary as near as that allows to where it is drawn.
        guard let room = room(needs) else { return drawn }
        var result: [(CGFloat, CGFloat)] = []
        var floor = bottom
        for i in 0..<count - 1 {
            let edge = min(room.high[i], max(drawn[i].1, room.low[i], floor + needs[i]))
            result.append((floor, edge))
            floor = edge
        }
        result.append((floor, top))
        return result
    }
}
