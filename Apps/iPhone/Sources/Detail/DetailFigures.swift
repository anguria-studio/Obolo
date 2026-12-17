import Foundation
import OboloCore

/// What the detail says about a subscription, in the words it shows.
struct DetailFigures: Equatable {
    enum StatusTone: Equatable { case trial, ended }

    let name: String
    let category: OboloCore.Category
    /// "Trial · ends 5 Dec", "Cancelled"; `nil` while active.
    let status: String?
    let statusTone: StatusTone

    /// The charge in its own currency, and the period beside it.
    let amount: String
    let period: String
    let isEstimate: Bool
    /// "104,80 € / mo": a foreign currency's charge in the base one.
    let baseCharge: String?
    /// "No CHF exchange rate", in place of it.
    let missingRate: String?

    /// The other period in the base currency: "A year" for a monthly plan, otherwise "A month".
    let otherTitle: String
    /// "–" when there is nothing to show.
    let otherAmount: String
    let isOtherMissing: Bool
    let spentAmounts: [String]
    var spent: String { spentAmounts.joined(separator: " + ") }
    let since: String

    /// "3 Dec"; `nil` when nothing comes.
    let next: String?
    let isNextSoon: Bool
    let spokenNext: String?

    /// The card under the chart: the rows `DetailCard.rows` picked, in display order.
    let card: [DetailCard.Line]

    let accountPage: URL?
    let spoken: String

    let history: DetailHistory
    let kind: DetailChartKind

    static func == (lhs: DetailFigures, rhs: DetailFigures) -> Bool {
        lhs.spoken == rhs.spoken && lhs.card == rhs.card && lhs.history.items == rhs.history.items
    }

    init(_ summary: SubscriptionSummary, ledger: Ledger, locale: Locale = .current) {
        let subscription = summary.subscription
        let calendar = ledger.calendar, today = ledger.today, rates = ledger.document.rates
        let base = Subscription.normalizedCurrency(ledger.document.settings.baseCurrency)
        func money(_ value: Decimal, _ currency: String) -> String {
            Money.amount(value, currency: currency, locale: locale)
        }
        func monthYear(_ date: Date) -> String {
            HomeText.monthAndYear(date, calendar: calendar, abbreviated: true, locale: locale)
        }

        name = summary.name
        category = summary.category
        let ends = subscription.endsOn.map {
            " · ends " + DateFormatting.dayAndMonth($0.startOfDay(in: calendar), calendar: calendar, locale: locale)
        } ?? ""
        switch summary.status {
        case .active: (status, statusTone) = (nil, .ended)
        case .trial: (status, statusTone) = ("Trial" + ends, .trial)
        case .cancelled, .paused:
            (status, statusTone) = ("Cancelled" + (summary.hasAccessLeft(today: today, calendar: calendar) ? ends : ""), .ended)
        }

        amount = money(summary.price, summary.currency)
        period = summary.cycle.shortPerUnitSuffix
        isEstimate = summary.isEstimate
        let isForeign = Subscription.normalizedCurrency(summary.currency) != base
        baseCharge = isForeign
            ? Normalizer.convert(summary.price, from: summary.currency, using: rates).map {
                "\(money(Normalizer.rounded($0), base)) \(summary.cycle.shortPerUnitSuffix)"
            }
            : nil
        let isMonthly = summary.cycle == .monthly
        let other = (isMonthly ? summary.yearlyInBase : summary.monthlyInBase).map { money($0, base) }
        otherTitle = isMonthly ? "A year" : "A month"
        otherAmount = other ?? "–"
        isOtherMissing = other == nil && summary.status.isBilling
        missingRate = isOtherMissing ? "No \(summary.currency) exchange rate" : nil

        // A cancelled plan's access that has run out is not to come.
        let nextDate = summary.status.isBilling || summary.hasAccessLeft(today: today, calendar: calendar)
            ? summary.nextFact(calendar: calendar) : nil
        next = nextDate.map { DateFormatting.absolute($0, today: today, calendar: calendar, locale: locale) }
        isNextSoon = summary.isNextFactSoon(today: today, calendar: calendar)
        spokenNext = nextDate.map {
            let isThisYear = calendar.component(.year, from: $0) == calendar.component(.year, from: today)
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
            return "\(summary.status.isBilling ? "Next payment" : "Access ends"), \($0.formatted(isThisYear ? style : style.year()))"
        }
        // Compare across the full history, even if CAD and USD were paid in different years.
        let paid = summary.paidSoFar?.totalsByCurrency ?? [:]
        let bySymbol = Dictionary(grouping: paid.keys) { Money.symbol(of: $0, locale: locale) }
        let useCodes = Set(bySymbol.values.filter { $0.count > 1 }.joined())
        func formattedAmounts(_ amounts: [String: Decimal]) -> [String] {
            amounts.sorted { $0.key < $1.key }.map { code, amount in
                Money.amount(amount, currency: code, locale: locale, useCode: useCodes.contains(code))
            }
        }
        spentAmounts = paid.isEmpty ? ["–"] : formattedAmounts(paid)
        since = summary.customerSince(today: today, calendar: calendar).map(monthYear) ?? "–"

        let payments = ledger.payments(for: summary.id)
        let history = DetailHistory(subscription: subscription, payments: payments, today: today, calendar: calendar)
        self.history = history
        kind = DetailChartKind.for(subscription, paidCount: history.paid.count, today: today, calendar: calendar)

        card = DetailCard.lines(
            summary, history: history, settings: ledger.document.settings, rates: rates,
            today: today, calendar: calendar, locale: locale
        ) { formattedAmounts($0).joined(separator: " + ") }
        accountPage = subscription.manageURL

        spoken = [
            summary.category.name, status,
            (isEstimate ? "about " : "") + HomeText.spokenAmount(summary.price, currency: summary.currency, locale: locale)
                + " " + AllCardText.spoken(summary.cycle),
            missingRate, baseCharge, other.map { "\($0) \(isMonthly ? "/ yr" : "/ mo")" },
        ].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Payments

    /// Keep the short tray label unless two payments share the same month.
    func text(_ item: DetailHistory.Item, calendar: Calendar, locale: Locale = .current) -> String {
        let byMonth = kind == .yearTrays && history.items(
            year: history.year(of: item), month: calendar.component(.month, from: item.date)
        ).count == 1
        let when = byMonth
            ? HomeText.monthAndYear(item.date, calendar: calendar, abbreviated: true, locale: locale)
            : DateFormatting.full(item.date, calendar: calendar, locale: locale)
        let state = switch item.state {
        case .paid: "paid"
        case .next: "due"
        case .toCome: "to come"
        }
        return "\(when) · \(Money.amount(item.amount, currency: item.currency, locale: locale)) \(state)"
    }

    /// "Payments by month: 18 payments made, next on 3 Dec 2026".
    func spokenHistory(calendar: Calendar, locale: Locale = .current) -> String {
        let count = history.paid.count
        var text = "Payments by \(kind == .yearTrays ? "month" : "year"): \(count) \(count == 1 ? "payment" : "payments") made"
        if let next = history.items.first(where: { $0.state == .next }) {
            text += ", next on \(DateFormatting.full(next.date, calendar: calendar, locale: locale))"
        }
        return text
    }
}

// MARK: - The card

/// The one card under the chart. Every subscription gets the same kind of card; a fixed rule
/// picks which rows fit in it.
enum DetailCard {
    /// The most rows the card holds.
    static let budget = 5

