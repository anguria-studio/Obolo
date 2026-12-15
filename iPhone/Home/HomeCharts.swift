import OboloCore
import SwiftUI

// MARK: - Shapes

/// A closed polygon through chart-space points. The shape's frame is the whole chart.
struct ChartPolygon: Shape {
    let points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }
}

/// Several chart-space rectangles as one shape.
struct ChartRects: Shape {
    let rects: [CGRect]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for item in rects { path.addRect(item) }
        return path
    }
}

/// Straight segments between chart-space points.
struct ChartLines: Shape {
    let lines: [(CGPoint, CGPoint)]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (from, to) in lines {
            path.move(to: from)
            path.addLine(to: to)
        }
        return path
    }
}

/// A ring segment around a chart-space centre; angles in degrees clockwise from twelve.
struct RingSector: Shape {
    var start: Double
    var end: Double
    var inner: CGFloat
    var outer: CGFloat
    var centre: CGPoint

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(start, end), AnimatablePair(inner, outer)) }
        set {
            start = newValue.first.first
            end = newValue.first.second
            inner = newValue.second.first
            outer = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let from = Angle.degrees(start - 90), to = Angle.degrees(end - 90)
        var path = Path()
        path.addArc(center: centre, radius: outer, startAngle: from, endAngle: to, clockwise: false)
        path.addArc(center: centre, radius: inner, startAngle: to, endAngle: from, clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// The design's easing, cubic-bezier(.32, .72, 0, 1).
extension Animation {
    static func glide(_ duration: Double) -> Animation { .timingCurve(0.32, 0.72, 0, 1, duration: duration) }
}

// MARK: - Rail state

/// The position of a scrub, in chart space.
struct ScrubState: Equatable {
    var finger: CGFloat?
    var active: Int?
}

// MARK: - Tap

/// A tap anywhere on a chart, as where its finger went down.
struct ChartTap: View {
    let onTap: (CGPoint) -> Void
    /// Held by reference: a moving finger has nothing to redraw.
    @State private var finger = Finger()
    @GestureState private var touching = false

    @MainActor
    private final class Finger { var touch = ChartTouch() }

    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(0.001))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, isTouching, _ in isTouching = true }
                    .onChanged { value in
                        finger.touch.moved(from: value.startLocation, to: value.location, at: value.time)
                    }
                    .onEnded { value in
                        if let point = finger.touch.lifted(from: value.startLocation, to: value.location, at: value.time) {
                            onTap(point)
                        }
                    }
            )
            .onChange(of: touching) { _, isTouching in
                if !isTouching { finger.touch = ChartTouch() }
            }
    }
}

// MARK: - Cube

/// One slab of the cube, ready to draw.
struct SlabModel: Equatable {
    struct Piece: Equatable {
        let u0: CGFloat
        let u1: CGFloat
    }

    let color: Color
    let z0: CGFloat
    let z1: CGFloat
    let pieces: [Piece]

    static func build(_ breakdown: HomeBreakdown) -> [SlabModel] {
        let amounts = breakdown.slices.map { NSDecimalNumber(decimal: $0.monthly).doubleValue }
        return zip(breakdown.slices, CubeGeometry.slabs(amounts)).map { slice, z in
            let widths = CubeGeometry.pieces(slice.pieces.map { NSDecimalNumber(decimal: $0.amount).doubleValue })
            return SlabModel(
                color: PhoneDS.category(slice.category.tint),
                z0: z.z0,
                z1: z.z1,
                pieces: widths.map { Piece(u0: $0.u0, u1: $0.u1) }
            )
        }
    }
}

/// The isometric category stack on its floor grid. The picked slab slides out 24 pt and
/// splits into its subscriptions (six pieces at most); the others fade to 28%. Tapping a
/// slab picks its category; tapping a piece of the split slab lights that piece.
///
/// In the light theme only, a covered roof is not drawn (`CubeGeometry.showsRoof`; while
/// the stack builds, a roof fades out once the slab above has landed on it), every
/// slab but the bottom one has a white backing under its colour, and the faces and edges
/// are lighter. The dark theme draws every face of every slab, unbacked.
struct CubeChart: View, Equatable {
    let slabs: [SlabModel]
    /// The picked slab (from the bottom) and its lit piece; `nil` is the whole category.
    let hot: Int?
    let piece: Int?
    let reduceMotion: Bool
    var isLight = false
    /// The launch build: slabs drop in, the bottom one first.
    var build = BuildClock.done
    nonisolated static func == (lhs: CubeChart, rhs: CubeChart) -> Bool {
        lhs.slabs == rhs.slabs && lhs.hot == rhs.hot && lhs.piece == rhs.piece
            && lhs.reduceMotion == rhs.reduceMotion && lhs.isLight == rhs.isLight && lhs.build == rhs.build
    }

    var body: some View {
        let grid = CubeGeometry.floorGrid
        ZStack {
            ChartLines(lines: grid.lines).stroke(PhoneDS.Palette.floorGrid, lineWidth: 1)
            ChartPolygon(points: grid.outline)
                .stroke(PhoneDS.Palette.lineStrong, style: StrokeStyle(lineWidth: 1, lineJoin: .round, dash: [3, 4]))
            ForEach(slabs.indices, id: \.self) { index in
                slab(index)
            }
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        .allowsHitTesting(false)
    }

    private func slab(_ index: Int) -> some View {
        let isHot = hot == index
        let landed = build.progress(delay: HomeBuild.slabDelay(index), duration: HomeBuild.slabDuration)
        // A slab slides out only with motion; without it, nothing is uncovered.
        let look = SlabLook(
            isLight: isLight,
            // While the stack builds, a roof stays until the slab above lands on it.
            showsRoof: !isLight || CubeGeometry.showsRoof(
                index, count: slabs.count, lifted: reduceMotion ? nil : hot,
                aboveLanded: HomeBuild.hasLanded(index + 1, build: build)
            ),
            isBacked: isLight && CubeGeometry.isBacked(index)
        )
        return SlabView(model: slabs[index], piece: isHot ? piece : nil, isOpen: isHot, reduceMotion: reduceMotion, look: look)
            .offset(y: -HomeBuild.slabDrop * (1 - landed))
            .opacity(landed)
            .opacity(hot == nil || isHot ? 1 : 0.28)
            .animation(.easeOut(duration: 0.22), value: hot)
    }

}

/// How a slab is shaded in the current theme.
private struct SlabLook: Equatable {
    let isLight: Bool
    /// Whether the roof is drawn: always in the dark theme.
    let showsRoof: Bool
    /// Whether the faces have the light theme's white backing.
    let isBacked: Bool

