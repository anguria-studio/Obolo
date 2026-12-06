import OboloCore
import SwiftUI

/// Months owns the column scrub and the flick between years.
struct HomeMonthsChart: View {
    struct Plot {
        let year: MonthsYear
        let columns: [MonthsChart.ColumnModel]
        let average: Double
        let hitRects: [CGRect]

        init(year: MonthsYear, calendar: Calendar) {
            self.year = year
            columns = MonthsChart.columns(year, calendar: calendar)
            average = NSDecimalNumber(decimal: year.average).doubleValue
            hitRects = MonthsGeometry.hitRects(tops: MonthsChart.tops(columns, average: average))
        }
    }

    let figures: HomeFigures
    let plot: Plot
    let years: ClosedRange<Int>
    let context: HomeChartContext

    @State private var overshooting = false
    @State private var touch: Touch?
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    private struct Touch {
        let startMonth: Int
        let startTime: Date
    }

    private var sharedMonth: SharedMonth {
        if case .month(let month) = context.currentPick() { return month }
        return SharedMonth(figures.month, calendar: figures.calendar)
    }

    private func activeIndex(for pick: HomePick) -> Int? {
        guard case .month(let month) = pick else { return nil }
        return plot.year.columnIndex(for: month)
    }

    var body: some View {
        let year = plot.year
        let active = activeIndex(for: context.pick)
        let column = active.flatMap { year.columns[at: $0] }
        let currentIndex = (figures.calendar.component(.year, from: figures.today) - year.year) * MonthsGeometry.columns
            + SharedMonth.index(of: figures.today, calendar: figures.calendar)
        return ZStack {
            BuildStage(
                chart: .months,
                total: HomeBuild.monthsTotal(columns: year.columns.count, currentIndex: currentIndex),
                isOnScreen: context.isOnScreen,
                settles: context.settles
            ) { build in
                MonthsChart(
                    columns: plot.columns,
                    year: year.year,
                    average: plot.average,
                    averageText: year.average.formatted(.number.locale(locale).precision(.fractionLength(2))),
                    activeText: column.map { $0.charged.formatted(.number.locale(locale).precision(.fractionLength(2))) } ?? "",
                    selected: active,
                    isScrubbing: touch != nil,
                    reduceMotion: reduceMotion,
                    build: build,
                    currentIndex: currentIndex
                )
                .equatable()
                .id(year.year)
                .transition(.opacity)
                .accessibilityHidden(true)
            }

            Rectangle()
                .fill(Color.black.opacity(0.001))
                .contentShape(ChartRects(rects: plot.hitRects))
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($touching) { _, isTouching, _ in isTouching = true }
                        .onChanged(monthsChanged)
                        .onEnded(monthsEnded)
                )
                .accessibilityElement()
                .accessibilityLabel("Months of \(String(year.year))")
                .accessibilityValue(monthsSpoken(column))
                .accessibilityHint("Swipe up or down to step through the months.")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 1 : -1
                    let current = activeIndex(for: context.currentPick()) ?? (step > 0 ? -1 : year.columns.count)
                    let next = min(year.columns.count - 1, max(0, current + step))
                    context.send(.settle)
                    finishScrub()
                    selectMonth(next, year: year.year)
                }
                .accessibilityAction(named: "Previous year") { accessiblePage(-1) }
                .accessibilityAction(named: "Next year") { accessiblePage(1) }
                .accessibilityIdentifier("home-months")
        }
        .animation(.easeOut(duration: 0.25), value: year.year)
        .onChange(of: touching) { _, isTouching in
            if !isTouching { finishScrub() }
        }
        .onChange(of: context.pick) { _, pick in
            if pick == .none { finishScrub() }
        }
        .onDisappear(perform: finishScrub)
    }

    private func monthsChanged(_ value: DragGesture.Value) {
        if touch == nil {
            context.send(.settle)
            touch = Touch(startMonth: sharedMonth.index, startTime: value.time)
        }
        selectMonth(MonthsGeometry.column(at: value.location.x), year: plot.year.year)
        let pastEdge = value.location.x < MonthsGeometry.left || value.location.x > MonthsGeometry.right
        if pastEdge, !overshooting { context.haptics.edge() }
        overshooting = pastEdge
    }

    /// The month stays lit. A fast release instead pages a year and keeps the month
    /// that was shared when the touch began.
    private func monthsEnded(_ value: DragGesture.Value) {
        guard let touch else { return }
        finishScrub()
        let moved = value.translation.width
        let flick = value.predictedEndTranslation.width - moved
        let quick = abs(moved) > 100 && value.time.timeIntervalSince(touch.startTime) < 0.3
        let isFlick = abs(flick) > 120 || abs(value.velocity.width) > 500 || quick
        guard abs(moved) > 30, isFlick, abs(moved) > abs(value.translation.height) else { return }
        page(moved > 0 ? -1 : 1, keeping: touch.startMonth)
    }

    private func finishScrub() {
        touch = nil
        overshooting = false
    }

    private func selectMonth(_ index: Int, year: Int) {
        let previous = activeIndex(for: context.currentPick())
        if index != previous {
            if previous == nil { context.haptics.lock() } else { context.haptics.tick() }
        }
        let month = SharedMonth(year: year, index: index)
        context.send(.pick(.month(month), movingBack: previous == index ? nil : previous.map { index < $0 } ?? false))
    }

    private func accessiblePage(_ step: Int) {
        context.send(.settle)
        finishScrub()
        page(step, keeping: sharedMonth.index)
    }

    private func page(_ step: Int, keeping index: Int) {
        let next = plot.year.year + step
        guard years.contains(next) else {
            context.haptics.edge()
            return
        }
        context.haptics.lock()
        context.send(.pick(.month(SharedMonth(year: next, index: index)), movingBack: step < 0))
    }

    private func monthsSpoken(_ column: MonthsYear.Column?) -> String {
        guard let column else { return "None selected" }
        var text = "\(HomeText.monthAndYear(column.start, calendar: figures.calendar, locale: locale)), "
            + "\(HomeText.spokenAmount(column.charged, currency: figures.currency, locale: locale)), "
            + "\(column.count) \(HomeText.payments(column.count))"
        if column.isPeak { text += ", well above average" }
        if let largest = column.largest {
            text += ", biggest \(largest.name), \(HomeText.spokenAmount(largest.amount, currency: figures.currency, locale: locale))"
        }
        return text
    }
}
