import Foundation
import OboloCore

/// Every figure the iPhone Home shows, read from the library through OboloCore: the
/// same queries the Mac's Home uses, so the two always agree.
struct HomeFigures {
    let currency: String
    let calendar: Calendar
    /// The picked month (the top bar's pill, and the lit Months column), first day.
    /// Only the month card reads it.
    let month: Date
    /// The real today, which decides past, current and future months.
    let today: Date

    /// PER MONTH · AVERAGE: the monthly equivalent, yearly plans spread over 12. Like
    /// the cube and the ring, it is today's, whichever month is picked.
    let average: Decimal
    /// What price changes did to the average since the month before; `nil` for none.
    let change: Decimal?
    let previousMonth: Date
    let yearly: Decimal
    let attentionCount: Int
    let activeCount: Int
    /// What bills and has no rate to the base currency, so is in no figure.
    let unratedCount: Int

    let breakdown: HomeBreakdown
    /// Subscriptions in rail order (top tick first).
    let railItems: [HomeBreakdown.Item]
    /// What the picked month actually charges, paid and to come: a past month is all
    /// paid and a future one all to come (`Ledger.monthProgress`).
    let progress: MonthProgress

    /// `ledger` is the library's own (today's); `month` any day of the month the card
    /// reads, `nil` for the current month.
    init(ledger: Ledger, month: Date? = nil) {
        let calendar = ledger.calendar
        self.calendar = calendar
        currency = ledger.document.settings.baseCurrency
        today = ledger.today
        self.month = MonthRange.start(of: month ?? ledger.today, calendar: calendar)
        average = ledger.monthlyTotal
        previousMonth = calendar.date(byAdding: .month, value: -1, to: ledger.today) ?? ledger.today
        change = ledger.monthlyTotalChange(since: previousMonth)
        yearly = ledger.yearlyTotal
        attentionCount = ledger.fixableCount
        activeCount = ledger.activeCount
        unratedCount = ledger.missingRateCount
        breakdown = ledger.homeBreakdown
        railItems = breakdown.railItems
        progress = ledger.monthProgress(containing: month ?? ledger.today, paidThrough: ledger.today)
    }

    /// Why the charts are empty though there are subscriptions; `nil` when there are none.
    var unratedText: String? {
        guard breakdown.slices.isEmpty, unratedCount > 0 else { return nil }
        return unratedCount == 1
            ? "Your subscription’s price has no exchange rate to \(currency)."
            : "The prices of your \(unratedCount) subscriptions have no exchange rate to \(currency)."
    }

    /// The picked month is today's.
    var isCurrentMonth: Bool { month == MonthRange.start(of: today, calendar: calendar) }

    /// The picked month falls in another year than today's, so the card names the year.
    var isOtherYear: Bool { calendar.component(.year, from: month) != calendar.component(.year, from: today) }

    /// The cluster of each rail tick: the slab it belongs to, counted from the bottom
    /// (0 is the largest category), so ticks and slabs share one index.
    var railClusters: [Int] {
        let index = Dictionary(uniqueKeysWithValues: breakdown.slices.enumerated().map { ($1.id, $0) })
        return railItems.map { index[$0.category.id] ?? 0 }
    }

    /// The slab index (from the bottom) and the piece index of a rail tick.
    func slabAndPiece(ofTick tick: Int) -> (slab: Int, piece: Int)? {
        let items = railItems
        guard items.indices.contains(tick) else { return nil }
        let item = items[tick]
        guard let slab = breakdown.slices.firstIndex(where: { $0.id == item.category.id }),
              let piece = breakdown.slices[slab].items.firstIndex(where: { $0.id == item.id })
        else { return nil }
        return (slab, piece)
    }

    /// The tick count of the month card's strip.
    static let cardTicks = 48

    /// Each card tick's payment, in date order, or `nil` for a month with nothing
    /// countable: payments own runs of ticks by amount (`MonthProgress.tickRuns`).
    var cardOwners: [Int?] {
        let runs = progress.tickRuns(count: Self.cardTicks)
        var owners: [Int?] = []
        for (payment, run) in runs.enumerated() {
            owners += Array(repeating: payment, count: run)
        }
        return owners.isEmpty ? Array(repeating: nil, count: Self.cardTicks) : owners
    }
}

