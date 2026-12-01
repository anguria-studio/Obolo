import Foundation
import OboloCore

/// One square of the grid: a day, and what it draws of what charges on it.
struct CalendarDay: Equatable, Identifiable {
    /// Start of day.
    let date: Date
    /// Outside the month it is a hatched number, with nothing on it and nothing to tap.
    let isInMonth: Bool
    let isToday: Bool
    let payments: [RenewalOccurrence]
    /// The subscriptions drawn: one or two, or the first of three and more.
    let logos: [Subscription]
    /// How many are not drawn.
    let more: Int
    /// The cycle squares, as on the Mac: one per group, however many charges are in it.
    let hasMonthly: Bool
    let hasLonger: Bool
    /// "25 November, Basic-Fit and ChatGPT Plus".
    let spoken: String

    var id: Date { date }
}

/// A month's grid and what its key says.
struct CalendarMonth: Equatable {
    /// First day of the month.
    let month: Date
    /// Six weeks, from the locale's first weekday.
    let days: [CalendarDay]
    let count: Int
    /// The charges in the base currency: the Mac's rule, nothing without a rate is added.
    let sum: ConvertedSum

    init(month date: Date, ledger: Ledger, locale: Locale = .current) {
        let calendar = ledger.calendar
        let bounds = MonthRange.bounds(of: date, calendar: calendar)
        let charges = ledger.occurrences(from: bounds.start, to: bounds.end)
        let byDay = Dictionary(grouping: charges) { calendar.startOfDay(for: $0.date) }
        let today = calendar.startOfDay(for: ledger.today)
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
        month = bounds.start
        count = charges.count
        sum = ConvertedSum(charges: charges)
        days = Self.dates(of: bounds.start, calendar: calendar).map { day in
            let isInMonth = day >= bounds.start && day < bounds.end
            let payments = isInMonth ? byDay[day] ?? [] : []
            let subscriptions = payments.compactMap { ledger.document.subscription(id: $0.subscriptionID) }
            let shown = Self.shown(subscriptions.count)
            return CalendarDay(
                date: day,
                isInMonth: isInMonth,
                isToday: isInMonth && day == today,
                payments: payments,
                logos: Array(subscriptions.prefix(shown)),
                more: subscriptions.count - shown,
                hasMonthly: subscriptions.contains { ($0.cycle.months ?? 0) <= 1 },
                hasLonger: subscriptions.contains { ($0.cycle.months ?? 0) > 1 },
                spoken: day.formatted(style)
                    + (isInMonth && day == today ? ", today" : "")
                    + (subscriptions.isEmpty ? "" : ", " + subscriptions.map(\.name).joined(separator: " and "))
            )
        }
    }

