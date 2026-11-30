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

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, CGFloat> {
        get { AnimatablePair(AnimatablePair(start, end), outer) }
        set {
            start = newValue.first.first
            end = newValue.first.second
            outer = newValue.second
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

/// What the thumb is doing on the rail (or on the Months columns).
struct ScrubState: Equatable {
    /// The finger, in chart space (y on the rail, x on the columns); `nil` at rest.
    var finger: CGFloat?
    /// The locked tick or column.
    var active: Int?
    /// The last lock moved into another category (or was the first lock).
    var crossed = false
    /// The last lock moved up the rail (or left along the columns).
    var movingBack = false
    /// The thumb is past either end.
    var overshooting = false

    var isActive: Bool { active != nil }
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
struct CubeChart: View, Equatable {
    let slabs: [SlabModel]
    /// The picked slab (from the bottom) and its lit piece; `nil` is the whole category.
    let hot: Int?
    let piece: Int?
    let reduceMotion: Bool
    /// The launch build: slabs drop in, the bottom one first.
    var build = BuildClock.done
    /// A tap on slab `slab` (from the bottom), on piece `piece` when it is split.
    var onSelect: (_ slab: Int, _ piece: Int?) -> Void = { _, _ in }
    /// A tap outside the cube.
    var onMiss: () -> Void = {}
    /// Held by reference: a moving finger has nothing to redraw.
    @State private var finger = Finger()

    @MainActor
    private final class Finger { var touch = CubeTouch() }

    nonisolated static func == (lhs: CubeChart, rhs: CubeChart) -> Bool {
        lhs.slabs == rhs.slabs && lhs.hot == rhs.hot && lhs.piece == rhs.piece
            && lhs.reduceMotion == rhs.reduceMotion && lhs.build == rhs.build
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
        // One tap for the whole chart area: the cube, or outside it.
        .overlay {
            Rectangle()
                .fill(Color.black.opacity(0.001))
                .contentShape(Rectangle())
                .gesture(
                    // The tap decides whether it is one (a swipe or a long press is not);
                    // the drag beside it only notes where the finger went down.
                    SpatialTapGesture().onEnded { value in
                        let point = finger.touch.tapped(at: value.location)
                        if let hit = hits.hit(point) { onSelect(hit.slab, hit.piece) } else { onMiss() }
                    }
                    .simultaneously(with: DragGesture(minimumDistance: 0).onChanged { value in
                        finger.touch.moved(from: value.startLocation, to: value.location)
                    })
                )
        }
    }

    private func slab(_ index: Int) -> some View {
        let isHot = hot == index
        let landed = build.progress(delay: HomeBuild.slabDelay(index), duration: HomeBuild.slabDuration)
        return SlabView(model: slabs[index], piece: isHot ? piece : nil, isOpen: isHot, reduceMotion: reduceMotion)
            .offset(y: -HomeBuild.slabDrop * (1 - landed))
            .opacity(landed)
            .opacity(hot == nil || isHot ? 1 : 0.28)
            .animation(.easeOut(duration: 0.22), value: hot)
    }

    /// The cube as a finger finds it: as it rests, whatever is moving.
    private var hits: CubeHitModel {
        CubeHitModel(
            drawn: slabs.map { ($0.z0, $0.z1) },
            open: hot,
            pieces: hot.map { slabs[$0].pieces.map { ($0.u0, $0.u1) } } ?? [],
            parted: !reduceMotion
        )
    }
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
    /// How it was lit when it was last open, which it keeps while it closes: changing
    /// that first would dim the slab and then brighten it again.
    @State private var held: Int?

    var body: some View {
        SlabDrawing(openness: isOpen ? 1 : 0, model: model, piece: isOpen ? piece : held, moves: !reduceMotion)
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
            ZStack {
                face(whole.right, opacity: CubeGeometry.wholeOpacity.right)
                face(whole.left, opacity: CubeGeometry.wholeOpacity.left)
                face(whole.top, opacity: CubeGeometry.wholeOpacity.top)
            }
            .offset(CubeGeometry.alongU(moves ? CubeGeometry.pull * pose.out : 0))
        } else {
            ZStack {
                ForEach(0..<count, id: \.self) { k in
                    PieceDrawing(
                        own: .init(CubeGeometry.pieceOpacity(index: k, lit: piece)),
                        model: model,
                        index: k,
                        parts: pose.parts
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
}

/// One piece of an open slab. At `parts` 0 its faces have the whole slab's opacity and
/// the walls and edges between pieces are gone; at 1 it is a separate block.
private struct PieceDrawing: View, Animatable {
    /// Its faces' own opacities, which cross-fade as pieces are lit.
    var own: Faces
    let model: SlabModel
    let index: Int
    let parts: Double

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
        let opacity = CubeGeometry.pieceOpacity((own.right, own.left, own.top), parts: parts)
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

// MARK: - Rail

/// The rail's ticks with the fisheye.
struct RailTicks: View, Equatable {
    let geometry: RailGeometry
    /// Each cluster's colour, by cluster index.
    let colors: [Color]
    let scrub: ScrubState

    var body: some View {
        // Under the thumb while it is down; around the picked tick once it lifts.
        let index = geometry.fisheyeIndex(finger: scrub.finger, active: scrub.active)
        let ys = geometry.positions(around: index)
        let activeCluster = scrub.active.map { geometry.clusters[$0] }
        ZStack {
            ForEach(ys.indices, id: \.self) { tick in
                let length = RailGeometry.length(tick: tick, around: index)
                let isActive = tick == scrub.active
                let cluster = geometry.clusters[tick]
                let color: Color = isActive || cluster == activeCluster ? colors[cluster] : PhoneDS.Palette.lineStrong
                let opacity: Double = index == nil ? 0.9 : isActive ? 1 : cluster == activeCluster ? 0.55 : 0.7
                let thickness: CGFloat = isActive ? 3 : 2
                Capsule()
                    .fill(color.opacity(opacity))
                    .frame(width: length, height: thickness)
                    .position(x: RailGeometry.x - length / 2, y: ys[tick])
            }
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        // Following the thumb: a quick spring. Letting go: back to grey together, 0.38 s.
        .animation(scrub.finger == nil ? .glide(0.38) : .interactiveSpring(duration: 0.25, extraBounce: 0), value: scrub)
        .allowsHitTesting(false)
    }
}

// MARK: - Ruler

/// What is picked on Category: a whole category, or one piece of it.
struct CubePick: Equatable {
    /// The finger on the ruler, in chart space; `nil` at rest, and for a tap.
    var finger: CGFloat?
    /// The picked category's slab, counted from the bottom.
    var slab: Int?
    /// The lit piece of the open slab; `nil` is the whole category.
    var piece: Int?
    /// The last pick moved up the stack.
    var movingUp = false
    /// The finger is past either end.
    var overshooting = false
}

/// Category's ruler: a run of ticks beside each slab, in its colour. The picked
/// category's swell, around the finger or in the middle; the others go grey.
struct RulerTicks: View, Equatable {
    let ruler: RulerGeometry
    /// Each slab's colour, from the bottom.
    let colors: [Color]
    let pick: CubePick
    let reduceMotion: Bool
    /// How far each slab's ticks have faded in during the launch build; empty for all.
    var fade: [Double] = []

    var body: some View {
        let peak = pick.slab.map { ruler.peak(slab: $0, finger: pick.finger) } ?? 0
        ZStack {
            ForEach(ruler.ticks.indices, id: \.self) { index in
                let tick = ruler.ticks[index]
                let isPicked = pick.slab == tick.slab
                let isGrey = pick.slab != nil && !isPicked
                let length = isPicked
                    ? RulerGeometry.pickedLength(tick, peak: peak) : RulerGeometry.length
                let thickness = isPicked ? RulerGeometry.pickedThickness : RulerGeometry.thickness
                Capsule()
                    .fill(isGrey ? PhoneDS.Palette.lineStrong : colors[tick.slab])
                    .opacity(isGrey ? RulerGeometry.dimOpacity : isPicked ? 1 : RulerGeometry.opacity)
                    // Round caps, outside the length.
                    .frame(width: length + thickness, height: thickness)
                    .position(x: RulerGeometry.x - length / 2, y: tick.y)
                    .opacity(fade.indices.contains(tick.slab) ? fade[tick.slab] : 1)
            }
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        .animation(animation, value: pick)
        .allowsHitTesting(false)
    }

    private var animation: Animation? {
        if reduceMotion { return pick.finger == nil ? .easeOut(duration: 0.15) : nil }
        return pick.finger == nil ? .glide(0.38) : .interactiveSpring(duration: 0.25, extraBounce: 0)
    }
}

// MARK: - Ring

/// One subscription segment of the ring.
struct RingItemModel: Equatable {
    let color: Color
    let category: Int
    let start: Double
    let end: Double
}

/// One category arc inside the ring.
struct RingCategoryModel: Equatable {
    let color: Color
    let category: Int
    let start: Double
    let end: Double
}

/// The subscriptions sunburst with the picked segment grown and named in the centre.
struct RingChart: View, Equatable {
    let items: [RingItemModel]
    let categories: [RingCategoryModel]
    let selected: Int?
    /// The centre at rest: active subscriptions.
    let activeCount: Int
    /// The centre while a segment is picked.
    let pickedName: String
    let pickedAmount: String
    let pickedShare: String
    /// The launch build's clockwise sweep, 0…1.
    var sweep = 1.0
    /// A tap on segment `index` (rail order).
    var onSelect: (Int) -> Void = { _ in }

    nonisolated static func == (lhs: RingChart, rhs: RingChart) -> Bool {
        lhs.items == rhs.items && lhs.categories == rhs.categories && lhs.selected == rhs.selected
            && lhs.activeCount == rhs.activeCount && lhs.pickedName == rhs.pickedName
            && lhs.pickedAmount == rhs.pickedAmount && lhs.pickedShare == rhs.pickedShare && lhs.sweep == rhs.sweep
    }

    static func build(railItems: [HomeBreakdown.Item], clusters: [Int]) -> (items: [RingItemModel], categories: [RingCategoryModel]) {
        let sweeps = RingGeometry.sweeps(railItems.map { NSDecimalNumber(decimal: $0.monthly).doubleValue })
        let arcs = RingGeometry.arcs(sweeps, gap: RingGeometry.gap)
        let items = railItems.indices.map { index in
            RingItemModel(
                color: PhoneDS.category(railItems[index].category.tint),
                category: clusters[index],
                start: arcs[index].start,
                end: arcs[index].end
            )
        }
        // Category arcs: consecutive items of one category, summed.
        var groupSweeps: [Double] = []
        var groupItems: [Int] = []
        for index in railItems.indices {
            if index > 0, clusters[index] == clusters[index - 1] {
                groupSweeps[groupSweeps.count - 1] += sweeps[index]
            } else {
                groupSweeps.append(sweeps[index])
                groupItems.append(index)
            }
        }
        let categoryArcs = RingGeometry.arcs(groupSweeps, gap: RingGeometry.categoryGap)
        let categories = groupItems.indices.map { group in
            RingCategoryModel(
                color: items[groupItems[group]].color,
                category: clusters[groupItems[group]],
                start: categoryArcs[group].start,
                end: categoryArcs[group].end
            )
        }
        return (items, categories)
    }

    var body: some View {
        let selectedCategory = selected.map { items[$0].category }
        ZStack {
            rings(selectedCategory: selectedCategory)
                // A thick circle traced clockwise from twelve reveals both rings, a grown
                // segment included (radius 119 ± 35).
                .mask {
                    Circle()
                        .trim(from: 0, to: sweep)
                        .stroke(Color.black, lineWidth: 70)
                        .rotationEffect(.degrees(-90))
                        .frame(width: 238, height: 238)
                        .position(RingGeometry.centre)
                }
            centre
                .allowsHitTesting(false)
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        .animation(.easeOut(duration: 0.18), value: selected)
    }

    private func rings(selectedCategory: Int?) -> some View {
        ZStack {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                let isPicked = selected == index
                let fill: Double = selected == nil ? 0.6 : isPicked ? 0.95 : 0.22
                let stroke: Double = selected == nil ? 0.5 : isPicked ? 0.9 : 0.3
                let shape = RingSector(
                    start: item.start, end: item.end,
                    inner: RingGeometry.inner,
                    outer: isPicked ? RingGeometry.pickedOuter : RingGeometry.outer,
                    centre: RingGeometry.centre
                )
                shape
                    .fill(item.color.opacity(fill))
                    .overlay(shape.stroke(item.color.opacity(stroke), lineWidth: 1))
                    .contentShape(shape)
                    .onTapGesture { onSelect(index) }
            }
            ForEach(categories.indices, id: \.self) { index in
                let category = categories[index]
                RingSector(
                    start: category.start, end: category.end,
                    inner: RingGeometry.categoryInner, outer: RingGeometry.categoryOuter,
                    centre: RingGeometry.centre
                )
                .fill(category.color.opacity(selectedCategory == nil || selectedCategory == category.category ? 1 : 0.3))
            }
        }
    }

    @ViewBuilder
    private var centre: some View {
        ZStack {
            if selected != nil {
                VStack(spacing: 0) {
                    Text(pickedName)
                        .font(PhoneDS.font(.sans, 15))
                        .foregroundStyle(PhoneDS.Palette.inkMuted)
                        .lineLimit(1)
                        .frame(height: 22)
                    Text(pickedAmount)
                        .font(PhoneDS.font(.mono, 30))
                        .foregroundStyle(PhoneDS.Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(height: 38)
                        .padding(.top, 4)
                    Text("\(pickedShare) of total")
                        .phoneLabel(size: 11)
                        .padding(.top, 4)
                }
                .frame(width: 168)
                .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    Text("Active")
                        .font(PhoneDS.font(.sans, 13))
                        .foregroundStyle(PhoneDS.Palette.inkMuted)
                    Text("\(activeCount)")
                        .font(PhoneDS.font(.sans, 34))
                        .tracking(-0.68)
                        .foregroundStyle(PhoneDS.Palette.ink)
                        .monospacedDigit()
                    Text("Subscriptions")
                        .phoneLabel(size: 10)
                }
                .transition(.opacity)
            }
        }
        .position(x: RingGeometry.centre.x, y: RingGeometry.centre.y + 6)
        .animation(.easeOut(duration: 0.15), value: selected)
        .animation(.easeOut(duration: 0.15), value: pickedName)
    }
}

// MARK: - Months

/// Twelve columns along the year. Scrubbing turns the active column ink and dims the rest.
struct MonthsChart: View, Equatable {
    struct ColumnModel: Equatable {
        let charged: Double
        let phase: SpendTimeline.Bucket.Phase
        let isBeforeRecord: Bool
        let hasLargeRenewal: Bool
        let letter: String
    }

    let columns: [ColumnModel]
    let year: Int
    let average: Double
    let averageText: String
    /// The active column's total, as written above it.
    let activeText: String
    let scrub: ScrubState
    let reduceMotion: Bool
    /// The launch build: columns grow from the baseline, the current month first.
    var build = BuildClock.done
    /// The current month's place counted from this year's January; may be outside 0…11.
    var currentIndex = 0

    /// Each column's top in chart space, `nil` where nothing is drawn: what a tap is
    /// tested against.
    static func tops(_ columns: [ColumnModel], average: Double) -> [CGFloat?] {
        let scale = MonthsGeometry.scale(maximum: max(columns.filter { !$0.isBeforeRecord }.map(\.charged).max() ?? 0, average))
        return columns.map { $0.isBeforeRecord ? nil : MonthsGeometry.y($0.charged, top: scale.top) }
    }

    static func columns(_ year: MonthsYear, calendar: Calendar) -> [ColumnModel] {
        year.columns.map {
            ColumnModel(
                charged: NSDecimalNumber(decimal: $0.charged).doubleValue,
                phase: $0.phase,
                isBeforeRecord: $0.isBeforeRecord,
                hasLargeRenewal: $0.hasLargeRenewal,
                letter: HomeText.monthLetter($0.start, calendar: calendar)
            )
        }
    }

    var body: some View {
        let scale = MonthsGeometry.scale(maximum: max(columns.filter { !$0.isBeforeRecord }.map(\.charged).max() ?? 0, average))
        let active = scrub.active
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

            footer
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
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
                            rect.fill(PhoneDS.Palette.bg400.opacity(dimmed ? 0.3 : 0.8))
                                .overlay(rect.stroke(PhoneDS.Palette.inkDisabled, style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                        }
                    }
                }
                .frame(width: width, height: height)
                .position(x: x + width / 2, y: top + height / 2)

                if model.hasLargeRenewal, !isActive {
                    Rectangle()
                        .fill(PhoneDS.Palette.cycleYearly)
                        .frame(width: 5, height: 5)
                        .rotationEffect(.degrees(45))
                        .position(x: x + width / 2, y: top - 8)
                        .opacity((dimmed ? 0.3 : 1) * marked)
                }
            }
            Text(model.letter)
                .font(PhoneDS.font(.monoMedium, 11))
                .foregroundStyle(isActive ? PhoneDS.Palette.ink : model.phase == .current ? PhoneDS.Palette.accent : PhoneDS.Palette.inkMuted)
                .opacity(dimmed ? 0.45 : 1)
                .fixedSize()
                .position(x: x + width / 2, y: 326)
        }
    }

    private var thumb: some View {
        let x = scrub.active.map { MonthsGeometry.columnCentre($0) } ?? MonthsGeometry.columnCentre(0)
        return Circle()
            .fill(PhoneDS.Palette.ink.opacity(0.07))
            .overlay(Circle().stroke(PhoneDS.Palette.ink.opacity(0.3), lineWidth: 1))
            .frame(width: 42, height: 42)
            .position(x: x, y: 286)
            .animation(reduceMotion ? nil : .glide(0.14), value: x)
            .opacity(scrub.finger == nil ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: scrub.finger == nil)
            .allowsHitTesting(false)
    }

    private var footer: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(verbatim: "\(year)")
                Text("← Scroll")
            }
            .phoneLabel(size: 10, color: PhoneDS.Palette.inkDisabled)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                ChartLines(lines: [(CGPoint(x: 0, y: 0.5), CGPoint(x: 14, y: 0.5))])
                    .stroke(PhoneDS.Palette.inkMuted, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .frame(width: 14, height: 1)
                Text("Avg \(averageText)")
                    .phoneLabel(size: 10)
            }
        }
        .lineLimit(1)
        .padding(.leading, 55)
        .padding(.trailing, ChartSpace.width - MonthsGeometry.right)
        .frame(width: ChartSpace.width, height: 14)
        .position(x: ChartSpace.width / 2, y: 344)
    }
}