/// One piece of an open slab: a subscription, or the rest of a crowded category.
struct CategoryPiece: Equatable {
    /// The subscription's name; `nil` for the rest.
    let name: String?
    /// How many subscriptions it stands for.
    let count: Int
    let amount: Decimal

    /// The most a slab splits into.
    static let most = 6
}

extension HomeBreakdown.Slice {
    /// What the open slab splits into, biggest first: every subscription, or past six the
    /// five biggest and one piece for the rest. They add up to the category.
    var pieces: [CategoryPiece] {
        func one(_ item: HomeBreakdown.Item) -> CategoryPiece { CategoryPiece(name: item.name, count: 1, amount: item.monthly) }
        guard items.count > CategoryPiece.most else { return items.map(one) }
        let first = items.prefix(CategoryPiece.most - 1), rest = items.dropFirst(CategoryPiece.most - 1)
        return first.map(one) + [CategoryPiece(name: nil, count: rest.count, amount: rest.reduce(0) { $0 + $1.monthly })]
    }

    /// The readout's line for the category, or for the piece that is lit. The name gives
    /// way when there is no room; what follows it does not.
    func line(piece: Int?, currency: String, locale: Locale) -> (name: String, rest: String) {
        let pieces = pieces
        if let piece, pieces.indices.contains(piece) { return Self.line(pieces[piece], currency: currency, locale: locale) }
        if let only = pieces.first, pieces.count == 1 { return Self.line(only, currency: currency, locale: locale) }
        return ("\(items.count) subscriptions", "")
    }

    private static func line(_ piece: CategoryPiece, currency: String, locale: Locale) -> (name: String, rest: String) {
        ("↳ \(piece.name ?? "\(piece.count) others")", " · \(HomeText.amount(piece.amount, currency: currency, locale: locale))")
    }
}

/// Home's displayed calendar month, independent of the time zone used to plot it.
struct SharedMonth: Equatable {
    let year: Int
    /// January is zero.
    let index: Int

    init(year: Int, index: Int) {
        self.year = year
        self.index = min(MonthsGeometry.columns - 1, max(0, index))
    }

    init(_ date: Date, calendar: Calendar) {
        self.init(year: calendar.component(.year, from: date), index: Self.index(of: date, calendar: calendar))
    }

    func start(in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: index + 1, day: 1)) ?? .now
    }

    static func index(of month: Date, calendar: Calendar) -> Int {
        calendar.component(.month, from: month) - 1
    }

    static func month(year: Int, index: Int, calendar: Calendar) -> Date {
        Self(year: year, index: index).start(in: calendar)
    }
}

/// One year of the Months chart: twelve columns of what each month charges.
struct MonthsYear: Sendable {
    struct Column: Identifiable {
        let start: Date
        let charged: Decimal
        let count: Int
        let phase: SpendTimeline.Bucket.Phase
        /// The document knows nothing this far back: no column is drawn.
        let isBeforeRecord: Bool
        let largest: (name: String, amount: Decimal)?
        /// Well above the average, by the Mac's rule: the diamond.
        let isPeak: Bool

        var id: Date { start }
    }

    let year: Int
    let average: Decimal
    let columns: [Column]

    private static func buckets(_ ledger: Ledger, year: Int) -> ArraySlice<SpendTimeline.Bucket> {
        let calendar = ledger.calendar
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? ledger.today
        let end = calendar.date(byAdding: .year, value: 1, to: start) ?? start
        return ledger.timeline(from: start, to: end, interval: .month).buckets.prefix(MonthsGeometry.columns)
    }

    init(ledger: Ledger, year: Int, average: Decimal? = nil) {
        self.year = year
        let mean = average ?? ledger.plottedMonths.average
        self.average = mean
        columns = Self.buckets(ledger, year: year).map { bucket in
            Column(
                start: bucket.start,
                charged: bucket.charged,
                count: bucket.count,
                phase: bucket.phase,
                isBeforeRecord: bucket.isBeforeRecord,
                largest: ledger.largestCharge(from: bucket.start, to: bucket.end),
                isPeak: !bucket.isBeforeRecord && PlottedMonths.isPeak(bucket.charged, average: mean)
            )
        }
    }

