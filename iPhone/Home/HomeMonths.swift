import OboloCore
import SwiftUI

/// Months: the year's columns, scrubbed sideways, and a flick to another year.
extension HomeScreen {
    func monthsChart(_ figures: HomeFigures, monthsYear: MonthsYear) -> some View {
        let active = months.active.flatMap { monthsYear.columns.indices.contains($0) ? monthsYear.columns[$0] : nil }
        let years = MonthsYear.years(ledger: model.ledger)
        let tops = monthTops(figures, monthsYear: monthsYear)
        // Counted from the shown year's January.
        let currentIndex = (calendar.component(.year, from: figures.today) - monthsYear.year) * 12
            + SharedMonth.index(of: figures.today, calendar: calendar)
        return ZStack {
            BuildStage(
                chart: .months,
                total: HomeBuild.monthsTotal(columns: monthsYear.columns.count, currentIndex: currentIndex),
                isOnScreen: isSeen,
                settles: settles
            ) { build in
                MonthsChart(
                    columns: memo.columns(monthsYear, calendar: calendar),
                    year: monthsYear.year,
                    average: NSDecimalNumber(decimal: figures.average).doubleValue,
                    averageText: figures.average.formatted(.number.locale(locale).precision(.fractionLength(2))),
                    activeText: active.map { $0.charged.formatted(.number.locale(locale).precision(.fractionLength(2))) } ?? "",
                    scrub: months,
                    reduceMotion: reduceMotion,
                    build: build,
                    currentIndex: currentIndex
                )
                .equatable()
                .id(monthsYear.year)
                .transition(.opacity)
                .accessibilityHidden(true)
            }

            Rectangle()
                .fill(Color.black.opacity(0.001))
                // Only the columns, letters and footer: anything else falls through to a
                // swipe between charts, or to the tap that dismisses.
                .contentShape(ChartRects(rects: MonthsGeometry.hitRects(tops: tops)))
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($monthsTouching) { _, touching, _ in touching = true }
                        .onChanged { value in monthsChanged(value) }
                        .onEnded { value in monthsEnded(value, years: years) }
                )
                .accessibilityElement()
                .accessibilityLabel("Months of \(String(monthsYear.year))")
                .accessibilityValue(monthsSpoken(monthsYear, figures: figures))
                .accessibilityHint("Swipe up or down to step through the months.")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 1 : -1
                    let next = min(11, max(0, (months.active ?? (step > 0 ? -1 : 12)) + step))
                    selectMonth(next)
                }
                .accessibilityAction(named: "Previous year") { page(-1, years: years, keeping: SharedMonth.index(of: sharedMonth, calendar: calendar)) }
                .accessibilityAction(named: "Next year") { page(1, years: years, keeping: SharedMonth.index(of: sharedMonth, calendar: calendar)) }
                .accessibilityIdentifier("home-months")
        }
        .animation(.easeOut(duration: 0.25), value: monthsYear.year)
        .onChange(of: monthsTouching) { _, touching in
            if !touching { monthsLifted() }
        }
    }

    /// Each month's column top, for the one hit test (`MonthsGeometry.hitRects`).
    func monthTops(_ figures: HomeFigures, monthsYear: MonthsYear) -> [CGFloat?] {
        MonthsChart.tops(memo.columns(monthsYear, calendar: calendar), average: NSDecimalNumber(decimal: figures.average).doubleValue)
    }

    /// A touch on a column (or its letter or footer) locks it at once and scrubs as it
    /// moves.
    func monthsChanged(_ value: DragGesture.Value) {
        // A new touch starts at zero; a cancelled one never reached `onEnded`, so its
        // state must not leak into the next.
        if monthsTouch == nil || value.translation == .zero {
            settles += 1
            monthsTouch = MonthsTouch(startMonth: SharedMonth.index(of: sharedMonth, calendar: calendar), startTime: value.time)
        }
        monthsMoved(to: value.location.x)
    }

    func monthsEnded(_ value: DragGesture.Value, years: ClosedRange<Int>) {
        guard let touch = monthsTouch else { return }
        monthsTouch = nil
        monthsReleased(value, years: years, startMonth: touch.startMonth, startTime: touch.startTime)
    }

    /// The finger left the columns, lifted or cancelled: the month stays, the thumb goes.
    func monthsLifted() {
        monthsTouch = nil
        months.finger = nil
        months.overshooting = false
    }

    /// A tap or a VoiceOver step picked column `index`.
    func selectMonth(_ index: Int, plays: Bool = true) {
        settles += 1
        monthsMoved(to: MonthsGeometry.columnCentre(index), plays: plays)
        months.finger = nil
        months.overshooting = false
    }

    /// The thumb moved to `x` along the year: lock its column, which becomes the shared
    /// month.
    func monthsMoved(to x: CGFloat, plays: Bool = true) {
        let column = MonthsGeometry.column(at: x)
        var next = months
        next.finger = x
        let year = calendar.component(.year, from: sharedMonth)
        setMonth(SharedMonth.month(year: year, index: column, calendar: calendar))
        if column != months.active {
            if let previous = months.active {
                if plays { haptics.tick() }
                next.movingBack = column < previous
            } else {
                if plays { haptics.lock() }
                next.movingBack = false
            }
            next.crossed = true
            next.active = column
        }
        let overshooting = x < MonthsGeometry.left || x > MonthsGeometry.right
        if overshooting, !months.overshooting { haptics.edge() }
        next.overshooting = overshooting
        months = next
    }

    /// Letting go: the month stays selected. A quick sideways flick instead pages to
    /// the year before (finger moving right, as if pulling the timeline back) or after,
    /// keeping the month the touch started on.
    func monthsReleased(_ value: DragGesture.Value, years: ClosedRange<Int>, startMonth: Int, startTime: Date) {
        let moved = value.translation.width
        let flick = value.predictedEndTranslation.width - moved
        months.finger = nil
        months.overshooting = false
        // A flick is fast: by its momentum, its release speed, or a long way covered
        // in under a third of a second.
        let quick = abs(moved) > 100 && value.time.timeIntervalSince(startTime) < 0.3
        let isFlick = abs(flick) > 120 || abs(value.velocity.width) > 500 || quick
        guard abs(moved) > 30, isFlick, abs(moved) > abs(value.translation.height) else { return }
        page(moved > 0 ? -1 : 1, years: years, keeping: startMonth)
    }

    /// Another year, the same month: November 2026 pages to November 2025, lit, so the
    /// pill always names the lit column.
    func page(_ step: Int, years: ClosedRange<Int>, keeping index: Int) {
        let next = calendar.component(.year, from: sharedMonth) + step
        guard years.contains(next) else {
            haptics.edge()
            return
        }
        haptics.lock()
        setMonth(SharedMonth.month(year: next, index: index, calendar: calendar))
        months = ScrubState(active: index, crossed: true, movingBack: step < 0)
    }

    func monthsSpoken(_ year: MonthsYear, figures: HomeFigures) -> String {
        guard let index = months.active, year.columns.indices.contains(index) else { return "None selected" }
        let column = year.columns[index]
        var text = "\(HomeText.monthAndYear(column.start, calendar: calendar, locale: locale)), "
            + "\(HomeText.spokenAmount(column.charged, currency: figures.currency, locale: locale)), "
            + "\(column.count) \(HomeText.payments(column.count))"
        if column.isPeak { text += ", well above average" }
        if let largest = column.largest {
            text += ", biggest \(largest.name), \(HomeText.spokenAmount(largest.amount, currency: figures.currency, locale: locale))"
        }
        return text
    }
}

/// A touch on the Months chart.
struct MonthsTouch {
    /// The shared month's place when the touch began, which a year flick keeps.
    let startMonth: Int
    /// When the touch began, to tell a flick from a scrub.
    let startTime: Date
}
