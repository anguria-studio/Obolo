import OboloCore
import SwiftUI

/// Subs owns the ring taps, the vertical 2D ↔ 3D tilt drag, and the rail scrub.
struct HomeSubsChart: View {
    let figures: HomeFigures
    let ring: RingModel
    let context: HomeChartContext
    var justAdded: [Subscription.ID] = []
    let onSettings: () -> Void

    @State private var drag: ChartDrag?
    @State private var tilt: Double = 0
    @State private var ringFinger = RingFinger()
    @GestureState private var touching = false
    @GestureState private var ringTouching = false
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize

    @MainActor
    private final class RingFinger {
        var touch = ChartTouch()
        var tiltMode: Bool?
        var startTilt: Double = 0
        var overshooting = false

        func reset() {
            touch = ChartTouch()
            tiltMode = nil
            overshooting = false
        }
    }

    private var tick: Int? { context.pick.tick(in: figures.railItems) }
    private var arc: Int? { context.pick.arc(in: figures.breakdown) }
    private var justAddedTicks: Set<Int> {
        guard tick == nil, arc == nil, !justAdded.isEmpty else { return [] }
        let wanted = Set(justAdded)
        return Set(figures.railItems.indices.filter { wanted.contains(figures.railItems[$0].id) })
    }
    private var singleJustAddedTick: Int? { justAddedTicks.count == 1 ? justAddedTicks.first : nil }
    private var multiJustAddedTicks: Set<Int> { justAddedTicks.count > 1 ? justAddedTicks : [] }
    private var displayedTick: Int? { tick ?? singleJustAddedTick }
    /// Vertical tilt yields to ScrollView at accessibility text sizes.
    private var canTilt: Bool { textSize <= .large }

    var body: some View {
        if figures.railItems.isEmpty {
            HomeEmptyChart(text: "Add a subscription to see what each one costs.", figures: figures, onSettings: onSettings)
        } else {
            let geometry = RailGeometry(clusters: figures.railClusters)
            ZStack {
                BuildStage(chart: .subscriptions, total: HomeBuild.sweepDuration, isOnScreen: context.isOnScreen, settles: context.settles) { build in
                    RingChart(
                        ring: ring,
                        selected: displayedTick,
                        category: arc,
                        activeCount: figures.activeCount,
                        centre: ringCentre,
                        sweep: build.progress(duration: HomeBuild.sweepDuration),
                        tilt: tilt,
                        highlighted: multiJustAddedTicks,
                        popIndices: justAddedTicks
                    )
                    .equatable()
                    .overlay {
                        ringSurface(geometry: geometry)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(figures.activeCount) active subscriptions")
                    .accessibilityActions {
                        Button(tilt >= 0.5 ? "Flatten ring" : "Tilt ring to 3D") {
                            toggleTilt()
                        }
                        ForEach(ring.arcs.map(\.category), id: \.self) { category in
                            if let slice = figures.breakdown.slices[at: category] {
                                Button(arcSpoken(slice)) { selectArc(category) }
                            }
                        }
                    }
                }
                railLayer(geometry)
            }
            .onChange(of: touching) { _, isTouching in
                if !isTouching { finishScrub() }
            }
            .onChange(of: ringTouching) { _, isTouching in
                if !isTouching { cancelRingGesture() }
            }
            .onChange(of: context.pick) { _, pick in
                if pick == .none { drag = nil }
            }
            .onDisappear {
                finishScrub()
                ringFinger.reset()
            }
            #if DEBUG
            .onAppear {
                if UserDefaults.standard.bool(forKey: "homeTilt") {
                    tilt = 1
                }
            }
            #endif
        }
    }

    private func ringSurface(geometry: RailGeometry) -> some View {
        Rectangle()
            .fill(Color.black.opacity(0.001))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($ringTouching) { _, isTouching, _ in isTouching = true }
                    .onChanged { value in
                        ringFinger.touch.moved(from: value.startLocation, to: value.location, at: value.time)
                        guard canTilt else { return }
                        let dx = value.translation.width, dy = value.translation.height
                        if ringFinger.tiltMode == nil, ringFinger.touch.exceededTapDrift {
                            let wantsTilt = abs(dy) > abs(dx) * 1.25
                            ringFinger.tiltMode = wantsTilt
                            if wantsTilt {
                                context.send(.settle)
                                ringFinger.startTilt = tilt >= 0.5 ? 1 : 0
                                ringFinger.overshooting = false
                            }
                        }
                        guard ringFinger.tiltMode == true else { return }
                        let next = RingTilt.dragged(from: ringFinger.startTilt, dy: dy)
                        let overshooting = next < 0 || next > 1
                        if overshooting, !ringFinger.overshooting { context.haptics.edge() }
                        ringFinger.overshooting = overshooting
                        tilt = next
                    }
                    .onEnded { value in
                        if ringFinger.tiltMode == true {
                            let target = RingTilt.snapped(
                                from: ringFinger.startTilt,
                                dy: value.translation.height,
                                predictedDy: value.predictedEndTranslation.height
                            )
                            let changed = target != ringFinger.startTilt
                            ringFinger.reset()
                            snapTilt(to: target, changed: changed)
                            return
                        }
                        let point = ringFinger.touch.lifted(from: value.startLocation, to: value.location, at: value.time)
                        ringFinger.reset()
                        if let point {
                            ringTapped(at: point, geometry: geometry)
                        }
                    }
            )
    }

