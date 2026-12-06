import Foundation
import OboloCore

/// What the month panel offers: the years the Months chart pages through, and each
/// month's state, as on the Mac (`MonthGridPicker`).
struct MonthPickerModel: Equatable {
    struct Cell: Equatable, Identifiable {
        /// First day of the month.
        let month: Date
        let isCurrent: Bool
        let isPicked: Bool
        /// Within the record and the years Months reaches.
        let isAvailable: Bool

        var id: Date { month }
    }

    let calendar: Calendar
    /// The years the Months chart pages through.
    let years: ClosedRange<Int>
    /// First day of this month.
    let current: Date
    /// First day of the picked month.
    let picked: Date
    /// The first month with a record, or this month when it has none before.
    let earliest: Date

    /// With `yearsAhead` it reaches that many years past this one, and the picked month's own
    /// year wherever that is: Calendar's months have no end.
    init(ledger: Ledger, picked: Date?, yearsAhead: Int? = nil) {
        // The panel keeps using the calendar in which its displayed month dates were built.
        var calendar = ledger.calendar
        calendar.timeZone = TimeZone(identifier: calendar.timeZone.identifier) ?? calendar.timeZone
        self.calendar = calendar
        let reached = MonthsYear.years(ledger: ledger)
        if let yearsAhead {
            let current = calendar.component(.year, from: ledger.today)
            let shown = picked.map { calendar.component(.year, from: $0) } ?? current
            years = min(reached.lowerBound, shown)...max(current + yearsAhead, shown)
        } else {
            years = reached
        }
        current = MonthRange.start(of: ledger.today, calendar: calendar)
        self.picked = picked.map { MonthRange.start(of: $0, calendar: calendar) } ?? current
        earliest = min(ledger.recordBegins.map { MonthRange.start(of: $0, calendar: calendar) } ?? current, current)
    }

    /// The year the panel opens on.
    var openingYear: Int { calendar.component(.year, from: picked) }

    var canReturn: Bool { picked != current }

    func hasYear(before year: Int) -> Bool { year > years.lowerBound }
    func hasYear(after year: Int) -> Bool { year < years.upperBound }

    func cells(year: Int) -> [Cell] {
        (0..<12).map { index in
            let month = SharedMonth.month(year: year, index: index, calendar: calendar)
            return Cell(
                month: month,
                isCurrent: month == current,
                isPicked: month == picked,
                isAvailable: month >= earliest && years.contains(year)
            )
        }
    }
}
