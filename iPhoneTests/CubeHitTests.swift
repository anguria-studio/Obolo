import CoreGraphics
import Foundation
import Testing

/// A tap on the cube picks the slab drawn there, whatever is open, with room for a finger.
@Suite("iPhone cube taps")
struct CubeHitTests {

    /// The sample library, bottom to top, with its subscriptions.
    private static let sample: [[Double]] = [
        [104.8, 21.96], [14.99, 2.83, 0.74], [7.99, 7.99], [8.25, 1.02, 0.85], [3.9, 3.33], [2.99, 1.67],
    ]
    /// One category, two, the sample, twelve even ones and twelve thin ones under a tall one.
    private static let libraries: [[[Double]]] = [
        [[9.99]],
        [[30, 10], [5]],
        sample,
        Array(repeating: [4, 3], count: 12),
        [[900, 50, 10]] + Array(repeating: [5], count: 11),
    ]

    private static func drawn(_ library: [[Double]]) -> [(z0: CGFloat, z1: CGFloat)] {
        CubeGeometry.slabs(library.map { $0.reduce(0, +) })
    }

    private static func model(_ library: [[Double]], open: Int? = nil, parted: Bool = true) -> CubeHitModel {
        CubeHitModel(drawn: drawn(library), open: open, pieces: open.map { CubeGeometry.pieces(library[$0]) } ?? [], parted: parted)
    }

    /// On the left face, `along` (0…1) from its edge to the front corner, at height `z`.
    private static func left(_ along: CGFloat, _ z: CGFloat) -> CGPoint { CubeGeometry.iso(CubeGeometry.side * along, CubeGeometry.side, z) }
    /// On the right face, `along` (0…1) from its edge to the front corner.
    private static func right(_ along: CGFloat, _ z: CGFloat) -> CGPoint { CubeGeometry.iso(CubeGeometry.side, CubeGeometry.side * along, z) }

    // MARK: Nothing open

    @Test("Every band answers at its middle and up to its edges, on both faces", arguments: libraries.indices)
    func bands(_ index: Int) {
        let model = Self.model(Self.libraries[index])
        for (slab, band) in model.bands.enumerated() {
            for z in [band.z0 + 0.1, (band.z0 + band.z1) / 2, band.z1 - 0.1] {
                for along in [0.02, 0.5, 0.98] as [CGFloat] {
                    #expect(model.hit(Self.left(along, z)) == CubeHit(slab: slab))
                    #expect(model.hit(Self.right(along, z)) == CubeHit(slab: slab))
                }
            }
        }
    }

    @Test("A slab's drawn middle is always its own", arguments: libraries.indices)
    func ownMiddle(_ index: Int) {
        let model = Self.model(Self.libraries[index])
        for (slab, z) in model.drawn.enumerated() {
            let middle = (z.z0 + z.z1) / 2, own = min(CubeHitModel.ownMiddle, (z.z1 - z.z0) / 4) - 0.1
            for offset in [-own, 0, own] {
                #expect(model.hit(Self.left(0.5, middle + offset)) == CubeHit(slab: slab))
                #expect(model.hit(Self.right(0.5, middle + offset)) == CubeHit(slab: slab))
            }
        }
    }

    @Test("The bands keep their order and fill the side, with no gap or overlap", arguments: libraries.indices)
    func tiling(_ index: Int) {
        let model = Self.model(Self.libraries[index])
        #expect(model.bands.count == model.drawn.count)
        #expect(model.bands.first?.z0 == 0)
        #expect(abs((model.bands.last?.z1 ?? 0) - CubeGeometry.height) < 0.001)
        #expect(zip(model.bands, model.bands.dropFirst()).allSatisfy { $0.z1 == $1.z0 })
        // Nothing that was thin gets thinner.
        for (drawn, band) in zip(model.drawn, model.bands) {
            let before = drawn.z1 - drawn.z0, after = band.z1 - band.z0
            #expect(after >= min(before, CubeHitModel.wantedBand) - 0.001)
        }
        // Up the middle of the left face the slab never goes back down.
        var last = 0
        for step in 0...1960 {
            let slab = model.hit(Self.left(0.5, CGFloat(step) / 10))?.slab
            #expect(slab != nil)
            #expect((slab ?? 0) >= last)
            last = slab ?? last
        }
    }