    private func cancelRingGesture() {
        let wasTilting = ringFinger.tiltMode == true
        let start = ringFinger.startTilt
        ringFinger.reset()
        guard wasTilting else { return }
        let target: Double = tilt >= 0.5 ? 1 : 0
        snapTilt(to: target, changed: target != start)
    }

    private func toggleTilt() {
        context.send(.settle)
        snapTilt(to: tilt >= 0.5 ? 0 : 1, changed: true)
    }

    private func snapTilt(to target: Double, changed: Bool) {
        if changed { context.haptics.lock() } else { context.haptics.tick() }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.42, bounce: 0.08)) {
            tilt = target
        }
    }

    private func railLayer(_ geometry: RailGeometry) -> some View {
        let colors = figures.breakdown.slices.map { DesignSystem.category($0.category.tint) }
        let strip = RailGeometry.ringStrip
        return ZStack {
            RailTicks(
                geometry: geometry,
                colors: colors,
                scrub: ScrubState(finger: drag?.finger, active: displayedTick),
                category: arc,
                highlighted: multiJustAddedTicks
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
                        .onChanged { value in railMoved(to: strip.minY + value.location.y, geometry: geometry) }
                )
                .accessibilityElement()
                .accessibilityLabel("Subscriptions")
                .accessibilityValue(railSpoken)
                .accessibilityHint("Swipe up or down to step through your subscriptions.")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 1 : -1
                    let next = min(geometry.count - 1, max(0, (context.currentPick().tick(in: figures.railItems) ?? (step > 0 ? -1 : geometry.count)) + step))
                    selectTick(next, geometry: geometry)
                }
                .accessibilityIdentifier("home-rail")
                .position(x: strip.midX, y: strip.midY)
        }
    }

    private func ringTapped(at point: CGPoint, geometry: RailGeometry) {
        let current = context.currentPick()
        let model = RingHitModel(
            items: ring.items,
            arcs: ring.arcs,
            grown: current.tick(in: figures.railItems) ?? singleJustAddedTick,
            tilt: RingTilt.clamped(tilt),
            heights: ring.heights,
            category: current.arc(in: figures.breakdown),
            highlighted: multiJustAddedTicks
        )
        switch model.hit(point) {
        case .item(let index): selectTick(index, geometry: geometry)
        case .category(let index): selectArc(index)
        case nil: context.send(.dismiss)
        }
    }

    private func railMoved(to y: CGFloat, geometry: RailGeometry) {
        guard let index = geometry.nearest(to: y) else { return }
        if drag == nil { context.send(.settle) }
        lock(index, geometry: geometry)
        let overshooting = geometry.isOvershooting(y)
        if overshooting, drag?.overshooting != true { context.haptics.edge() }
        drag = ChartDrag(finger: y, overshooting: overshooting)
    }

    private func finishScrub() {
        guard drag != nil else { return }
        drag = nil
        context.send(.pick(.none))
    }

    private func selectTick(_ index: Int, geometry: RailGeometry) {
        guard geometry.rest.indices.contains(index) else { return }
        context.send(.settle)
        drag = nil
        lock(index, geometry: geometry)
    }

    /// The haptic is stronger for a new category and a selection tick within one.
    private func lock(_ index: Int, geometry: RailGeometry) {
        guard let item = figures.railItems[at: index] else { return }
        let current = context.currentPick()
        let previousTick = current.tick(in: figures.railItems)
        guard index != previousTick else { return }
        if let previous = previousTick.flatMap({ geometry.clusters[at: $0] }) ?? current.arc(in: figures.breakdown) {
            let cluster = geometry.clusters[at: index]
            if previous != cluster {
                context.haptics.cross(share: cluster.flatMap { figures.breakdown.slices[at: $0]?.share } ?? 0.5)
            } else {
                context.haptics.tick()
            }
        } else {
            context.haptics.lock()
        }
        context.send(.pick(.subscription(item.id), movingBack: previousTick.map { index < $0 } ?? false))
    }

    private func selectArc(_ index: Int) {
        guard let slice = figures.breakdown.slices[at: index] else { return }
        context.send(.settle)
        drag = nil
        let current = context.currentPick()
        guard current.arc(in: figures.breakdown) != index else {
            context.send(.pick(.none))
            return
        }
        let before = current.arc(in: figures.breakdown) ?? current.tick(in: figures.railItems).flatMap { figures.slabAndPiece(ofTick: $0)?.slab }
        if before == nil {
            context.haptics.lock()
        } else if before == index {
            context.haptics.tick()
        } else {
            context.haptics.cross(share: slice.share)
        }
        context.send(.pick(.arc(slice.id)))
    }

    private var ringCentre: RingChart.Centre? {
        func amount(_ value: Decimal) -> String { HomeText.amount(value, currency: figures.currency, locale: locale) }
        if let arc, let slice = figures.breakdown.slices[at: arc] {
            let count = slice.items.count
            return .init(
                name: slice.category.name,
                amount: amount(slice.monthly),
                note: "\(SharePercent.text(slice.share, locale: locale)) of total · \(count) \(count == 1 ? "sub" : "subs")"
            )
        }
        if let tick, let item = figures.railItems[at: tick] {
            return .init(name: item.name, amount: amount(item.monthly), note: "\(SharePercent.text(item.share, locale: locale)) of total")
        }
        if let single = singleJustAddedTick, let item = figures.railItems[at: single] {
            return .init(name: item.name, amount: amount(item.monthly), note: "✓ Added", isPositive: true)
        }
        guard !multiJustAddedTicks.isEmpty else { return nil }
        let addedMonthly = multiJustAddedTicks.compactMap { figures.railItems[at: $0]?.monthly }.reduce(Decimal.zero, +)
        let monthlyText = addedMonthly > 0 ? "\(amount(addedMonthly)) / mo" : ""
        return .init(
            name: "\(multiJustAddedTicks.count) added",
            amount: monthlyText,
            note: "",
            isPositive: true,
            isBatchAdded: true
        )
    }

    private var railSpoken: String {
        if let arc, let slice = figures.breakdown.slices[at: arc] { return arcSpoken(slice) }
        guard let tick, let item = figures.railItems[at: tick],
              let place = figures.slabAndPiece(ofTick: tick)
        else { return "\(figures.railItems.count) subscriptions, none selected" }
        let slice = figures.breakdown.slices[place.slab]
        let amount = HomeText.spokenAmount(item.monthly, currency: figures.currency, locale: locale)
        return "\(item.name), \(slice.category.name), \(amount), \(SharePercent.text(item.share, spoken: true, locale: locale)) of total"
    }

    private func arcSpoken(_ slice: HomeBreakdown.Slice) -> String {
        let count = slice.items.count
        return "\(slice.category.name), \(HomeText.spokenAmount(slice.monthly, currency: figures.currency, locale: locale)), "
            + "\(SharePercent.text(slice.share, spoken: true, locale: locale)) of total, \(count) \(count == 1 ? "subscription" : "subscriptions")"
    }
}
