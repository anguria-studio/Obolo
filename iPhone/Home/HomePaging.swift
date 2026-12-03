import OboloCore
import SwiftUI

/// A sideways swipe between the three charts.
extension HomeScreen {
    static let space = "home"

    /// A sideways swipe on Home moves between Subs, Category and Months. It leaves alone
    /// the drags that belong to a chart: the rail, the ruler, and the Months columns.
    var chartSwipe: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .named(Self.space))
            .updating($chartSwiping) { _, isSwiping, _ in isSwiping = true }
            .onChanged { value in
                if swipeMode == nil {
                    let dx = value.translation.width, dy = value.translation.height
                    swipeMode = abs(dx) > abs(dy) * 1.3 && swipeAllowed(from: value.startLocation)
                    if swipeMode == true { settles += 1 }
                }
                guard swipeMode == true else { return }
                let charts = HomeChart.allCases
                let index = charts.firstIndex(of: chart) ?? 0
                var dx = value.translation.width
                // Nothing further that way: the chart only gives a little.
                if (dx > 0 && index == 0) || (dx < 0 && index == charts.count - 1) { dx *= 0.3 }
                swipe = reduceMotion ? 0 : dx
            }
            .onEnded { value in
                defer { swipeMode = nil }
                guard swipeMode == true else { return }
                let charts = HomeChart.allCases
                let index = charts.firstIndex(of: chart) ?? 0
                let dx = value.translation.width, predicted = value.predictedEndTranslation.width
                let step = dx < -60 || predicted < -160 ? 1 : dx > 60 || predicted > 160 ? -1 : 0
                if step != 0, charts.indices.contains(index + step) {
                    haptics.tick()
                    go(to: charts[index + step])
                } else {
                    resetChartSwipe()
                }
            }
    }

    func resetChartSwipe() {
        swipeMode = nil
        withAnimation(.spring(duration: 0.35, bounce: 0.1)) { swipe = 0 }
    }

    /// Whether a swipe starting at `point` (screen space) may page charts: not from what
    /// the chart itself owns, the Months columns down through their footer or the rail's or
    /// the ruler's strip, by the same hit tests their gestures use.
    func swipeAllowed(from point: CGPoint) -> Bool {
        let point = ChartSpace.point(at: point, in: chartFrame)
        switch chart {
        case .months:
            let figures = memo.figures(model.ledger, month: pickedMonth)
            let year = memo.year(model.ledger, year: calendar.component(.year, from: figures.month))
            return MonthsGeometry.columnHit(x: point.x, y: point.y, tops: monthTops(year)) == nil
        case .category:
            return !RulerGeometry.strip.contains(point)
        case .subs:
            return !RailGeometry.ringStrip.contains(point)
        }
    }

    /// Shows `next`, sliding in from the side it lies on. The direction is set first so
    /// the outgoing chart leaves the right way.
    func go(to next: HomeChart) {
        guard next != chart else { return }
        settles += 1
        let charts = HomeChart.allCases
        pageForward = (charts.firstIndex(of: next) ?? 0) > (charts.firstIndex(of: chart) ?? 0)
        Task { @MainActor in
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .glide(0.38)) {
                chart = next
                swipe = 0
            }
        }
    }
}
