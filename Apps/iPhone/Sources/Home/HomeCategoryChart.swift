import OboloCore
import SwiftUI

/// Category owns the cube taps and the ruler scrub.
struct HomeCategoryChart: View {
    let figures: HomeFigures
    let slabs: [SlabModel]
    let ruler: RulerGeometry
    let context: HomeChartContext
    let onSettings: () -> Void

    @State private var drag: ChartDrag?
    @State private var beats = RulerBeats(crossings: [])
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    private var picked: (slab: Int, piece: Int?)? { context.pick.category(in: figures.breakdown) }

    var body: some View {
        if slabs.isEmpty {
            HomeEmptyChart(text: "Add a subscription to see where the money goes.", figures: figures, onSettings: onSettings)
        } else {
            BuildStage(chart: .category, total: HomeBuild.categoryTotal(slabs: slabs.count), isOnScreen: context.isOnScreen, settles: context.settles) { build in
                CubeChart(
                    slabs: slabs, hot: picked?.slab, piece: picked?.piece, reduceMotion: reduceMotion,
                    isLight: colorScheme == .light, build: build
                )
                    .equatable()
                    .overlay {
                        ChartTap(onTap: cubeTapped)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(cubeSummary)
                rulerLayer(fade: slabs.indices.map {
                    // Each slab's ticks come in with it.
                    build.progress(delay: HomeBuild.slabDelay($0), duration: HomeBuild.slabDuration)
                })
            }
            .onChange(of: touching) { _, isTouching in
                if !isTouching { finishScrub() }
            }
            .onChange(of: context.pick) { _, pick in
                if pick == .none { drag = nil }
            }
            .onChange(of: ruler) { _, ruler in
                if drag != nil { beats = RulerBeats(crossings: ruler.crossings) }
            }
            .onDisappear(perform: finishScrub)
        }
    }

    private func rulerLayer(fade: [Double]) -> some View {
        let colors = figures.breakdown.slices.map { DesignSystem.category($0.category.tint) }
        let strip = RulerGeometry.strip
        return ZStack {
            RulerTicks(
                ruler: ruler, colors: colors, scrub: ScrubState(finger: drag?.finger, active: picked?.slab),
                reduceMotion: reduceMotion, fade: fade
            )
            .equatable()
            .accessibilityHidden(true)
            Rectangle()
                .fill(Color.black.opacity(0.001))
                .contentShape(Rectangle())
                .frame(width: strip.width, height: strip.height)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($touching) { _, isTouching, _ in isTouching = true }
                        .onChanged { value in rulerMoved(to: strip.minY + value.location.y, at: value.time) }
                )
                .accessibilityElement()
                .accessibilityLabel("Categories")
                .accessibilityValue(rulerSpoken)
                .accessibilityHint("Swipe up or down to step through your categories.")
                .accessibilityAdjustableAction { direction in
                    // Down the stack, as down the rail.
                    let count = slabs.count
                    let slab = context.currentPick().category(in: figures.breakdown)?.slab
                    let next = direction == .increment ? (slab ?? count) - 1 : (slab ?? -1) + 1
                    selectCategory(min(count - 1, max(0, next)), piece: nil)
                }
                .accessibilityIdentifier("home-rail")
                .position(x: strip.midX, y: strip.midY)
        }
    }

    private func cubeTapped(_ point: CGPoint) {
        let open = context.currentPick().category(in: figures.breakdown)?.slab
        let hits = CubeHitModel(
            drawn: slabs.map { ($0.z0, $0.z1) },
            open: open,
            pieces: open.flatMap { slabs[at: $0] }?.pieces.map { ($0.u0, $0.u1) } ?? [],
            parted: !reduceMotion
        )
        if let hit = hits.hit(point) {
            selectCategory(hit.slab, piece: hit.piece)
        } else {
            context.send(.dismiss)
        }
    }

    private func rulerMoved(to y: CGFloat, at time: Date) {
        guard let slab = ruler.slab(at: y) else { return }
        if drag == nil {
            context.send(.settle)
            beats = RulerBeats(crossings: ruler.crossings)
        }
        let previous = context.currentPick().category(in: figures.breakdown)?.slab
        if beats.moved(to: y, at: time.timeIntervalSinceReferenceDate, crossed: slab != previous) {
            context.haptics.tick()
        }
        pickCategory(slab, piece: nil, previous: previous)
        let overshooting = RulerGeometry.overshoot(y) != 0
        if overshooting, drag?.overshooting != true { context.haptics.edge() }
        drag = ChartDrag(finger: y, overshooting: overshooting)
    }

    private func finishScrub() {
        guard drag != nil else { return }
        drag = nil
        context.send(.pick(.none))
    }

    private func selectCategory(_ slab: Int, piece: Int?) {
        guard slabs.indices.contains(slab) else { return }
        context.send(.settle)
        drag = nil
        let previous = context.currentPick().category(in: figures.breakdown)
        if let piece, previous?.slab == slab {
            context.haptics.tick()
            pickCategory(slab, piece: previous?.piece == piece ? nil : piece, previous: previous?.slab)
        } else {
            pickCategory(slab, piece: nil, previous: previous?.slab)
        }
    }

    private func pickCategory(_ slab: Int, piece: Int?, previous: Int?) {
        guard let slice = figures.breakdown.slices[at: slab] else { return }
        if previous != slab {
            if previous == nil { context.haptics.lock() } else { context.haptics.cross(share: slice.share) }
        }
        let selected = HomePick.category(slice.id, piece: piece.flatMap { HomePick.Piece($0, in: slice) })
        let movingBack = previous == slab ? nil : previous.map { slab > $0 } ?? false
        context.send(.pick(selected, movingBack: movingBack))
    }

    private var rulerSpoken: String {
        let count = slabs.count
        guard let slab = picked?.slab, let slice = figures.breakdown.slices[at: slab] else {
            return "\(count) \(count == 1 ? "category" : "categories"), none selected"
        }
        return categorySpoken(slice, piece: picked?.piece, currency: figures.currency, locale: locale)
    }

    private var cubeSummary: String {
        let parts = figures.breakdown.slices.map { "\($0.category.name) \(SharePercent.text($0.share, spoken: true, locale: locale))" }
        return "Monthly average by category: " + parts.joined(separator: ", ")
    }
}