    @Test("In the sample, thin slabs get room from the tall ones")
    func sampleBands() {
        let model = Self.model(Self.sample)
        let heights = model.bands.map { $0.z1 - $0.z0 }, before = model.drawn.map { $0.z1 - $0.z0 }
        print("BANDS before", before.map { Double($0 * 10).rounded() / 10 }, "after", heights.map { Double($0 * 10).rounded() / 10 })
        #expect(heights[0] < before[0])
        #expect(heights[2] > before[2] && heights[3] > before[3] && heights[4] > before[4])
        #expect(abs(heights.reduce(0, +) - CubeGeometry.height) < 0.001)
    }

    @Test("The top face picks the top slab")
    func topFace() {
        let model = Self.model(Self.sample)
        for (u, v) in [(62, 62), (4, 4), (120, 4), (4, 120), (115, 115)] as [(CGFloat, CGFloat)] {
            #expect(model.hit(CubeGeometry.iso(u, v, CubeGeometry.height + 0.1)) == CubeHit(slab: 5))
        }
    }

    @Test("The sides reach 16 pt past the cube, not into the rail; past that is outside")
    func overhang() {
        let model = Self.model(Self.sample)
        let edge = Self.left(0, 0).x, far = Self.right(0, 0).x
        for (slab, band) in model.bands.enumerated() {
            let y = Self.left(0, (band.z0 + band.z1) / 2).y
            #expect(model.hit(CGPoint(x: edge - 15, y: y)) == CubeHit(slab: slab))
            #expect(model.hit(CGPoint(x: edge - 17, y: y)) == nil)
            #expect(model.hit(CGPoint(x: far + 15, y: y)) == CubeHit(slab: slab))
            #expect(model.hit(CGPoint(x: far + 17, y: y)) == nil)
            #expect(model.hit(CGPoint(x: 384, y: y)) == nil)
        }
        // Above, below and beside it.
        #expect(model.hit(CGPoint(x: 40, y: 30)) == nil)
        #expect(model.hit(CGPoint(x: 201, y: 345)) == nil)
        #expect(model.hit(CGPoint(x: 201, y: 10)) == nil)
        #expect(CubeHitModel(drawn: []).hit(CGPoint(x: 201, y: 212)) == nil)
    }

    // MARK: A slab open

    /// The one drawn in front at `point`, worked out on its own: every box in drawing
    /// order, the open slab's pieces moved to where they rest.
    private static func drawnInFront(_ library: [[Double]], open: Int, at point: CGPoint) -> CubeHit? {
        let slabs = drawn(library), pieces = CubeGeometry.pieces(library[open])
        var front: CubeHit?
        func covers(_ u0: CGFloat, _ u1: CGFloat, _ z: (z0: CGFloat, z1: CGFloat)) -> Bool {
            let faces = CubeGeometry.faces(u0: u0, u1: u1, z0: z.z0, z1: z.z1)
            return [faces.right, faces.left, faces.top].contains { face in
                let path = CGMutablePath()
                path.addLines(between: face)
                path.closeSubpath()
                return path.contains(point)
            }
        }
        for (slab, z) in slabs.enumerated() {
            if slab != open {
                if covers(0, CubeGeometry.side, z) { front = CubeHit(slab: slab) }
            } else {
                for (k, piece) in pieces.enumerated() {
                    let move = CubeGeometry.pull + CubeGeometry.spread(index: k, count: pieces.count)
                    if covers(piece.u0 + move, piece.u1 + move, z) { front = CubeHit(slab: slab, piece: k) }
                }
            }
        }
        return front
    }