    var whole: CubeGeometry.Opacities { CubeGeometry.wholeOpacity(isLight: isLight) }
    var edge: Double { CubeGeometry.edgeOpacity(isLight: isLight) }
    var backing: Double { isBacked ? CubeGeometry.backingOpacity : 0 }
    var roof: Double { showsRoof ? 1 : 0 }
    /// The roof fades in as a slide uncovers it, and out as the slab goes home.
    static let roofFade = Animation.easeOut(duration: 0.3)
}

/// One slab, closed or open into its subscriptions.
///
/// Everything it shows (how far it has slid out, how far its pieces have parted, how
/// much it looks like pieces rather than one slab) is read off a single animated
/// number, its openness, along `CubeGeometry.slabPose`. Closing is therefore one motion
/// that retraces the opening, gaps first; and a new selection part-way through simply
/// turns the number round, from where it is and at the speed it has.
private struct SlabView: View {
    let model: SlabModel
    /// The lit piece while open; `nil` is the whole category.
    let piece: Int?
    let isOpen: Bool
    let reduceMotion: Bool
    let look: SlabLook
    /// How it was lit when it was last open, which it keeps while it closes: changing
    /// that first would dim the slab and then brighten it again.
    @State private var held: Int?

    var body: some View {
        SlabDrawing(openness: isOpen ? 1 : 0, model: model, piece: isOpen ? piece : held, moves: !reduceMotion, look: look)
            // No bounce: the slab never passes its place in the stack.
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: isOpen ? 0.5 : 0.45, bounce: 0), value: isOpen)
            .onChange(of: Pick(isOpen: isOpen, piece: piece), initial: true) { _, new in
                if new.isOpen { held = new.piece }
            }
    }

    private struct Pick: Equatable {
        let isOpen: Bool
        let piece: Int?
    }
}

private struct SlabDrawing: View, Animatable {
    var openness: Double
    let model: SlabModel
    let piece: Int?
    let moves: Bool
    let look: SlabLook

    nonisolated var animatableData: Double {
        get { openness }
        set { openness = newValue }
    }

    var body: some View {
        let count = model.pieces.count
        let pose = CubeGeometry.slabPose(openness)
        if count == 0 || pose.parts == 0 {
            // At rest: one slab. The pieces below have faded into exactly this.
            let whole = CubeGeometry.faces(u0: 0, u1: CubeGeometry.side, z0: model.z0, z1: model.z1)
            Group {
                if look.isLight {
                    lightWhole(whole)
                } else {
                    ZStack {
                        face(whole.right, opacity: CubeGeometry.wholeOpacity.right)
                        face(whole.left, opacity: CubeGeometry.wholeOpacity.left)
                        face(whole.top, opacity: CubeGeometry.wholeOpacity.top)
                    }
                }
            }
            .offset(CubeGeometry.alongU(moves ? CubeGeometry.pull * pose.out : 0))
        } else {
            ZStack {
                ForEach(0..<count, id: \.self) { k in
                    PieceDrawing(
                        own: .init(CubeGeometry.pieceOpacity(index: k, lit: piece)),
                        model: model,
                        index: k,
                        parts: pose.parts,
                        look: look
                    )
                    .animation(.easeOut(duration: 0.14), value: piece)
                    .offset(CubeGeometry.alongU(
                        moves ? CubeGeometry.pull * pose.out + CubeGeometry.spread(index: k, count: count) * pose.split : 0
                    ))
                }
            }
        }
    }

    private func face(_ points: [CGPoint], opacity: Double) -> some View {
        ChartPolygon(points: points)
            .fill(model.color.opacity(opacity))
            .overlay(ChartPolygon(points: points).stroke(model.color, style: StrokeStyle(lineWidth: 1, lineJoin: .round)))
    }

    /// The light theme's closed slab: backed washes, then every edge as one layer, so an
    /// edge two faces share is no darker than the rest. The roof, fill and edges, is
    /// drawn only while nothing covers it.
    private func lightWhole(_ faces: (right: [CGPoint], left: [CGPoint], top: [CGPoint])) -> some View {
        let line = StrokeStyle(lineWidth: 1, lineJoin: .round)
        return ZStack {
            wash(faces.right, opacity: look.whole.right)
            wash(faces.left, opacity: look.whole.left)
            wash(faces.top, opacity: look.whole.top)
                .opacity(look.roof)
                .animation(SlabLook.roofFade, value: look.showsRoof)
            ZStack {
                ChartPolygon(points: faces.right).stroke(model.color, style: line)
                ChartPolygon(points: faces.left).stroke(model.color, style: line)
                ChartPolygon(points: faces.top).stroke(model.color, style: line)
                    .opacity(look.roof)
                    .animation(SlabLook.roofFade, value: look.showsRoof)
            }
            .compositingGroup()
            .opacity(look.edge)
        }
    }

    private func wash(_ points: [CGPoint], opacity: Double) -> some View {
        ZStack {
            ChartPolygon(points: points).fill(PhoneDS.Palette.bg200.opacity(look.backing))
            ChartPolygon(points: points).fill(model.color.opacity(opacity))
        }
    }
}

/// One piece of an open slab. At `parts` 0 its faces have the whole slab's opacity and
/// the walls and edges between pieces are gone; at 1 it is a separate block.
private struct PieceDrawing: View, Animatable {
    /// Its faces' own opacities, which cross-fade as pieces are lit.
    var own: Faces
    let model: SlabModel
    let index: Int
    let parts: Double
    let look: SlabLook

    struct Faces {
        var right: Double
        var left: Double
        var top: Double

        init(_ opacities: CubeGeometry.Opacities) { (right, left, top) = opacities }
    }

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, Double> {
        get { AnimatablePair(AnimatablePair(own.right, own.left), own.top) }
        set { own = Faces((newValue.first.first, newValue.first.second, newValue.second)) }
    }

