import OboloCore
import SwiftUI

/// Subs: the subscriptions ring, its centre, and a category picked by its arc.
extension HomeScreen {
    func ringChart(_ figures: HomeFigures) -> some View {
        let geometry = RailGeometry(clusters: figures.railClusters)
        let ring = memo.ring(figures)
        return ZStack {
            if figures.railItems.isEmpty {
                emptyChart("Add a subscription to see what each one costs.", figures: figures)
            } else {
                BuildStage(chart: .subscriptions, total: HomeBuild.sweepDuration, isOnScreen: isSeen, settles: settles) { build in
                    RingChart(
                        ring: ring,
                        selected: rail.active,
                        category: arc,
                        activeCount: figures.activeCount,
                        centre: ringCentre(figures),
                        sweep: build.progress(duration: HomeBuild.sweepDuration),
                        onSelect: { hit in
                            switch hit {
                            case .item(let tick): selectTick(tick, figures: figures, geometry: geometry)
                            case .category(let category): selectArc(category, figures: figures)
                            }
                        },
                        onMiss: dismissSelection
                    )
                    .equatable()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(figures.activeCount) active subscriptions")
                    .accessibilityActions {
                        ForEach(ring.arcs.map(\.category), id: \.self) { category in
                            if figures.breakdown.slices.indices.contains(category) {
                                Button(arcSpoken(category, figures: figures)) { selectArc(category, figures: figures) }
                            }
                        }
                    }
                }
                railLayer(figures, geometry: geometry)
            }
        }
    }

    func ringCentre(_ figures: HomeFigures) -> RingChart.Centre? {
        func amount(_ value: Decimal) -> String { HomeText.amount(value, currency: figures.currency, locale: locale) }
        if let arc, figures.breakdown.slices.indices.contains(arc) {
            let slice = figures.breakdown.slices[arc], count = slice.items.count
            return .init(
                name: slice.category.name,
                amount: amount(slice.monthly),
                note: "\(SharePercent.text(slice.share, locale: locale)) of total · \(count) \(count == 1 ? "sub" : "subs")"
            )
        }
        guard let tick = rail.active, figures.railItems.indices.contains(tick) else { return nil }
        let item = figures.railItems[tick]
        return .init(name: item.name, amount: amount(item.monthly), note: "\(SharePercent.text(item.share, locale: locale)) of total")
    }

    /// The category's arc was tapped: it is picked whole, or if it was, no longer.
    func selectArc(_ category: Int, figures: HomeFigures) {
        guard figures.breakdown.slices.indices.contains(category) else { return }
        settles += 1
        guard arc != category else {
            arc = nil
            return
        }
        let before = arc ?? rail.active.flatMap { figures.slabAndPiece(ofTick: $0)?.slab }
        if before == nil {
            haptics.lock()
        } else if before == category {
            haptics.tick()
        } else {
            haptics.cross(share: figures.breakdown.slices[category].share)
        }
        rail = ScrubState()
        arc = category
    }

    /// "Fitness & health, 18,56 euros, 10% of total, 3 subscriptions".
    func arcSpoken(_ category: Int, figures: HomeFigures) -> String {
        let slice = figures.breakdown.slices[category], count = slice.items.count
        return "\(slice.category.name), \(HomeText.spokenAmount(slice.monthly, currency: figures.currency, locale: locale)), "
            + "\(SharePercent.text(slice.share, spoken: true, locale: locale)) of total, \(count) \(count == 1 ? "subscription" : "subscriptions")"
    }
}