    /// The 42 days the grid shows.
    static func dates(of month: Date, calendar: Calendar) -> [Date] {
        let first = MonthRange.start(of: month, calendar: calendar)
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let start = calendar.date(byAdding: .day, value: -lead, to: first) ?? first
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// How many of a day's logos are drawn: all of one or two, the first of more.
    static func shown(_ count: Int) -> Int { count > 2 ? 1 : count }

    /// The weekdays' letters, from the locale's first weekday.
    static func weekdays(_ calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols, first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    func day(_ date: Date?) -> CalendarDay? { date.flatMap { date in days.first { $0.date == date && $0.isInMonth } } }
}

/// A count and a sum, with the charges the sum leaves out: "9", "1", "241,71 €".
struct CalendarTotal: Equatable {
    let count: Int
    /// How many have no rate; 0 says nothing.
    let excluded: Int
    /// "–" when none has a rate.
    let amount: String
    let isUnknown: Bool

    init(count: Int, sum: ConvertedSum, currency: String, locale: Locale = .current) {
        self.count = count
        isUnknown = sum.total == nil
        excluded = sum.excludedCount
        amount = sum.total.map { MoneyFormatting.amount($0, currency: currency, locale: locale) } ?? "–"
    }
}

/// Where a swipe on the days comes to rest.
enum CalendarPaging {
    /// How far a release coasts per point-per-second, as on the Mac: a scroll view's normal
    /// deceleration.
    static let coast: CGFloat = 0.998 / (1 - 0.998) / 1000
    /// A finger's ordinary flick is faster than two on a trackpad: below this it turns one
    /// month at most.
    static let hardFlick: CGFloat = 3000
    /// The most one fling can turn.
    static let most = 12

    /// How many months to turn: the one nearest to where the days would coast, forward above 0.
    static func pages(offset: CGFloat, velocity: CGFloat, width: CGFloat) -> Int {
        guard width > 0 else { return 0 }
        let most = abs(velocity) < hardFlick ? 1 : most
        let pages = min(most, max(-most, Int((-(offset + velocity * coast) / width).rounded())))
        // Thrown back the way it came, it comes back to where it was, and no further.
        return offset * velocity < 0 ? (offset < 0 ? max(0, pages) : min(0, pages)) : pages
    }

    /// The pages, in months from the one on screen, that are in view at `offset`.
    static func visible(offset: CGFloat, width: CGFloat) -> [Int] {
        let first = Int(((-offset - width) / width).rounded(.down)), last = Int(((-offset + width) / width).rounded(.up))
        return (first...last).filter { abs(CGFloat($0) * width + offset) < width - 0.5 }
    }
}

/// The month on screen and the picked day.
struct CalendarPick: Equatable {
    /// First day of the month.
    private(set) var month: Date
    /// Always a day of this month, in this month; in another, `nil` until one is tapped.
    private(set) var day: Date?
    private var today: Date
    private let calendar: Calendar

    /// Opens on this month, with today picked.
    init(today: Date, calendar: Calendar) {
        self.calendar = calendar
        self.today = calendar.startOfDay(for: today)
        month = MonthRange.start(of: today, calendar: calendar)
        day = self.today
    }

    var isThisMonth: Bool { month == MonthRange.start(of: today, calendar: calendar) }

    /// A day of the month on screen was tapped; whether that changed anything.
    @discardableResult
    mutating func pick(_ date: Date) -> Bool {
        let date = calendar.startOfDay(for: date)
        guard date != day, MonthRange.start(of: date, calendar: calendar) == month else { return false }
        day = date
        return true
    }

    /// Another month has nothing picked; coming back to this one, by any route, picks today.
    mutating func show(_ date: Date) {
        let next = MonthRange.start(of: date, calendar: calendar)
        guard next != month else { return }
        month = next
        day = isThisMonth ? today : nil
    }

    mutating func showToday() {
        month = MonthRange.start(of: today, calendar: calendar)
        day = today
    }

    /// The day changed: what was on today goes with it, anything else stays.
    mutating func advance(to date: Date) {
        let next = calendar.startOfDay(for: date)
        guard next != today else { return }
        let wasOnToday = day == today
        today = next
        if wasOnToday || (isThisMonth && day == nil) { showToday() }
    }
}

/// The picked day's line: "Wed 25 Nov", "tomorrow", and what its payments come to.
struct CalendarDayText: Equatable {
    enum When: Equatable {
        case today
        /// Within a week: "tomorrow", "in 6 days".
        case soon(String)
        case none
    }

    let date: String
    let when: When
    /// `nil` for a day with no payments.
    let total: CalendarTotal?
    let spoken: String

    init(_ day: CalendarDay, ledger: Ledger, locale: Locale = .current) {
        let calendar = ledger.calendar, today = ledger.today
        let currency = Subscription.normalizedCurrency(ledger.document.settings.baseCurrency)
        date = DateFormatting.weekdayAndDate(day.date, today: today, calendar: calendar, locale: locale)
            .replacingOccurrences(of: ",", with: "").replacingOccurrences(of: ".", with: "")
        let days = RenewalSchedule.daysUntil(day.date, today: today, calendar: calendar)
        when = switch days {
        case 0: .today
        case 1...DateFormatting.relativeWindowDays:
            .soon(DateFormatting.renewal(day.date, today: today, calendar: calendar, locale: locale))
        default: .none
        }
        let sum = ConvertedSum(charges: day.payments)
        total = day.payments.isEmpty ? nil : CalendarTotal(count: day.payments.count, sum: sum, currency: currency, locale: locale)

        let words: String? = switch when {
        case .today: "today"
        case .soon(let text): text
        case .none: nil
        }
        let amount = day.payments.isEmpty ? "no payments"
            : sum.total.map { HomeText.spokenAmount($0, currency: currency, locale: locale) } ?? "total unknown"
        let excluded = sum.excludedCount > 0 && sum.total != nil ? "\(sum.excludedCount) without a rate" : nil
        spoken = [date, words, excluded, amount].compactMap { $0 }.joined(separator: ", ")
    }
}

extension AllCardText {
    /// A payment on its day: what it charges then, with the category in the date's place.
    init(_ payment: RenewalOccurrence, of row: SubscriptionSummary, ledger: Ledger, locale: Locale = .current) {
        let base = Subscription.normalizedCurrency(ledger.document.settings.baseCurrency)
        let isForeign = Subscription.normalizedCurrency(payment.currency) != base
        let inBase = isForeign ? payment.amountInBase : nil
        let spokenBase: String? = isForeign
            ? inBase.map { HomeText.spokenAmount($0, currency: base, locale: locale) } ?? "no exchange rate" : nil
        self.init(
            date: row.category.name,
            dateTone: .plain,
            amount: MoneyFormatting.amount(payment.amount, currency: payment.currency, locale: locale),
            period: row.cycle.compactSuffix,
            isEstimate: row.isEstimate,
            note: inBase.map { MoneyFormatting.amount($0, currency: base, locale: locale) },
            noteIsMissing: isForeign && inBase == nil,
            spoken: [
                row.category.name,
                (row.isEstimate ? "about " : "")
                    + "\(HomeText.spokenAmount(payment.amount, currency: payment.currency, locale: locale)) \(Self.spoken(row.cycle))",
                spokenBase,
            ].compactMap { $0 }.joined(separator: ", ")
        )
    }
}
