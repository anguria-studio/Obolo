import OboloCore
import SwiftUI

/// Subs: the rail beside the ring, which scrubs through the subscriptions.
extension HomeScreen {
    func railLayer(_ figures: HomeFigures, geometry: RailGeometry) -> some View {
        let colors = figures.breakdown.slices.map { PhoneDS.category($0.category.tint) }
        let strip = RailGeometry.ringStrip
        return ZStack {
            RailTicks(geometry: geometry, colors: colors, scrub: rail, category: arc)
                .equatable()
                .accessibilityHidden(true)
            // Not `Color.clear`, which VoiceOver skips: the strip is the rail's element.
            Rectangle()
                .fill(Color.black.opacity(0.001))
                .contentShape(Rectangle())
                .frame(width: strip.width, height: strip.height)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($railTouching) { _, touching, _ in touching = true }
                        .onChanged { value in
                            railMoved(to: strip.minY + value.location.y, figures: figures, geometry: geometry)
                        }
                )
                .accessibilityElement()
                .accessibilityLabel("Subscriptions")
                .accessibilityValue(railSpoken(figures))
                .accessibilityHint("Swipe up or down to step through your subscriptions.")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 1 : -1
                    let next = min(geometry.count - 1, max(0, (rail.active ?? (step > 0 ? -1 : geometry.count)) + step))
                    guard geometry.rest.indices.contains(next) else { return }
                    selectTick(next, figures: figures, geometry: geometry)
                }
                .accessibilityIdentifier("home-rail")
                .position(x: strip.midX, y: strip.midY)
        }
        .onChange(of: railTouching) { _, touching in
            if !touching { railReleased() }
        }
    }

    /// The thumb moved to `y` (chart space): lock the nearest tick, with the haptic the
    /// move calls for.
    func railMoved(to y: CGFloat, figures: HomeFigures, geometry: RailGeometry) {
        guard let lock = geometry.nearest(to: y) else { return }
        if rail.finger == nil { settles += 1 }
        var next = locking(lock, in: rail, figures: figures, geometry: geometry)
        arc = nil
        next.finger = y
        let overshooting = geometry.isOvershooting(y)
        if overshooting, !rail.overshooting { haptics.edge() }
        next.overshooting = overshooting
        rail = next
    }

    /// A tap (or a VoiceOver step) picked `tick`: the same lock, with no thumb.
    func selectTick(_ tick: Int, figures: HomeFigures, geometry: RailGeometry) {
        guard geometry.rest.indices.contains(tick) else { return }
        settles += 1
        var next = locking(tick, in: rail, figures: figures, geometry: geometry)
        arc = nil
        next.finger = nil
        next.overshooting = false
        rail = next
    }

    /// `state` with `tick` locked, playing the lock's haptic: medium for a new
    /// category (by its share), a selection tick within one.
    func locking(_ tick: Int, in state: ScrubState, figures: HomeFigures, geometry: RailGeometry) -> ScrubState {
        var next = state
        guard tick != state.active else { return next }
        // From a subscription, or from a category picked whole.
        if let previous = state.active.flatMap({ geometry.clusters[at: $0] }) ?? arc {
            let cluster = geometry.clusters[at: tick]
            let crossed = previous != cluster
            if crossed {
                haptics.cross(share: cluster.flatMap { figures.breakdown.slices[at: $0]?.share } ?? 0.5)
            } else {
                haptics.tick()
            }
            next.crossed = crossed
            next.movingBack = state.active.map { tick < $0 } ?? false
        } else {
            haptics.lock()
            next.crossed = true
            next.movingBack = false
        }
        next.active = tick
        return next
    }

    /// The finger left the rail or the ruler, lifted or cancelled: back to rest, whatever
    /// was picked before the scrub. Taps and VoiceOver steps never put a finger down, so
    /// theirs stay.
    func railReleased() {
        if rail.finger != nil { rail = ScrubState() }
        if cube.finger != nil { cube = CubePick() }
    }

    /// "Basic-Fit, Fitness, 14,99 euros, 8% of total".
    func railSpoken(_ figures: HomeFigures) -> String {
        if let arc, figures.breakdown.slices.indices.contains(arc) { return arcSpoken(arc, figures: figures) }
        guard let tick = rail.active, figures.railItems.indices.contains(tick),
              let place = figures.slabAndPiece(ofTick: tick)
        else { return "\(figures.railItems.count) subscriptions, none selected" }
        let slice = figures.breakdown.slices[place.slab]
        let item = figures.railItems[tick]
        let amount = HomeText.spokenAmount(item.monthly, currency: figures.currency, locale: locale)
        return "\(item.name), \(slice.category.name), \(amount), \(SharePercent.text(item.share, spoken: true, locale: locale)) of total"
    }
}
