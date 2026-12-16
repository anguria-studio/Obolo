import Foundation
import OboloCore

/// What the detail says about a subscription, in the words it shows.
struct DetailFigures: Equatable {
    enum StatusTone: Equatable { case trial, ended }

    struct Price: Equatable, Identifiable {
        let id: Int
        /// "Since Jul 2024", "From Dec 2025".
        let start: String
        let amount: String
        /// "18 ×", or the move from the price before.
        let note: String
        /// Above 0 for a rise, below for a fall.
        let direction: Int
        let isCurrent: Bool
    }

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
    let spent: String
    let since: String

    /// "3 Dec"; `nil` when nothing comes.
    let next: String?
    let isNextSoon: Bool
    let spokenNext: String?

    let prices: [Price]
    /// With a single price ever: "No price changes since Aug 2021" and "63 payments".
    let onePrice: (text: String, payments: String?)?

    /// "2 days before"; `nil` when no reminder comes.
    let reminder: String?
    let accountPage: URL?
    let spoken: String

    let history: DetailHistory
    let kind: DetailChartKind

    static func == (lhs: DetailFigures, rhs: DetailFigures) -> Bool {
        lhs.spoken == rhs.spoken && lhs.prices == rhs.prices && lhs.history.items == rhs.history.items
    }

    init(_ summary: SubscriptionSummary, ledger: Ledger, locale: Locale = .current) {
        let subscription = summary.subscription
        let calendar = ledger.calendar, today = ledger.today, rates = ledger.document.rates
        let base = Subscription.normalizedCurrency(ledger.document.settings.baseCurrency)
        func money(_ value: Decimal, _ currency: String) -> String {
            PhoneMoney.amount(value, currency: currency, locale: locale)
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
        spent = summary.paidSoFar.map { paid in
            paid.totalsByCurrency.sorted { $0.key < $1.key }.map { money($0.value, $0.key) }.joined(separator: " + ")
        } ?? "–"
        since = summary.customerSince(today: today, calendar: calendar).map(monthYear) ?? "–"

        let payments = ledger.payments(for: summary.id)
        let history = DetailHistory(subscription: subscription, payments: payments, today: today, calendar: calendar)
        self.history = history
        kind = DetailChartKind.for(subscription, paidCount: history.paid.count, today: today, calendar: calendar)

        let periods = subscription.pricePeriods(today: today, calendar: calendar)
        let paid = payments.filter { !$0.isNext }
        if periods.count <= 1 {
            prices = []
            let first = periods.first?.start ?? subscription.anchorDate?.startOfDay(in: calendar)
            onePrice = first.map {
                ("No price changes since \(monthYear($0))", paid.count == 1 ? "1 payment" : "\(paid.count) payments")
            } ?? ("No price changes", nil)
        } else {
            let counts = Subscription.PricePeriod.paymentCounts(periods, paid: paid, calendar: calendar)
            prices = periods.enumerated().map { index, period in
                let note = period.change.map { change in
                    "\(change > 0 ? "↑ +" : "↓ −")\(money(abs(change), period.currency))"
                } ?? "\(counts[index]) ×"
                return Price(
                    id: index,
                    start: "\(index == 0 ? "Since" : "From") \(monthYear(period.start))",
                    amount: money(period.price, period.currency),
                    note: note,
                    direction: period.change.map { $0 > 0 ? 1 : -1 } ?? 0,
                    isCurrent: period.isCurrent
                )
            }
            onePrice = nil
        }

        reminder = ledger.document.settings.reminderLeadDays(for: subscription).map(OboloCore.Settings.reminderLeadText)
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
        return "\(when) · \(PhoneMoney.amount(item.amount, currency: item.currency, locale: locale)) \(state)"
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