    func columnIndex(for month: SharedMonth) -> Int? {
        year == month.year && columns.indices.contains(month.index) ? month.index : nil
    }

    /// The tallest column, for the axis.
    var maximum: Decimal { columns.filter { !$0.isBeforeRecord }.map(\.charged).max() ?? 0 }

    /// Compute the same scale for every year. Only the displayed year needs the
    /// individual charge lookups. A year at a time stays within the timeline limit.
    struct Axis: Sendable {
        let average: Decimal
        let maximum: Decimal

        init(ledger: Ledger) throws {
            let average = ledger.plottedMonths.average
            var maximum = average
            for year in MonthsYear.years(ledger: ledger) {
                try Task.checkCancellation()
                for bucket in MonthsYear.buckets(ledger, year: year) where !bucket.isBeforeRecord {
                    maximum = max(maximum, bucket.charged)
                }
            }
            self.average = average
            self.maximum = maximum
        }
    }

    @concurrent
    static func load(ledger: Ledger, year: Int, cachedAxis: Axis?) async throws -> (Axis, MonthsYear) {
        try Task.checkCancellation()
        let axis = try cachedAxis ?? Axis(ledger: ledger)
        try Task.checkCancellation()
        return (axis, MonthsYear(ledger: ledger, year: year, average: axis.average))
    }

    /// The years the chart can page through: from the year the record begins (or this
    /// year) to next year.
    static func years(ledger: Ledger) -> ClosedRange<Int> {
        let calendar = ledger.calendar
        let current = calendar.component(.year, from: ledger.today)
        let first = ledger.recordBegins.map { calendar.component(.year, from: $0) } ?? current
        return min(first, current)...(current + 1)
    }
}

// MARK: - Text

/// The words Home writes, with the locale deciding numbers, symbols and month names.
enum HomeText {
    static func amount(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        PhoneMoney.amount(value, currency: currency, locale: locale)
    }

    /// The amount as VoiceOver should say it: "14,99 euros".
    static func spokenAmount(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        value.formatted(
            .currency(code: Subscription.normalizedCurrency(currency)).locale(locale).presentation(.fullName)
        )
    }

    /// A formatted amount split around its number, so the hero can set the symbol
    /// smaller: "183,31 €" → ("", "183,31", "€"); "€183.31" → ("€", "183.31", "").
    static func split(_ formatted: String) -> (prefix: String, number: String, suffix: String) {
        let characters = Array(formatted)
        guard let first = characters.firstIndex(where: \.isNumber),
              let last = characters.lastIndex(where: \.isNumber)
        else { return ("", formatted, "") }
        let prefix = String(characters[..<first]).trimmingCharacters(in: .whitespaces)
        let number = String(characters[first...last])
        let suffix = String(characters[(last + 1)...]).trimmingCharacters(in: .whitespaces)
        return (prefix, number, suffix)
    }

    /// "+164 €" or "−3 €": a difference in whole units with its sign.
    static func signedWhole(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        let rounded = Normalizer.rounded(value)
        let sign = rounded < 0 ? "−" : "+"
        return sign + PhoneMoney.compact(abs(rounded), currency: currency, locale: locale)
    }

    static func monthName(_ date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).locale(locale).month(.wide))
    }

    static func monthAbbreviation(_ date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).locale(locale).month(.abbreviated))
            .replacingOccurrences(of: ".", with: "")
    }

    static func monthAndYear(_ date: Date, calendar: Calendar, abbreviated: Bool = false, locale: Locale = .current) -> String {
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).locale(locale)
        return date.formatted(style.month(abbreviated ? .abbreviated : .wide).year())
            .replacingOccurrences(of: ".", with: "")
    }

    static func monthLetter(_ date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).locale(locale).month(.narrow))
    }

    /// A guide's label on the Months axis: "100", "2,5", "1.000".
    static func guide(_ value: Double, locale: Locale = .current) -> String {
        value.formatted(.number.locale(locale).precision(.fractionLength(0...1)))
    }

    static func payments(_ count: Int) -> String { count == 1 ? "payment" : "payments" }
}

extension AttentionIssue {
    /// The phone's words for it.
    var words: String {
        switch self {
        case .noDate: "No payment date"
        case .missingRate(let currency): "No \(Subscription.normalizedCurrency(currency)) rate"
        }
    }
}