    var body: some View {
        let shape = model.pieces[index]
        let faces = CubeGeometry.faces(u0: shape.u0, u1: shape.u1, z0: model.z0, z1: model.z1)
        let isFirst = index == 0, isLast = index == model.pieces.count - 1
        let opacity = CubeGeometry.pieceOpacity((own.right, own.left, own.top), parts: parts, whole: look.whole)
        if look.isLight {
            lightBody(faces: faces, opacity: opacity, isFirst: isFirst, isLast: isLast)
        } else {
            let edges = CubeGeometry.pieceEdges(u0: shape.u0, u1: shape.u1, z0: model.z0, z1: model.z1, isFirst: isFirst, isLast: isLast)
            ZStack {
                ChartPolygon(points: faces.right).fill(model.color.opacity(isLast ? opacity.right : opacity.right * parts))
                ChartPolygon(points: faces.left).fill(model.color.opacity(opacity.left))
                ChartPolygon(points: faces.top).fill(model.color.opacity(opacity.top))
                ChartLines(lines: edges.inner).stroke(model.color.opacity(parts), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                ChartLines(lines: edges.outer).stroke(model.color, style: StrokeStyle(lineWidth: 1, lineCap: .round))
            }
        }
    }

    /// The light theme's piece: backed faces, softer edges, and a roof that is drawn
    /// only while nothing covers it.
    private func lightBody(
        faces: (right: [CGPoint], left: [CGPoint], top: [CGPoint]),
        opacity: CubeGeometry.Opacities, isFirst: Bool, isLast: Bool
    ) -> some View {
        let shape = model.pieces[index]
        let edges = CubeGeometry.pieceEdges(
            u0: shape.u0, u1: shape.u1, z0: model.z0, z1: model.z1, isFirst: isFirst, isLast: isLast, roof: false
        )
        let roofEdges = CubeGeometry.roofEdges(u0: shape.u0, u1: shape.u1, z1: model.z1, isFirst: isFirst)
        // The walls between pieces come and go with the parting, backing and all.
        let wall = isLast ? 1 : parts
        let line = StrokeStyle(lineWidth: 1, lineCap: .round)
        return ZStack {
            ChartPolygon(points: faces.right).fill(PhoneDS.Palette.bg200.opacity(look.backing * wall))
            ChartPolygon(points: faces.right).fill(model.color.opacity(opacity.right * wall))
            ChartPolygon(points: faces.left).fill(PhoneDS.Palette.bg200.opacity(look.backing))
            ChartPolygon(points: faces.left).fill(model.color.opacity(opacity.left))
            ZStack {
                ChartPolygon(points: faces.top).fill(PhoneDS.Palette.bg200.opacity(look.backing))
                ChartPolygon(points: faces.top).fill(model.color.opacity(opacity.top))
            }
            .opacity(look.roof)
            .animation(SlabLook.roofFade, value: look.showsRoof)
            ZStack {
                ChartLines(lines: edges.inner).stroke(model.color.opacity(parts), style: line)
                ChartLines(lines: edges.outer).stroke(model.color, style: line)
                ZStack {
                    ChartLines(lines: roofEdges.inner).stroke(model.color.opacity(parts), style: line)
                    ChartLines(lines: roofEdges.outer).stroke(model.color, style: line)
                }
                .opacity(look.roof)
                .animation(SlabLook.roofFade, value: look.showsRoof)
            }
            .compositingGroup()
            .opacity(look.edge)
        }
    }
}

// MARK: - Rail

/// The rail's ticks with the fisheye.
struct RailTicks: View, Equatable {
    let geometry: RailGeometry
    /// Each cluster's colour, by cluster index.
    let colors: [Color]
    let scrub: ScrubState
    /// A category picked as a whole, whose ticks stand out together; no fisheye.
    var category: Int?
    /// Multiple recently added ticks highlighted together; no fisheye.
    var highlighted: Set<Int> = []

    var body: some View {
        // Under the thumb while it is down; around the picked tick once it lifts.
        let index = geometry.fisheyeIndex(finger: scrub.finger, active: scrub.active)
        let ys = geometry.positions(around: index)
        let activeCluster = scrub.active.flatMap { geometry.clusters[at: $0] }
        let isMulti = category == nil && scrub.active == nil && !highlighted.isEmpty
        ZStack {
            ForEach(ys.indices, id: \.self) { tick in
                let isActive = tick == scrub.active
                let cluster = geometry.clusters[tick]
                let isLit = category == cluster
                let isHighlighted = isMulti && highlighted.contains(tick)
                let length = (isLit || isHighlighted) ? RailGeometry.categoryLength : RailGeometry.length(tick: tick, around: index)
                let isIdle = index == nil && category == nil && !isMulti
                let color: Color = isIdle || isActive || isLit || isHighlighted || cluster == activeCluster
                    ? colors[at: cluster] ?? PhoneDS.Palette.lineStrong
                    : PhoneDS.Palette.lineStrong
                let opacity: Double = category != nil ? (isLit ? 1 : 0.45)
                    : isMulti ? (isHighlighted ? 1 : 0.45)
                    : isIdle ? 0.85 : isActive ? 1 : cluster == activeCluster ? 0.55 : 0.45
                let thickness: CGFloat = isActive || isHighlighted ? 3 : 2
                Capsule()
                    .fill(color.opacity(opacity))
                    .frame(width: length, height: thickness)
                    .position(x: RailGeometry.x - length / 2, y: ys[tick])
            }
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        // Following the thumb: a quick spring. Letting go: back to grey together, 0.38 s.
        .animation(scrub.finger == nil ? .glide(0.38) : .interactiveSpring(duration: 0.25, extraBounce: 0), value: scrub)
        .animation(.glide(0.38), value: category)
        .animation(.glide(0.38), value: highlighted)
        .allowsHitTesting(false)
    }
}

// MARK: - Ruler

/// Category's ruler: a run of ticks beside each slab, in its colour. The picked
/// category's swell, around the finger or in the middle; the others go grey.
struct RulerTicks: View, Equatable {
    let ruler: RulerGeometry
    /// Each slab's colour, from the bottom.
    let colors: [Color]
    let scrub: ScrubState
    let reduceMotion: Bool
    /// How far each slab's ticks have faded in during the launch build; empty for all.
    var fade: [Double] = []

    var body: some View {
        let peak = scrub.active.map { ruler.peak(slab: $0, finger: scrub.finger) } ?? 0
        ZStack {
            ForEach(ruler.ticks.indices, id: \.self) { index in
                let tick = ruler.ticks[index]
                let isPicked = scrub.active == tick.slab
                let isGrey = scrub.active != nil && !isPicked
                let length = isPicked
                    ? RulerGeometry.pickedLength(tick, peak: peak) : RulerGeometry.length
                let thickness = isPicked ? RulerGeometry.pickedThickness : RulerGeometry.thickness
                Capsule()
                    .fill(isGrey ? PhoneDS.Palette.lineStrong : colors[at: tick.slab] ?? PhoneDS.Palette.lineStrong)
                    .opacity(isGrey ? RulerGeometry.dimOpacity : isPicked ? 1 : RulerGeometry.opacity)
                    // Round caps, outside the length.
                    .frame(width: length + thickness, height: thickness)
                    .position(x: RulerGeometry.x - length / 2, y: tick.y)
                    .opacity(fade.indices.contains(tick.slab) ? fade[tick.slab] : 1)
            }
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        .animation(animation, value: scrub)
        .allowsHitTesting(false)
    }

    private var animation: Animation? {
        if reduceMotion { return scrub.finger == nil ? .easeOut(duration: 0.15) : nil }
        return scrub.finger == nil ? .glide(0.38) : .interactiveSpring(duration: 0.25, extraBounce: 0)
    }
}

// MARK: - Ring

/// The ring, ready to draw: its segments, their 3D heights, and the category arcs inside them.
struct RingModel: Equatable {
    let items: [RingGeometry.Run]
    let arcs: [RingGeometry.Run]
    /// Extruded prism height of each item at `tilt = 1`, parallel to `items`.
    let heights: [CGFloat]
    /// Each category's colour, by its index.
    let colors: [Int: Color]

