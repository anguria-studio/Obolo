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
    /// Counts locks, so each one can pulse the thumb ring.
    var pulses = 0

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
            let widths = CubeGeometry.pieces(slice.items.map { NSDecimalNumber(decimal: $0.monthly).doubleValue })
            return SlabModel(
                color: PhoneDS.category(slice.category.tint),
                z0: z.z0,
                z1: z.z1,
                pieces: widths.map { Piece(u0: $0.u0, u1: $0.u1) }
            )
        }
    }
}

/// The isometric category stack on its floor grid. The touched slab slides out 24 pt
/// and splits into its subscriptions; the others fade to 28%. Tapping a slab picks
/// its category; tapping a piece of the split slab picks that subscription.
struct CubeChart: View, Equatable {
    let slabs: [SlabModel]
    /// The touched slab (from the bottom) and its selected piece.
    let hot: Int?
    let piece: Int?
    /// The touch just moved into this slab: slide first, then split with a stagger.
    let entering: Bool
    let reduceMotion: Bool
    /// A tap on slab `slab` (from the bottom), on piece `piece` when it is split.
    var onSelect: (_ slab: Int, _ piece: Int?) -> Void = { _, _ in }

    nonisolated static func == (lhs: CubeChart, rhs: CubeChart) -> Bool {
        lhs.slabs == rhs.slabs && lhs.hot == rhs.hot && lhs.piece == rhs.piece
            && lhs.entering == rhs.entering && lhs.reduceMotion == rhs.reduceMotion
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
    }

    private func slab(_ index: Int) -> some View {
        let model = slabs[index]
        let isHot = hot == index
        let whole = CubeGeometry.faces(u0: 0, u1: CubeGeometry.side, z0: model.z0, z1: model.z1)
        let pull = isHot && !reduceMotion ? CubeGeometry.pull : 0
        // Out: the design's glide. Back: a spring, 0.45 s with damping 0.9.
        let slide: Animation = hot == nil ? .spring(duration: 0.45, bounce: 0.1) : .glide(0.42)
        // Whole faces give way to the pieces at once, and come back once the pieces
        // have closed up.
        let swap = Animation.easeOut(duration: 0.12).delay(isHot ? 0 : 0.3)
        return ZStack {
            faces(whole, color: model.color, opacities: (0.38, 0.2, 0.3))
                .opacity(isHot ? 0 : 1)
                .animation(swap, value: isHot)
                .onTapGesture { onSelect(index, nil) }
                .allowsHitTesting(!isHot)
            ZStack {
                ForEach(model.pieces.indices, id: \.self) { k in
                    piece(model, k, isHot: isHot)
                        .onTapGesture { onSelect(index, k) }
                }
            }
            .opacity(isHot ? 1 : 0)
            .animation(swap, value: isHot)
            .allowsHitTesting(isHot)
        }
        .offset(CubeGeometry.alongU(pull))
        .animation(reduceMotion ? .easeOut(duration: 0.2) : slide, value: isHot)
        .opacity(hot == nil || isHot ? 1 : 0.28)
        .animation(.easeOut(duration: 0.22), value: hot)
    }

    private func piece(_ model: SlabModel, _ k: Int, isHot: Bool) -> some View {
        let shape = model.pieces[k]
        let isSelected = isHot && piece == k
        let faces = CubeGeometry.faces(u0: shape.u0, u1: shape.u1, z0: model.z0, z1: model.z1)
        let spread = isHot && !reduceMotion ? CubeGeometry.spread(index: k, count: model.pieces.count) : 0
        let delay = isHot && entering ? 0.12 + 0.03 * Double(k) : 0
        // No initials: the readout already names the picked subscription.
        return self.faces(faces, color: model.color, opacities: isSelected ? (0.85, 0.62, 0.72) : (0.3, 0.16, 0.24))
            .animation(.easeOut(duration: 0.14), value: isSelected)
            .offset(CubeGeometry.alongU(spread))
        .animation(.glide(0.34).delay(delay), value: spread)
    }

    private func faces(
        _ faces: (right: [CGPoint], left: [CGPoint], top: [CGPoint]),
        color: Color,
        opacities: (Double, Double, Double)
    ) -> some View {
        ZStack {
            face(faces.right, color: color, opacity: opacities.0)
            face(faces.left, color: color, opacity: opacities.1)
            face(faces.top, color: color, opacity: opacities.2)
        }
    }

    private func face(_ points: [CGPoint], color: Color, opacity: Double) -> some View {
        ChartPolygon(points: points)
            .fill(color.opacity(opacity))
            .overlay(ChartPolygon(points: points).stroke(color, style: StrokeStyle(lineWidth: 1, lineJoin: .round)))
    }
}

// MARK: - Rail

/// The rail's ticks with the fisheye, and the thumb ring.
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
            thumb(activeCluster: activeCluster)
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        // Following the thumb: a quick spring. Letting go: back to grey together, 0.38 s.
        .animation(scrub.finger == nil ? .glide(0.38) : .interactiveSpring(duration: 0.25, extraBounce: 0), value: scrub)
        .allowsHitTesting(false)
    }

    private func thumb(activeCluster: Int?) -> some View {
        let y = scrub.finger.map { geometry.thumbY(for: $0) } ?? RailGeometry.top
        return ZStack {
            Circle()
                .fill(PhoneDS.Palette.ink.opacity(0.07))
                .overlay(Circle().stroke(PhoneDS.Palette.ink.opacity(0.3), lineWidth: 1))
            if scrub.pulses > 0 {
                PulseRing(strong: scrub.crossed, color: scrub.crossed ? activeCluster.map { colors[$0] } ?? PhoneDS.Palette.ink : PhoneDS.Palette.ink)
                    .id(scrub.pulses)
            }
        }
        .frame(width: 42, height: 42)
        .position(x: RailGeometry.thumbX, y: y)
        .animation(nil, value: y)
        .opacity(scrub.finger == nil ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: scrub.finger == nil)
    }
}

/// The ring that leaves the thumb when a tick locks: small for a tick, wide and in the
/// category's colour for a new category.
struct PulseRing: View {
    let strong: Bool
    let color: Color
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .stroke(color, lineWidth: strong ? 2.5 : 1)
            .frame(width: 42, height: 42)
            .scaleEffect(expanded ? (strong ? 44.0 / 21 : 31.0 / 21) : 1)
            .opacity(expanded ? 0 : (strong ? 1 : 0.7))
            .onAppear {
                guard !reduceMotion else {
                    expanded = true
                    return
                }
                withAnimation(strong ? .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.4) : .easeOut(duration: 0.26)) {
                    expanded = true
                }
            }
            .allowsHitTesting(false)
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
    /// A tap on segment `index` (rail order).
    var onSelect: (Int) -> Void = { _ in }

    nonisolated static func == (lhs: RingChart, rhs: RingChart) -> Bool {
        lhs.items == rhs.items && lhs.categories == rhs.categories && lhs.selected == rhs.selected
            && lhs.activeCount == rhs.activeCount && lhs.pickedName == rhs.pickedName
            && lhs.pickedAmount == rhs.pickedAmount && lhs.pickedShare == rhs.pickedShare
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
            centre
                .allowsHitTesting(false)
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        .animation(.easeOut(duration: 0.18), value: selected)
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
        let top = MonthsGeometry.y(model.charged, top: scale.top)
        let height = max(0, MonthsGeometry.baseline - top)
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
                        .opacity(dimmed ? 0.3 : 1)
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