    /// One calendar year of payments made.
    struct Year: Equatable {
        let year: Int
        let count: Int
        let totals: [String: Decimal]
    }

    /// What there is to say, before the rule picks what fits.
    struct Facts: Equatable {
        /// The years with payments made, any order.
        var years: [Year] = []
        var billsMoreThanYearly = true
        var hasEnds = false
        var isEstimate = false
        var hasInBase = false
        var hasPaidWith = false
        var hasBilling = false
        var hasNotes = false
    }

    enum Row: Equatable {
        case year(Year)
        /// The oldest years, folded into one.
        case earlier([Year])
        case ends, estimate, inBase, billing, paidWith, notes, reminder
    }

    /// The rule, pure. Rows are chosen by priority within `budget`, then shown in a fixed order:
    ///
    /// 1. The reminder, always.
    /// 2. The alerts, always when set: the end, and an estimated price.
    /// 3. A row per year, newest first, when payments span two calendar years or more and the
    ///    plan bills more often than once a year. When not all of them fit, the oldest fold
    ///    into one "Earlier" row.
    /// 4. While rows are free: the charge in the base currency, the payment method, the billing
    ///    rhythm, the notes.
    ///
    /// Shown as: years, ends, estimate, in the base currency, billing, paid with, notes, reminder.
    static func rows(_ facts: Facts, budget: Int = budget) -> [Row] {
        var alerts: [Row] = []
        if facts.hasEnds { alerts.append(.ends) }
        if facts.isEstimate { alerts.append(.estimate) }
        var free = max(0, budget - 1 - alerts.count)

        var years: [Row] = []
        let newest = facts.years.sorted { $0.year > $1.year }
        if facts.billsMoreThanYearly, newest.count >= 2, free > 0 {
            if newest.count <= free {
                years = newest.map(Row.year)
            } else if free >= 2 {
                years = newest.prefix(free - 1).map(Row.year) + [.earlier(Array(newest.dropFirst(free - 1)))]
            } else {
                years = [.earlier(newest)]
            }
            free -= years.count
        }

        let candidates: [(Row, Bool)] = [
            (.inBase, facts.hasInBase), (.paidWith, facts.hasPaidWith), (.billing, facts.hasBilling), (.notes, facts.hasNotes),
        ]
        var fill: [Row] = []
        for (row, has) in candidates where has && fill.count < free { fill.append(row) }

        let order: [Row] = [.ends, .estimate, .inBase, .billing, .paidWith, .notes]
        let rest = order.filter { alerts.contains($0) || fill.contains($0) }
        return years + rest + [.reminder]
    }