    init(railItems: [HomeBreakdown.Item], clusters: [Int]) {
        let amounts = railItems.map { NSDecimalNumber(decimal: $0.monthly).doubleValue }
        (items, arcs) = RingGeometry.layout(amounts: amounts, categories: clusters)
        heights = RingTilt.heights(amounts)
        colors = Dictionary(zip(clusters, railItems).map { ($0, PhoneDS.category($1.category.tint)) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The subscriptions blueprint ring, which tilts continuously into a 3D isometric ring
/// (`tilt: 0…1`). Translucent tinted glass with `1 pt` vector edges matches `CubeChart`;
/// a picked segment grows outward (and lifts vertically in 3D with dashed drop guides).
struct RingChart: View, Equatable {
    /// The centre while something is picked.
    struct Centre: Equatable {
        let name: String
        let amount: String
        let note: String
        var isPositive = false
        var isBatchAdded = false
    }

    let ring: RingModel
    /// The picked segment, or the category picked by its arc.
    let selected: Int?
    let category: Int?
    /// The centre at rest: active subscriptions.
    let activeCount: Int
    let centre: Centre?
    /// The launch build's clockwise sweep, 0…1.
    var sweep = 1.0
    /// Continuous 2D Blueprint (`0`) → 3D Isometric (`1`) pitch (with drag rubber-band).
    var tilt = 0.0
    /// Multiple recently added segments highlighted together while others dim.
    var highlighted: Set<Int> = []
    /// Newly added segments that spring in from the ring's center (Screen 77).
    var popIndices: Set<Int> = []
    @State private var popScale: CGFloat = 1
    @State private var liftProgress: Double = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: RingChart, rhs: RingChart) -> Bool {
        lhs.ring == rhs.ring && lhs.selected == rhs.selected && lhs.category == rhs.category
            && lhs.activeCount == rhs.activeCount && lhs.centre == rhs.centre && lhs.sweep == rhs.sweep
            && lhs.tilt == rhs.tilt && lhs.highlighted == rhs.highlighted && lhs.popIndices == rhs.popIndices
    }

    /// What is picked, for the animations.
    private var pick: RingHit? { category.map(RingHit.category) ?? selected.map(RingHit.item) }
    private var isDimming: Bool { pick != nil || !highlighted.isEmpty }
    private var clampedTilt: Double { RingTilt.clamped(tilt) }

    private func color(_ category: Int) -> Color { ring.colors[category] ?? PhoneDS.Palette.lineStrong }

    var body: some View {
        let isLight = colorScheme == .light
        ZStack {
            RingCanvas(
                ring: ring,
                selected: selected,
                category: category,
                highlighted: highlighted,
                popIndices: popIndices,
                sweep: sweep,
                tilt: tilt,
                popScale: popScale,
                liftProgress: liftProgress,
                isLight: isLight
            )
            words
                // Inside the ring: they grow only a little.
                .dynamicTypeSize(...PhoneTextScale.chartCap)
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        .onChange(of: pick, initial: true) { _, next in
            let target: Double = next == nil ? 0 : 1
            if reduceMotion {
                liftProgress = target
            } else {
                withAnimation(.spring(duration: 0.34, bounce: 0)) {
                    liftProgress = target
                }
            }
        }
        .onChange(of: popIndices, initial: true) { _, next in
            guard !next.isEmpty else {
                popScale = 1
                return
            }
            popScale = 0.72
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                popScale = 1
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var words: some View {
        let t = clampedTilt
        let c = RingTilt.centre(tilt)
        let centerY = c.y + 6 * CGFloat(1 - t) - 2 * CGFloat(t)
        ZStack {
            if let centre, centre.isBatchAdded {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(PhoneDS.Palette.positive)
                        Text(centre.name)
                            .font(PhoneDS.font(.sansMedium, 22))
                            .foregroundStyle(PhoneDS.Palette.ink)
                            .monospacedDigit()
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    if !centre.amount.isEmpty {
                        Text(centre.amount)
                            .font(PhoneDS.font(.mono, 13))
                            .foregroundStyle(PhoneDS.Palette.inkMuted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .frame(width: 160)
                .id("batch-\(highlighted.count)")
                .transition(.opacity)
            } else if let centre {
                VStack(spacing: 0) {
                    Text(centre.name)
                        .font(PhoneDS.font(category == nil ? .sans : .sansMedium, 15))
                        // The category's colour is not read on the light ground.
                        .foregroundStyle(category.map { colorScheme == .light ? PhoneDS.Palette.ink : color($0) } ?? PhoneDS.Palette.inkMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(category == nil ? 1 : 0.75)
                        .frame(height: PhoneTextScale.scaled(22, .subheadline, at: textSize, upTo: PhoneTextScale.chartCap))
                        // The ring is narrower at the name's height than across its middle.
                        .frame(maxWidth: category == nil ? 168 : 142)
                    Text(centre.amount)
                        .font(PhoneDS.font(.mono, 30))
                        .tracking(category == nil ? 0 : -0.6)
                        .foregroundStyle(PhoneDS.Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(height: PhoneTextScale.scaled(38, .title, at: textSize, upTo: PhoneTextScale.chartCap))
                        .padding(.top, category == nil ? 4 : 0)
                    Text(centre.note)
                        .phoneLabel(
                            size: centre.isPositive ? 10 : (category == nil ? 11 : 10),
                            color: centre.isPositive ? PhoneDS.Palette.positive : PhoneDS.Palette.inkMuted
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.top, category == nil ? 4 : 5)
                }
                .frame(width: 160)
                .padding(.vertical, 6)
                .background {
                    if t > 0.05 {
                        Ellipse()
                            .fill(PhoneDS.Palette.bg100.opacity(0.72 * t))
                            .blur(radius: 10)
                    }
                }
                .offset(y: category == nil ? 0 : -11.5 * CGFloat(1 - t))
                .id(pick.map { "\($0)" })
                .transition(.opacity)
            } else {
                VStack(spacing: 1) {
                    Text("Active")
                        .phoneLabel(size: 10)
                    Text("\(activeCount)")
                        .font(PhoneDS.font(.sans, 36 - 4 * CGFloat(t)))
                        .tracking(-0.72)
                        .foregroundStyle(PhoneDS.Palette.ink)
                        .monospacedDigit()
                    Text("Subscriptions")
                        .phoneLabel(size: 9.5)
                }
                .transition(.opacity)
            }
        }
        .position(x: c.x, y: centerY)
        .animation(.easeOut(duration: 0.15), value: pick)
    }
}

/// Renders the Blueprint Ring (`tilt = 0`) and its continuous extrusion into the
/// 3D Isometric Ring (`tilt = 1`) in a single vector Canvas pass.
private struct RingCanvas: View, Animatable {
    let ring: RingModel
    let selected: Int?
    let category: Int?
    let highlighted: Set<Int>
    let popIndices: Set<Int>
    var sweep: Double
    var tilt: Double
    var popScale: CGFloat
    var liftProgress: Double
    let isLight: Bool

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<CGFloat, Double>> {
        get { AnimatablePair(AnimatablePair(sweep, tilt), AnimatablePair(popScale, liftProgress)) }
        set {
            sweep = newValue.first.first
            tilt = newValue.first.second
            popScale = newValue.second.first
            liftProgress = newValue.second.second
        }
    }

    private var isDimming: Bool { selected != nil || category != nil || !highlighted.isEmpty }

    private func categoryColor(_ category: Int) -> Color {
        ring.colors[category] ?? PhoneDS.Palette.lineStrong
    }

    var body: some View {
        let floorColor = PhoneDS.Palette.floorGrid
        let edgeColor = PhoneDS.Palette.lineStrong
        let accentColor = PhoneDS.Palette.accent
        let backingColor = PhoneDS.Palette.bg200

        Canvas { ctx, _ in
            let t = RingTilt.clamped(tilt)
            let zScale = RingTilt.zScale(tilt)
            let sweepLimit = max(0, min(1, sweep)) * 360

            // 1. Polar blueprint drafting grid (fades smoothly out as we pitch into isometric)
            let polarAlpha = max(0, 1 - t * 1.25)
            if polarAlpha > 0.01 {
                drawPolarGrid(ctx: &ctx, floorColor: floorColor, edgeColor: edgeColor, alpha: polarAlpha)
            }

            // 2. Isometric square floor grid (fades smoothly in as we pitch into isometric)
            let isoAlpha = min(1, max(0, (t - 0.08) / 0.72))
            if isoAlpha > 0.01 {
                drawIsometricFloor(ctx: &ctx, floorColor: floorColor, edgeColor: edgeColor, alpha: isoAlpha)
            }

            // 3. Twelve o'clock signal-orange origin tick
            var origin = Path()
            origin.move(to: RingTilt.project(radius: 144, degrees: 0, z: 0, tilt: tilt))
            origin.addLine(to: RingTilt.project(radius: 153, degrees: 0, z: 0, tilt: tilt))
            ctx.stroke(origin, with: .color(accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round))

            // 4. Inner category arcs
            let brightCategories = resolveBrightCategories()
            drawCategoryArcs(
                ctx: &ctx,
                brightCategories: brightCategories,
                sweepLimit: sweepLimit,
                zScale: zScale,
                backingColor: backingColor
            )

            // 5. Outer subscription segments (2D glass sectors when flat, 3D extruded prisms when tilted)
            drawSegments(
                ctx: &ctx,
                sweepLimit: sweepLimit,
                zScale: zScale,
                backingColor: backingColor
            )
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
    }

    private func resolveBrightCategories() -> Set<Int> {
        if let category { return [category] }
        if let selected, let cat = ring.items[at: selected]?.category { return [cat] }
        if !highlighted.isEmpty { return Set(highlighted.compactMap { ring.items[at: $0]?.category }) }
        return []
    }

    private func drawPolarGrid(ctx: inout GraphicsContext, floorColor: Color, edgeColor: Color, alpha: Double) {
        let gridOpacity = (isLight ? 0.85 : 0.75) * alpha
        let outerR = RingTilt.blueprintOuterRadius

        // 12 radial drafting lines
        for index in 0..<12 {
            let deg = Double(index) * 30
            var path = Path()
            path.move(to: RingTilt.project(radius: 78, degrees: deg, z: 0, tilt: tilt))
            path.addLine(to: RingTilt.project(radius: outerR, degrees: deg, z: 0, tilt: tilt))
            ctx.stroke(path, with: .color(floorColor.opacity(gridOpacity)), lineWidth: 1)
        }
        // Concentric guide ellipses (projected cleanly as tilt begins)
        for radius in [78.0, 99.0, 141.0] as [CGFloat] {
            let path = closedEllipsePath(radius: radius, z: 0)
            ctx.stroke(path, with: .color(floorColor.opacity(gridOpacity)), lineWidth: 1)
        }
        // Dashed outer drafting perimeter (matches CubeChart's [3, 4] dash)
        let outerPath = closedEllipsePath(radius: outerR, z: 0)
        ctx.stroke(
            outerPath,
            with: .color(edgeColor.opacity((isLight ? 0.9 : 0.8) * alpha)),
            style: StrokeStyle(lineWidth: 1, dash: [3, 4])
        )
    }

    private func drawIsometricFloor(ctx: inout GraphicsContext, floorColor: Color, edgeColor: Color, alpha: Double) {
        let grid = RingTilt.floorGrid(tilt: tilt)
        var linesPath = Path()
        for (from, to) in grid.lines {
            linesPath.move(to: from)
            linesPath.addLine(to: to)
        }
        ctx.stroke(linesPath, with: .color(floorColor.opacity(alpha)), lineWidth: 1)

        let outline = polygonPath(grid.outline)
        ctx.stroke(
            outline,
            with: .color(edgeColor.opacity(alpha)),
            style: StrokeStyle(lineWidth: 1, lineJoin: .round, dash: [3, 4])
        )

        // Reference floor circle under the extruded ring
        let floorCircle = closedEllipsePath(radius: 141, z: 0)
        ctx.stroke(
            floorCircle,
            with: .color(floorColor.opacity(0.75 * alpha)),
            style: StrokeStyle(lineWidth: 1, dash: [2, 3])
        )
    }

    private func drawCategoryArcs(
        ctx: inout GraphicsContext,
        brightCategories: Set<Int>,
        sweepLimit: Double,
        zScale: CGFloat,
        backingColor: Color
    ) {
        let is3D = zScale > 0.015
        struct DrawnArc {
            let category: Int
            let sub: RingTilt.SubArc
            let inner: CGFloat
            let outer: CGFloat
            let isLit: Bool
        }
        var pieces: [DrawnArc] = []
        for arc in ring.arcs {
            guard arc.start < sweepLimit else { continue }
            let end = min(arc.end, sweepLimit)
            guard end > arc.start else { continue }
            let swell = (category == arc.category ? RingGeometry.arcSwell * CGFloat(liftProgress) : 0)
            let isLit = brightCategories.isEmpty || brightCategories.contains(arc.category)
            if is3D {
                for sub in RingTilt.splitArc(start: arc.start, end: end) {
                    pieces.append(DrawnArc(
                        category: arc.category, sub: sub,
                        inner: RingGeometry.categoryInner - swell, outer: RingGeometry.categoryOuter + swell,
                        isLit: isLit
                    ))
                }
            } else {
                let sub = RingTilt.SubArc(start: arc.start, end: end, hasStartCap: true, hasEndCap: true, depth: 0)
                pieces.append(DrawnArc(
                    category: arc.category, sub: sub,
                    inner: RingGeometry.categoryInner - swell, outer: RingGeometry.categoryOuter + swell,
                    isLit: isLit
                ))
            }
        }
        if is3D {
            pieces.sort { $0.sub.depth < $1.sub.depth }
        }
        for piece in pieces {
            let color = categoryColor(piece.category)
            if is3D {
                drawPrism(
                    ctx: &ctx, sub: piece.sub,
                    rIn: piece.inner, rOut: piece.outer,
                    z0: 0, z1: RingTilt.categoryHeight,
                    color: color, backingColor: backingColor,
                    isLit: false, isDim: !piece.isLit, isCategoryCollar: true
                )
            } else {
                let path = flatSectorPath(start: piece.sub.start, end: piece.sub.end, inner: piece.inner, outer: piece.outer)
                let fillOp = piece.isLit ? (isLight ? 0.50 : 0.55) : 0.15
                let strokeOp = piece.isLit ? 0.95 : 0.25
                if isLight, piece.isLit { ctx.fill(path, with: .color(backingColor.opacity(0.65))) }
                ctx.fill(path, with: .color(color.opacity(fillOp)))
                ctx.stroke(path, with: .color(color.opacity(strokeOp)), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            }
        }
    }

    private func drawSegments(
        ctx: inout GraphicsContext,
        sweepLimit: Double,
        zScale: CGFloat,
        backingColor: Color
    ) {
        let is3D = zScale > 0.015

        struct Piece {
            let index: Int
            let item: RingGeometry.Run
            let sub: RingTilt.SubArc
            let isLit: Bool
            let isDim: Bool
            let isGrown: Bool
            let lift: CGFloat
            let height: CGFloat
        }

        var pieces: [Piece] = []
        for index in ring.items.indices {
            let item = ring.items[index]
            guard item.start < sweepLimit else { continue }
            let end = min(item.end, sweepLimit)
            guard end > item.start else { continue }
            let isHighlighted = selected == nil && category == nil && highlighted.contains(index)
            let isLit = (category.map { $0 == item.category } ?? (selected == index)) || isHighlighted
            let isDim = isDimming && !isLit
            let isGrown = (selected == index || isHighlighted)
            let lift: CGFloat = if selected == index {
                RingTilt.pickedLift * CGFloat(liftProgress)
            } else if isHighlighted {
                RingTilt.pickedLift * 0.65
            } else if let category, category == item.category {
                RingTilt.categoryLift * CGFloat(liftProgress)
            } else {
                0
            }
            let h = ring.heights.indices.contains(index) ? ring.heights[index] : RingTilt.minimumHeight

            if is3D {
                for sub in RingTilt.splitArc(start: item.start, end: end) {
                    pieces.append(Piece(
                        index: index, item: item, sub: sub,
                        isLit: isLit, isDim: isDim, isGrown: isGrown, lift: lift, height: h
                    ))
                }
            } else {
                let sub = RingTilt.SubArc(start: item.start, end: end, hasStartCap: true, hasEndCap: true, depth: 0)
                pieces.append(Piece(
                    index: index, item: item, sub: sub,
                    isLit: isLit, isDim: isDim, isGrown: isGrown, lift: lift, height: h
                ))
            }
        }

        if is3D {
            // Back-to-front painter's order, with lifted segments drawn last so they float above.
            pieces.sort { a, b in
                let aLifted = a.lift > 0.5
                let bLifted = b.lift > 0.5
                if aLifted != bLifted { return !aLifted }
                return a.sub.depth < b.sub.depth
            }
        }

        for piece in pieces {
            let color = categoryColor(piece.item.category)
            let pop = popIndices.contains(piece.index) ? popScale : 1
            let grow = piece.isGrown ? (RingGeometry.pickedOuter - RingGeometry.outer) * (selected == piece.index ? CGFloat(liftProgress) : 1) : 0
            let rIn = RingGeometry.inner * pop
            let rOut = (RingGeometry.outer + grow) * pop

            if is3D {
                // Dashed floor footprint & drop-guides under a lifted 3D segment
                if piece.lift > 1, zScale > 0.15 {
                    let dropAlpha = Double(min(1, piece.lift / RingTilt.pickedLift)) * Double(min(1, zScale))
                    let footOut = arcPoints(radius: RingGeometry.outer, from: piece.sub.start, to: piece.sub.end, z: 0)
                    let footIn = arcPoints(radius: RingGeometry.inner, from: piece.sub.start, to: piece.sub.end, z: 0)
                    let footPath = polygonPath(footOut + footIn.reversed())
                    ctx.stroke(
                        footPath,
                        with: .color(color.opacity(0.45 * dropAlpha)),
                        style: StrokeStyle(lineWidth: 1, dash: [2, 3])
                    )
                    if piece.sub.hasStartCap {
                        var drop = Path()
                        drop.move(to: RingTilt.project(radius: RingGeometry.outer, degrees: piece.sub.start, z: 0, tilt: tilt))
                        drop.addLine(to: RingTilt.project(radius: rOut, degrees: piece.sub.start, z: piece.lift, tilt: tilt))
                        ctx.stroke(drop, with: .color(color.opacity(0.55 * dropAlpha)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    if piece.sub.hasEndCap {
                        var drop = Path()
                        drop.move(to: RingTilt.project(radius: RingGeometry.outer, degrees: piece.sub.end, z: 0, tilt: tilt))
                        drop.addLine(to: RingTilt.project(radius: rOut, degrees: piece.sub.end, z: piece.lift, tilt: tilt))
                        ctx.stroke(drop, with: .color(color.opacity(0.55 * dropAlpha)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                }

                drawPrism(
                    ctx: &ctx, sub: piece.sub,
                    rIn: rIn, rOut: rOut,
                    z0: piece.lift, z1: piece.lift + piece.height,
                    color: color, backingColor: backingColor,
                    isLit: piece.isLit && isDimming, isDim: piece.isDim, isCategoryCollar: false
                )
            } else {
                let path = flatSectorPath(start: piece.sub.start, end: piece.sub.end, inner: rIn, outer: rOut)
                let fillOp: Double = if piece.isDim {
                    0.10
                } else if piece.isLit && isDimming {
                    isLight ? 0.56 : 0.62
                } else {
                    isLight ? 0.26 : 0.30
                }
                let strokeOp: Double = if piece.isDim {
                    0.28
                } else if piece.isLit && isDimming {
                    1.0
                } else {
                    isLight ? 0.85 : 0.95
                }
                let strokeW: CGFloat = (piece.isLit && isDimming) ? 1.5 : 1.0
                if isLight, !piece.isDim { ctx.fill(path, with: .color(backingColor.opacity(0.72))) }
                ctx.fill(path, with: .color(color.opacity(fillOp)))
                ctx.stroke(path, with: .color(color.opacity(strokeOp)), style: StrokeStyle(lineWidth: strokeW, lineJoin: .round))
            }
        }
    }

    private func drawPrism(
        ctx: inout GraphicsContext,
        sub: RingTilt.SubArc,
        rIn: CGFloat, rOut: CGFloat,
        z0: CGFloat, z1: CGFloat,
        color: Color, backingColor: Color,
        isLit: Bool, isDim: Bool, isCategoryCollar: Bool
    ) {
        let topOp: Double = isCategoryCollar
            ? (isDim ? 0.14 : (isLight ? 0.44 : 0.50))
            : (isLit ? (isLight ? 0.56 : 0.62) : (isDim ? 0.10 : (isLight ? 0.24 : 0.30)))
        let frontOp: Double = isCategoryCollar
            ? (isDim ? 0.16 : (isLight ? 0.50 : 0.58))
            : (isLit ? (isLight ? 0.68 : 0.76) : (isDim ? 0.13 : (isLight ? 0.36 : 0.42)))
        let sideOp: Double = isCategoryCollar
            ? (isDim ? 0.12 : 0.35)
            : (isLit ? 0.50 : (isDim ? 0.08 : (isLight ? 0.24 : 0.22)))
        let edgeOp: Double = isLit ? 1.0 : (isDim ? 0.26 : (isLight ? 0.82 : 0.95))
        let lineW: CGFloat = isLit ? 1.35 : 1.0

        let topOut = arcPoints(radius: rOut, from: sub.start, to: sub.end, z: z1)
        let topIn = arcPoints(radius: rIn, from: sub.start, to: sub.end, z: z1)
        let botOut = arcPoints(radius: rOut, from: sub.start, to: sub.end, z: z0)
        let botIn = arcPoints(radius: rIn, from: sub.start, to: sub.end, z: z0)
        guard let tOutFirst = topOut.first, let tOutLast = topOut.last,
              let tInFirst = topIn.first, let tInLast = topIn.last,
              let bOutFirst = botOut.first, let bOutLast = botOut.last,
              let bInFirst = botIn.first, let bInLast = botIn.last else { return }

        func fillFace(_ path: Path, opacity: Double) {
            if isLight, !isDim {
                ctx.fill(path, with: .color(backingColor.opacity(0.72)))
            }
            ctx.fill(path, with: .color(color.opacity(opacity)))
        }

        func strokeOpen(_ pts: [CGPoint], opacity: Double) {
            guard let first = pts.first else { return }
            var path = Path()
            path.move(to: first)
            for point in pts.dropFirst() { path.addLine(to: point) }
            ctx.stroke(path, with: .color(color.opacity(opacity)), style: StrokeStyle(lineWidth: lineW, lineCap: .round, lineJoin: .round))
        }

        // 1. Inner curved cylinder wall
        let innerWall = polygonPath(topIn + botIn.reversed())
        fillFace(innerWall, opacity: sideOp)
        strokeOpen(botIn, opacity: edgeOp * 0.65)
        strokeOpen(topIn, opacity: edgeOp * 0.85)

        // 2. Radial cut end caps (only at real slice boundaries — never at internal depth-sort splits)
        if sub.hasStartCap {
            let cap = polygonPath([tInFirst, tOutFirst, bOutFirst, bInFirst])
            fillFace(cap, opacity: sideOp * 1.15)
            ctx.stroke(cap, with: .color(color.opacity(edgeOp * 0.9)), style: StrokeStyle(lineWidth: lineW, lineJoin: .round))
        }
        if sub.hasEndCap {
            let cap = polygonPath([tInLast, tOutLast, bOutLast, bInLast])
            fillFace(cap, opacity: sideOp * 1.15)
            ctx.stroke(cap, with: .color(color.opacity(edgeOp * 0.9)), style: StrokeStyle(lineWidth: lineW, lineJoin: .round))
        }

        // 3. Outer curved cylinder wall
        let outerWall = polygonPath(topOut + botOut.reversed())
        fillFace(outerWall, opacity: frontOp)
        strokeOpen(botOut, opacity: edgeOp * 0.85)
        strokeOpen(topOut, opacity: edgeOp)

        // 4. Top annular face
        let topFace = polygonPath(topOut + topIn.reversed())
        fillFace(topFace, opacity: topOp)
        strokeOpen(topOut, opacity: edgeOp)
        strokeOpen(topIn, opacity: edgeOp * 0.9)
        if sub.hasStartCap { strokeOpen([tInFirst, tOutFirst], opacity: edgeOp) }
        if sub.hasEndCap { strokeOpen([tInLast, tOutLast], opacity: edgeOp) }
    }

    private func flatSectorPath(start: Double, end: Double, inner: CGFloat, outer: CGFloat) -> Path {
        let centre = RingTilt.centre(tilt)
        let rScale = RingTilt.radiusScale(tilt)
        let from = Angle.degrees(start - 90), to = Angle.degrees(end - 90)
        var path = Path()
        path.addArc(center: centre, radius: outer * rScale, startAngle: from, endAngle: to, clockwise: false)
        path.addArc(center: centre, radius: inner * rScale, startAngle: to, endAngle: from, clockwise: true)
        path.closeSubpath()
        return path
    }

    private func arcPoints(radius: CGFloat, from: Double, to: Double, z: CGFloat) -> [CGPoint] {
        let count = max(3, Int((abs(to - from) / 4).rounded(.up)))
        return (0...count).map { step in
            let fraction = Double(step) / Double(count)
            return RingTilt.project(radius: radius, degrees: from + (to - from) * fraction, z: z, tilt: tilt)
        }
    }

    private func closedEllipsePath(radius: CGFloat, z: CGFloat) -> Path {
        let pts = (0..<72).map { step in
            RingTilt.project(radius: radius, degrees: Double(step) * 5, z: z, tilt: tilt)
        }
        return polygonPath(pts)
    }

    private func polygonPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }
}

// MARK: - Months

/// Twelve columns along the year. Scrubbing turns the active column ink and dims the rest.
struct MonthsChart: View, Equatable {
    struct ColumnModel: Equatable {
        let charged: Double
        let phase: SpendTimeline.Bucket.Phase
        let isBeforeRecord: Bool
        let isPeak: Bool
        let letter: String
    }

    let columns: [ColumnModel]
    let year: Int
    let average: Double
    /// What the axis is scaled to: the same for every year (`MonthsYear.Axis.maximum`).
    let axisMaximum: Double
    /// The active column's total, as written above it.
    let activeText: String
    let selected: Int?
    let isScrubbing: Bool
    let reduceMotion: Bool
    /// The launch build: columns grow from the baseline, the current month first.
    var build = BuildClock.done
    /// The current month's place counted from this year's January; may be outside 0…11.
    var currentIndex = 0

    /// Each column's top in chart space, `nil` where nothing is drawn: what a tap is
    /// tested against.
    static func tops(_ columns: [ColumnModel], axisMaximum: Double) -> [CGFloat?] {
        let scale = MonthsGeometry.scale(maximum: axisMaximum)
        return columns.map { $0.isBeforeRecord ? nil : MonthsGeometry.y($0.charged, top: scale.top) }
    }

    static func columns(_ year: MonthsYear, calendar: Calendar) -> [ColumnModel] {
        year.columns.map {
            ColumnModel(
                charged: NSDecimalNumber(decimal: $0.charged).doubleValue,
                phase: $0.phase,
                isBeforeRecord: $0.isBeforeRecord,
                isPeak: $0.isPeak,
                letter: HomeText.monthLetter($0.start, calendar: calendar)
            )
        }
    }

    var body: some View {
        // The axis stays put from year to year: only the columns change.
        let scale = MonthsGeometry.scale(maximum: axisMaximum)
        let active = selected
        ZStack(alignment: .topLeading) {
            // Guides with their labels in the left gutter, then the average.
            ForEach(scale.guides, id: \.self) { value in
                let y = MonthsGeometry.y(value, top: scale.top)
                ChartLines(lines: [(CGPoint(x: 46, y: y), CGPoint(x: MonthsGeometry.right, y: y))])
                    .stroke(PhoneDS.Palette.line, style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                Text(HomeText.guide(value))
                    .font(PhoneDS.font(.monoMedium, 10))
                    .foregroundStyle(PhoneDS.Palette.inkDisabled)
                    .fixedSize()
                    .frame(width: 40, alignment: .trailing)
                    .position(x: MonthsGeometry.left - 10 - 20, y: y)
            }
            if average > 0 {
                let y = MonthsGeometry.y(average, top: scale.top)
                ChartLines(lines: [(CGPoint(x: 46, y: y), CGPoint(x: MonthsGeometry.right, y: y))])
                    .stroke(PhoneDS.Palette.inkMuted, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }

            ForEach(columns.indices, id: \.self) { index in
                column(index, scale: scale, active: active)
            }
            averageLabel(scale: scale)

            if let active, columns.indices.contains(active), !columns[active].isBeforeRecord {
                let top = MonthsGeometry.y(columns[active].charged, top: scale.top)
                Text(activeText)
                    .font(PhoneDS.font(.monoMedium, 12))
                    .foregroundStyle(PhoneDS.Palette.ink)
                    .fixedSize()
                    .position(x: MonthsGeometry.columnCentre(active), y: top - 14)
                    .transition(.opacity)
            }
            thumb
        }
        // Its labels sit in the chart's fixed geometry: they grow only a little.
        .dynamicTypeSize(...PhoneTextScale.chartCap)
        .frame(width: ChartSpace.width, height: ChartSpace.monthsHeight)
        .animation(.easeOut(duration: 0.14), value: active)
    }

    private func column(_ index: Int, scale: (top: Double, guides: [Double]), active: Int?) -> some View {
        let model = columns[index]
        let x = MonthsGeometry.columnX(index), width = MonthsGeometry.columnWidth
        let grown = build.progress(
            delay: HomeBuild.columnDelay(monthsAway: index - currentIndex), duration: HomeBuild.columnDuration
        )
        let height = max(0, MonthsGeometry.baseline - MonthsGeometry.y(model.charged, top: scale.top)) * grown
        let top = MonthsGeometry.baseline - height
        let marked = build.progress(delay: HomeBuild.markDelay, duration: HomeBuild.markDuration)
        let isActive = active == index
        let dimmed = active != nil && !isActive
        let rect = RoundedRectangle(cornerRadius: 2)
        return ZStack(alignment: .topLeading) {
            if !model.isBeforeRecord {
                Group {
                    if isActive {
                        rect.fill(PhoneDS.Palette.ink)
                    } else {
                        switch model.phase {
                        case .past:
                            rect.fill(PhoneDS.Palette.lineStrong.opacity(dimmed ? 0.3 : 0.8))
                        case .current:
                            rect.fill(PhoneDS.Palette.accent.opacity(dimmed ? 0.3 : 1))
                        case .future:
                            rect.fill(PhoneDS.Palette.monthToCome.opacity(dimmed ? 0.3 : 0.8))
                                .overlay(rect.stroke(PhoneDS.Palette.monthToComeEdge, style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                        }
                    }
                }
                .frame(width: width, height: height)
                .position(x: x + width / 2, y: top + height / 2)

                if model.isPeak, !isActive {
                    // Its lower tip is 5 pt above the column.
                    Rectangle()
                        .fill(PhoneDS.Palette.inkMuted)
                        .frame(width: 6, height: 6)
                        .rotationEffect(.degrees(45))
                        .position(x: x + width / 2, y: top - 5 - 3 * 2.0.squareRoot())
                        .opacity((dimmed ? 0.3 : 1) * marked)
                }
            }
            Text(model.letter)
                .font(PhoneDS.font(.monoMedium, 11))
                .foregroundStyle(isActive ? PhoneDS.Palette.ink : model.phase == .current ? PhoneDS.Palette.accent : PhoneDS.Palette.inkMuted)
                .opacity(dimmed ? 0.45 : 1)
                .fixedSize()
                .position(x: x + width / 2, y: MonthsGeometry.letterY)
        }
    }

    /// "AVG" just above the average line's right end, in front of the columns on a
    /// small chip of the ground, so a tall column never hides it. Decoration only: the
    /// gesture over the chart takes every touch.
    @ViewBuilder
    private func averageLabel(scale: (top: Double, guides: [Double])) -> some View {
        if average > 0 {
            Text("Avg")
                .phoneLabel(size: 9)
                .fixedSize()
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 3).fill(PhoneDS.Palette.bg100))
                .frame(width: 80, alignment: .trailing)
                .position(x: MonthsGeometry.right - 40, y: MonthsGeometry.y(average, top: scale.top) - 10)
                .allowsHitTesting(false)
        }
    }

    private var thumb: some View {
        let x = selected.map { MonthsGeometry.columnCentre($0) } ?? MonthsGeometry.columnCentre(0)
        return Circle()
            .fill(PhoneDS.Palette.ink.opacity(0.07))
            .overlay(Circle().stroke(PhoneDS.Palette.ink.opacity(0.3), lineWidth: 1))
            .frame(width: 42, height: 42)
            .position(x: x, y: 286)
            .animation(reduceMotion ? nil : .glide(0.14), value: x)
            .opacity(isScrubbing ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: isScrubbing)
            .allowsHitTesting(false)
    }
}