    @Test("With any slab open, every other slab's drawn middle still picks what is drawn there", arguments: libraries.indices)
    func others(_ index: Int) {
        let library = Self.libraries[index]
        for open in library.indices {
            let model = Self.model(library, open: open)
            for (slab, z) in model.drawn.enumerated() where slab != open {
                let middle = (z.z0 + z.z1) / 2
                // The left face: the open slab slides along it and covers no other.
                for along in [0.1, 0.5, 0.9] as [CGFloat] {
                    #expect(model.hit(Self.left(along, middle)) == CubeHit(slab: slab), "open \(open), tapped \(slab)")
                }
                // The right face: its pieces come out over the slabs below.
                for along in [0.1, 0.5, 0.9] as [CGFloat] {
                    let point = Self.right(along, middle)
                    #expect(model.hit(point) == Self.drawnInFront(library, open: open, at: point), "open \(open), tapped \(slab)")
                }
            }
        }
    }

    @Test("A closed slab's band is the same whether another is open or not", arguments: libraries.indices)
    func sameWhenOpen(_ index: Int) {
        let library = Self.libraries[index]
        let closed = Self.model(library)
        for open in library.indices {
            let model = Self.model(library, open: open)
            for z in stride(from: 0.5, through: 195.5, by: 1) as StrideThrough<CGFloat> {
                let point = Self.left(0.5, z)
                // Except where the open one now is, or was and has uncovered another.
                guard let was = closed.hit(point), was.slab != open, model.hit(point)?.slab != open else { continue }
                #expect(model.hit(point) == was, "open \(open) at \(z)")
            }
        }
    }

    @Test("The open slab's pieces are picked where they rest", arguments: libraries.indices)
    func pieces(_ index: Int) {
        let library = Self.libraries[index]
        for open in library.indices {
            let model = Self.model(library, open: open), z = model.drawn[open]
            let middle = (z.z0 + z.z1) / 2
            for (k, piece) in model.pieces.enumerated() {
                // The middle of its left face, which nothing covers.
                let point = CubeGeometry.iso((piece.u0 + piece.u1) / 2, CubeGeometry.side, middle)
                #expect(model.hit(point) == CubeHit(slab: open, piece: k), "open \(open), piece \(k)")
            }
            // A gap between two pieces belongs to one of them.
            for (k, pair) in zip(model.pieces, model.pieces.dropFirst()).enumerated() {
                let u = (pair.0.u1 + pair.1.u0) / 2
                let hit = model.hit(CubeGeometry.iso(u, CubeGeometry.side, middle))
                #expect(hit?.slab == open && [k, k + 1].contains(hit?.piece ?? -1), "open \(open), gap \(k)")
            }
        }
        // Reduce Motion keeps the pieces in the slab's own place.
        let still = Self.model(Self.sample, open: 1, parted: false)
        #expect(still.pieces.first?.u0 == 0)
    }

    // MARK: Ruler

    @Test("The ruler's ticks stand level with their slabs, evenly, from 4 pt of height each", arguments: libraries.indices)
    func rulerTicks(_ index: Int) {
        let model = Self.model(Self.libraries[index]), ruler = model.ruler
        for (slab, z) in model.drawn.enumerated() {
            let ticks = ruler.ticks.filter { $0.slab == slab }, height = z.z1 - z.z0
            #expect(ticks.count == max(2, Int((height / 4).rounded())))
            #expect(ticks.allSatisfy { $0.count == ticks.count })
            // Inside the slab's span at the cube's right corner, in order, evenly spaced.
            #expect(ticks.allSatisfy { $0.y < 274 - z.z0 && $0.y > 274 - z.z1 })
            #expect(zip(ticks, ticks.dropFirst()).allSatisfy { abs($0.y - $1.y - height / CGFloat(ticks.count)) < 0.001 })
            #expect(abs(ruler.spacing(slab: slab) - height / CGFloat(ticks.count)) < 0.001)
        }
        #expect(ruler.ticks.allSatisfy { $0.y > RulerGeometry.top && $0.y < RulerGeometry.floor })
    }