    /// A row in the words it shows.
    struct Line: Equatable, Identifiable {
        enum Style: Equatable {
            /// A year's row: a square and the year, how many payments, and their total.
            case year(isCurrent: Bool)
            /// A label on the left, a value on the right.
            case pair
        }

        let id: String
        let style: Style
        /// "2026", "Earlier", "Reminder".
        let label: String
        /// A year's "11 payments so far", the fold's "2019–2023".
        let note: String?
        let value: String
        let isWarning: Bool
    }

    static func lines(
        _ summary: SubscriptionSummary, history: DetailHistory, settings: OboloCore.Settings, rates: RateTable,
        today: Date, calendar: Calendar, locale: Locale = .current, total: ([String: Decimal]) -> String
    ) -> [Line] {
        let subscription = summary.subscription
        let base = Subscription.normalizedCurrency(settings.baseCurrency)
        func money(_ value: Decimal, _ currency: String) -> String {
            Money.amount(value, currency: currency, locale: locale)
        }

        var byYear: [Int: Year] = [:]
        for item in history.paid {
            let year = history.year(of: item)
            let old = byYear[year] ?? Year(year: year, count: 0, totals: [:])
            var totals = old.totals
            totals[item.currency, default: 0] += item.amount
            byYear[year] = Year(year: year, count: old.count + 1, totals: totals)
        }

        let isForeign = Subscription.normalizedCurrency(summary.currency) != base
        let paidWith = subscription.paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = subscription.notes
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let facts = Facts(
            years: Array(byYear.values),
            billsMoreThanYearly: subscription.cycle.paymentsPerYear > 1,
            hasEnds: subscription.endsOn != nil,
            isEstimate: summary.isEstimate,
            hasInBase: isForeign,
            hasPaidWith: !paidWith.isEmpty,
            hasBilling: true,
            hasNotes: !notes.isEmpty
        )

        let currentYear = calendar.component(.year, from: today)
        return rows(facts).map { row in
            switch row {
            case .year(let year):
                let isCurrent = year.year == currentYear
                let count = "\(year.count) \(year.count == 1 ? "payment" : "payments")" + (isCurrent ? " so far" : "")
                return Line(
                    id: "year-\(year.year)", style: .year(isCurrent: isCurrent), label: String(year.year),
                    note: count, value: total(year.totals), isWarning: false
                )
            case .earlier(let years):
                let first = years.map(\.year).min() ?? currentYear, last = years.map(\.year).max() ?? currentYear
                let totals = years.reduce(into: [String: Decimal]()) { sum, year in
                    for (currency, amount) in year.totals { sum[currency, default: 0] += amount }
                }
                return Line(
                    id: "earlier", style: .year(isCurrent: false), label: "Earlier",
                    note: first == last ? String(first) : "\(first)–\(last)", value: total(totals), isWarning: false
                )
            case .ends:
                let date = subscription.endsOn.map { DateFormatting.full($0.startOfDay(in: calendar), calendar: calendar, locale: locale) }
                return pair("ends", "Ends", date ?? "–", isWarning: true)
            case .estimate:
                return pair("estimate", "Price", "Estimate", isWarning: true)
            case .inBase:
                let monthly = Normalizer.monthlyInBase(
                    price: summary.price, currency: summary.currency, cycle: subscription.cycle, rates: rates
                )
                return pair(
                    "in-base", "In \(currencyWord(base))",
                    monthly.map { "≈ \(money(Normalizer.rounded($0), base)) / mo" } ?? "–", isWarning: monthly == nil
                )
            case .billing:
                return pair("billing", "Billing", billing(subscription, today: today, calendar: calendar, locale: locale))
            case .paidWith:
                return pair("paid-with", "Paid with", paidWith)
            case .notes:
                return pair("notes", "Notes", notes)
            case .reminder:
                let days = settings.reminderLeadDays(for: subscription)
                return pair("reminder", "Reminder", days.map(OboloCore.Settings.reminderLeadText) ?? "Off")
            }
        }
    }

    private static func pair(_ id: String, _ label: String, _ value: String, isWarning: Bool = false) -> Line {
        Line(id: id, style: .pair, label: label, note: nil, value: value, isWarning: isWarning)
    }

    /// "Monthly · day 12", "Yearly · 12 Feb", "Weekly · Tuesday"; the cycle alone without a date.
    static func billing(_ subscription: Subscription, today: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let cycle = subscription.cycle
        guard let anchor = subscription.activeScheduleAnchor(today: today, calendar: calendar) else { return cycle.displayName }
        let day: String
        if cycle.months == nil {
            day = DateFormatting.weekday(anchor, calendar: calendar, locale: locale)
        } else if let months = cycle.months, months.isMultiple(of: 12) {
            day = DateFormatting.dayAndMonth(anchor, calendar: calendar, locale: locale)
        } else {
            day = "day \(calendar.component(.day, from: anchor))"
        }
        return "\(cycle.displayName) · \(day)"
    }

    /// "euros" for "In euros".
    static func currencyWord(_ code: String) -> String {
        switch code {
        case "EUR": "euros"
        case "USD": "dollars"
        case "GBP": "pounds"
        case "CHF": "francs"
        case "JPY": "yen"
        default: code
        }
    }
}
