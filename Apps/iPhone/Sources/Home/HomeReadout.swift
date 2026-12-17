import OboloCore
import SwiftUI

/// The readout over the chart: what is picked, or the monthly average.
@MainActor
enum HomeReadout {
    static func content(
        chart: HomeChart, pick: HomePick, figures: HomeFigures, monthsYear: MonthsYear?, locale: Locale
    ) -> ReadoutContent {
        let calendar = figures.calendar
        let currency = figures.currency
        if chart == .category, let place = pick.category(in: figures.breakdown) {
            let slice = figures.breakdown.slices[place.slab]
            let piece = place.piece
            let words = slice.line(piece: piece, currency: currency, locale: locale)
            var line = [ReadoutContent.Segment(text: words.name, color: DesignSystem.Palette.ink, yields: true)]
            if !words.rest.isEmpty { line.append(.init(text: words.rest, color: DesignSystem.Palette.ink)) }
            return ReadoutContent(
                label: .plain(slice.category.name),
                labelKey: "category-\(slice.id)",
                category: .init(
                    color: DesignSystem.category(slice.category.tint),
                    name: slice.category.name,
                    share: SharePercent.text(slice.share, locale: locale)
                ),
                amount: slice.monthly,
                currency: currency,
                line: line,
                lineKey: "\(slice.id)-\(piece ?? -1)",
                accessibilityText: categorySpoken(slice, piece: piece, currency: currency, locale: locale)
            )
        }
        if chart == .months, let monthsYear, case .month(let month) = pick, let index = monthsYear.columnIndex(for: month) {
            let column = monthsYear.columns[index]
            let name = HomeText.monthAndYear(column.start, calendar: calendar, locale: locale)
            var line: [ReadoutContent.Segment]
            if column.isBeforeRecord {
                line = [.init(text: "No record this far back", color: DesignSystem.Palette.inkMuted)]
            } else if let largest = column.largest {
                line = [
                    .init(text: "↳ \(largest.name)", color: DesignSystem.Palette.ink, yields: true),
                    .init(text: " · \(HomeText.amount(largest.amount, currency: currency, locale: locale))", color: DesignSystem.Palette.ink),
                ]
                if monthsYear.average > 0 {
                    line.append(.init(text: "· \(HomeText.signedWhole(column.charged - monthsYear.average, currency: currency, locale: locale)) vs avg", color: DesignSystem.Palette.inkMuted, gap: 10))
                }
            } else {
                line = [.init(text: "No payments", color: DesignSystem.Palette.inkMuted)]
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
        if chart == .months, let monthsYear {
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
            let color = up ? DesignSystem.Palette.danger : DesignSystem.Palette.positive
            line.append(.init(text: "\(up ? "↑" : "↓") \(HomeText.amount(abs(change), currency: currency, locale: locale))", color: color))
            line.append(.init(text: " since \(since)", color: color, yields: true))
            spoken += " \(up ? "Up" : "Down") \(HomeText.spokenAmount(abs(change), currency: currency, locale: locale)) since \(since)."
        }
        let yearly = "\(HomeText.amount(figures.yearly, currency: currency, locale: locale)) / yr"
        line.append(.init(text: line.isEmpty ? yearly : "· \(yearly)", color: DesignSystem.Palette.inkMuted, gap: line.isEmpty ? 0 : 10))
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

/// The picked category's amount and share, and the lit piece if it has one.
func categorySpoken(_ slice: HomeBreakdown.Slice, piece: Int?, currency: String, locale: Locale) -> String {
    func words(_ amount: Decimal) -> String { HomeText.spokenAmount(amount, currency: currency, locale: locale) }
    var text = "\(slice.category.name), \(words(slice.monthly)) a month, "
        + "\(SharePercent.text(slice.share, spoken: true, locale: locale)) of total, "
        + (slice.items.count == 1 ? slice.items[0].name : "\(slice.items.count) subscriptions")
    if slice.items.count > 1, let piece, let lit = slice.pieces[at: piece] {
        text += ". \(lit.name ?? "\(lit.count) others"), \(words(lit.amount))"
    }
    return text
}
