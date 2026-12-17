import OboloCore
import SwiftUI

/// Months owns the column scrub and the year buttons under the letters. A drag only
/// scrubs months: years change with the buttons alone, and show the year at rest.
struct HomeMonthsChart: View {
    struct Plot {
        let year: MonthsYear
        let columns: [MonthsChart.ColumnModel]
        let average: Double
        /// The axis's maximum, across every year the buttons reach.
        let axisMaximum: Double
        let hitRects: [CGRect]

        init(year: MonthsYear, axisMaximum: Decimal, calendar: Calendar) {
            self.year = year
            columns = MonthsChart.columns(year, calendar: calendar)
            average = NSDecimalNumber(decimal: year.average).doubleValue
            self.axisMaximum = NSDecimalNumber(decimal: axisMaximum).doubleValue
            hitRects = MonthsGeometry.hitRects(tops: MonthsChart.tops(columns, axisMaximum: self.axisMaximum))
        }
    }

    let figures: HomeFigures
    let plot: Plot
    let years: ClosedRange<Int>
    let context: HomeChartContext

    @State private var isScrubbing = false
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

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
                    axisMaximum: plot.axisMaximum,
                    activeText: column.map { $0.charged.formatted(.number.locale(locale).precision(.fractionLength(2))) } ?? "",
                    selected: active,
                    isScrubbing: isScrubbing,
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
                .accessibilityIdentifier("home-months")

            MonthsYearRow(
                year: year.year,
                hasPrevious: hasYear(-1),
                hasNext: hasYear(1),
                onStep: step
            )
            .frame(width: MonthsGeometry.yearRow.width, height: MonthsGeometry.yearRow.height)
            .position(x: MonthsGeometry.yearRow.midX, y: MonthsGeometry.yearRow.midY)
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

    /// Past the first or last column the drag holds that month: it never pages a year.
    private func monthsChanged(_ value: DragGesture.Value) {
        if !isScrubbing {
            context.send(.settle)
            isScrubbing = true
        }
        selectMonth(MonthsGeometry.column(at: value.location.x), year: plot.year.year)
    }

    /// The month stays lit, however fast the finger left.
    private func monthsEnded(_: DragGesture.Value) {
        finishScrub()
    }

    private func finishScrub() {
        isScrubbing = false
    }

    private func selectMonth(_ index: Int, year: Int) {
        let previous = activeIndex(for: context.currentPick())
        if index != previous {
            if previous == nil { context.haptics.lock() } else { context.haptics.tick() }
        }
        let month = SharedMonth(year: year, index: index)
        context.send(.pick(.month(month), movingBack: previous == index ? nil : previous.map { index < $0 } ?? false))
    }

    /// Back as far as the first year with payments; forward to next year's forecast.
    private func hasYear(_ step: Int) -> Bool {
        MonthsShownYear.canStep(step, from: plot.year.year, years: years)
    }

    /// A year button: that year at rest, with no month lit.
    private func step(_ step: Int) {
        guard hasYear(step) else { return }
        finishScrub()
        context.haptics.tick()
        context.send(.year(plot.year.year + step))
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

/// The row under the month letters: "‹ 2025" at the left edge, the shown year in the
/// middle, "2027 ›" at the right edge. A pill hugs its label; its touch area is 44 pt.
struct MonthsYearRow: View {
    let year: Int
    let hasPrevious: Bool
    let hasNext: Bool
    let onStep: (Int) -> Void

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                pill(-1, isOn: hasPrevious)
                Spacer(minLength: 8)
                pill(1, isOn: hasNext)
            }
            Text(verbatim: String(year))
                .font(DesignSystem.font(.monoMedium, 12))
                .foregroundStyle(DesignSystem.Palette.ink)
                .fixedSize()
                .accessibilityHidden(true)
        }
        .lineLimit(1)
        .dynamicTypeSize(...TextScale.chartCap)
        // Between and around the pills is still the row: a tap there keeps the pick.
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private func pill(_ step: Int, isOn: Bool) -> some View {
        let target = String(year + step)
        let isBack = step < 0
        let color = isOn ? DesignSystem.Palette.ink : DesignSystem.Palette.inkDisabled
        return Button { onStep(step) } label: {
            HStack(spacing: 4) {
                if isBack { chevron(isBack) }
                Text(verbatim: target)
                    .font(DesignSystem.font(.monoMedium, 11))
                    .tracking(11 * 0.08)
                if !isBack { chevron(isBack) }
            }
            .foregroundStyle(color)
            .padding(.leading, isBack ? 8 : 12)
            .padding(.trailing, isBack ? 12 : 8)
            .frame(height: MonthsGeometry.yearPillHeight)
            .overlay(
                RoundedRectangle(cornerRadius: MonthsGeometry.yearPillHeight / 2)
                    .strokeBorder(isOn ? DesignSystem.Palette.lineStrong : DesignSystem.Palette.line, lineWidth: 1)
            )
            .frame(height: MonthsGeometry.minimumHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isOn)
        .accessibilityLabel(Text(verbatim: "\(isBack ? "Previous year" : "Next year"), \(target)"))
        .accessibilityIdentifier(isBack ? "home-months-previous-year" : "home-months-next-year")
    }

    private func chevron(_ isBack: Bool) -> some View {
        Image(systemName: isBack ? "chevron.left" : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .accessibilityHidden(true)
    }
}
