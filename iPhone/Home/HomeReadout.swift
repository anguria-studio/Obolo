import OboloCore
import SwiftUI

/// The readout over the chart: what is picked, or the month's average.
extension HomeScreen {
    func readout(_ figures: HomeFigures, monthsYear: MonthsYear) -> ReadoutContent {
        let currency = figures.currency
        if chart == .category, let slab = cube.slab, figures.breakdown.slices.indices.contains(slab) {
            let slice = figures.breakdown.slices[slab]
            let words = slice.line(piece: cube.piece, currency: currency, locale: locale)
            var line = [ReadoutContent.Segment(text: words.name, color: PhoneDS.Palette.ink, yields: true)]
            if !words.rest.isEmpty { line.append(.init(text: words.rest, color: PhoneDS.Palette.ink)) }
            return ReadoutContent(
                label: .plain(slice.category.name),
                labelKey: "category-\(slice.id)",
                category: .init(
                    color: PhoneDS.category(slice.category.tint),
                    name: slice.category.name,
                    share: SharePercent.text(slice.share, locale: locale)
                ),
                amount: slice.monthly,
                currency: currency,
                line: line,
                lineKey: "\(slice.id)-\(cube.piece ?? -1)",
                accessibilityText: categorySpoken(figures) ?? ""
            )
        }
        if chart == .months, let index = months.active, monthsYear.columns.indices.contains(index) {
            let column = monthsYear.columns[index]
            let name = HomeText.monthAndYear(column.start, calendar: calendar, locale: locale)
            var line: [ReadoutContent.Segment]
            if column.isBeforeRecord {
                line = [.init(text: "No record this far back", color: PhoneDS.Palette.inkMuted)]
            } else if let largest = column.largest {
                line = [
                    .init(text: "↳ \(largest.name)", color: PhoneDS.Palette.ink, yields: true),
                    .init(text: " · \(HomeText.amount(largest.amount, currency: currency, locale: locale))", color: PhoneDS.Palette.ink),
                ]
                if monthsYear.average > 0 {
                    line.append(.init(text: "· \(HomeText.signedWhole(column.charged - monthsYear.average, currency: currency, locale: locale)) vs avg", color: PhoneDS.Palette.inkMuted, gap: 10))
                }
            } else {
                line = [.init(text: "No payments", color: PhoneDS.Palette.inkMuted)]
            }
            return ReadoutContent(
                label: .month(name: name, detail: "\(column.count) \(HomeText.payments(column.count))"),
                labelKey: "month-\(column.start.timeIntervalSinceReferenceDate)",
                amount: column.charged,
                currency: currency,
                line: line,
                lineKey: "month-\(column.start.timeIntervalSinceReferenceDate)",
                accessibilityText: "\(name), \(column.count) \(HomeText.payments(column.count)), \(HomeText.spokenAmount(column.charged, currency: currency, locale: locale))."
            )
        }
        if chart == .months {
            return ReadoutContent(
                label: .plain("Per month · average"),
                labelKey: "rest",
                amount: monthsYear.average,
                currency: currency,
                line: [],
                lineKey: "months-rest",
                accessibilityText: "Per month, average, \(HomeText.spokenAmount(monthsYear.average, currency: currency, locale: locale))."
            )
        }
        var line: [ReadoutContent.Segment] = []
        var spoken = "Per month, average, \(HomeText.spokenAmount(figures.average, currency: currency, locale: locale))."
        if let change = figures.change {
            let up = change > 0
            let since = HomeText.monthName(figures.previousMonth, calendar: calendar, locale: locale)
            let color = up ? PhoneDS.Palette.danger : PhoneDS.Palette.positive
            line.append(.init(text: "\(up ? "↑" : "↓") \(HomeText.amount(abs(change), currency: currency, locale: locale))", color: color))
            line.append(.init(text: " since \(since)", color: color, yields: true))
            spoken += " \(up ? "Up" : "Down") \(HomeText.spokenAmount(abs(change), currency: currency, locale: locale)) since \(since)."
        }
        let yearly = "\(HomeText.amount(figures.yearly, currency: currency, locale: locale)) / yr"
        line.append(.init(text: line.isEmpty ? yearly : "· \(yearly)", color: PhoneDS.Palette.inkMuted, gap: line.isEmpty ? 0 : 10))
        spoken += " \(HomeText.spokenAmount(figures.yearly, currency: currency, locale: locale)) a year."
        return ReadoutContent(
            label: .plain("Per month · average"),
            labelKey: "rest",
            amount: figures.average,
            currency: currency,
            line: line,
            lineKey: "rest",
            accessibilityText: spoken
        )
    }
}