    @Test("The sample's ruler is the board's")
    func rulerBoard() {
        let ruler = Self.model(Self.sample).ruler
        #expect((40...55).contains(ruler.ticks.count))
        let utilities = ruler.ticks.filter { $0.slab == 2 }
        #expect(utilities.count == 6)
        for (y, board) in zip(utilities.map(\.y).reversed(), [128.5, 132.2, 135.9, 139.6, 143.4, 147.1]) {
            #expect(abs(y - board) < 0.1)
        }
        // Fewer than 8 ticks fall off in a line; more, in a swell.
        for (tick, length) in zip(utilities, [16, 19.5, 26.5, 26.5, 19.5, 16]) {
            #expect(abs(RulerGeometry.pickedLength(tick, spacing: 3.72) - length) < 0.1)
        }
        let many = RulerGeometry.Tick(slab: 0, place: 0, count: 14, y: 0)
        #expect(abs(RulerGeometry.pickedLength(many, spacing: 4) - 22.1) < 0.1)
        // Leaning down the ruler moves the middle to lower places.
        let bottom = RulerGeometry.Tick(slab: 0, place: 0, count: 14, y: 0)
        #expect(RulerGeometry.pickedLength(bottom, spacing: 4, lean: 20) > RulerGeometry.pickedLength(bottom, spacing: 4))
    }

    @Test("The finger picks the slab level with it by the cube's own bands; past the ends, the end one", arguments: libraries.indices)
    func rulerFinger(_ index: Int) {
        let model = Self.model(Self.libraries[index]), ruler = model.ruler
        // Every category has its place, at its drawn middle, however thin.
        for (slab, z) in model.drawn.enumerated() {
            #expect(ruler.slab(at: 274 - (z.z0 + z.z1) / 2) == slab)
        }
        // The same answer as a tap level with it on the cube's side, all the way up.
        for z in stride(from: 0.25, to: 196, by: 0.5) as StrideTo<CGFloat> {
            #expect(ruler.slab(at: 274 - z) == model.hit(Self.right(0, z))?.slab)
        }
        #expect(ruler.slab(at: 400) == 0 && ruler.slab(at: 274) == 0)
        #expect(ruler.slab(at: 78) == model.drawn.count - 1 && ruler.slab(at: -50) == model.drawn.count - 1)
        #expect(RulerGeometry.overshoot(60) == -18 && RulerGeometry.overshoot(280) == 6 && RulerGeometry.overshoot(150) == 0)
    }

    @Test("Twelve categories each keep a finger's place on the ruler")
    func twelveOnTheRuler() {
        for library in [Self.libraries[3], Self.libraries[4]] {
            let bands = Self.model(library).bands.map { $0.z1 - $0.z0 }
            #expect(bands.count == 12)
            #expect(bands.allSatisfy { $0 >= 8 })
        }
        #expect(CubeHitModel(drawn: []).ruler.slab(at: 150) == nil)
        #expect(CubeHitModel(drawn: []).ruler.ticks.isEmpty)
    }

    // MARK: Touch

    @Test("A tap counts from where its own finger went down")
    func touch() {
        let down = CGPoint(x: 146, y: 148), lift = CGPoint(x: 164, y: 148)
        var touch = CubeTouch()
        touch.moved(from: down, to: down)
        touch.moved(from: down, to: lift)
        #expect(touch.tapped(at: lift) == down)
        // It is over: the next one starts clean.
        #expect(touch == CubeTouch())
        #expect(touch.tapped(at: lift) == lift)
        // One that was cancelled leaves nothing for a tap elsewhere, whose own start comes
        // first in any case.
        touch.moved(from: down, to: lift)
        #expect(touch.tapped(at: CGPoint(x: 201, y: 300)) == CGPoint(x: 201, y: 300))
        touch.moved(from: down, to: lift)
        let next = CGPoint(x: 100, y: 250)
        touch.moved(from: next, to: next)
        #expect(touch.tapped(at: next) == next)
    }
}
