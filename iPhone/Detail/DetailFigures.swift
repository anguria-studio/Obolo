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
    /// "263,52 € / yr"; for a foreign currency what it is in the base one comes first.
    let other: String
    /// "No CHF exchange rate", in place of it.
    let missingRate: String?

    let next: String
    let isNextSoon: Bool
    let spent: String
    let since: String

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
            MoneyFormatting.amount(value, currency: currency, locale: locale)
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
        // The other period in the base currency: the year for a monthly plan, otherwise
        // the month.
        var parts: [String] = []
        let isForeign = Subscription.normalizedCurrency(summary.currency) != base
        if isForeign, let converted = Normalizer.convert(summary.price, from: summary.currency, using: rates) {
            parts.append("\(money(Normalizer.rounded(converted), base)) \(summary.cycle.shortPerUnitSuffix)")
        }
        if summary.cycle == .monthly {
            if let yearly = summary.yearlyInBase { parts.append("\(money(yearly, base)) / yr") }
        } else if let monthly = summary.monthlyInBase {
            parts.append("\(money(monthly, base)) / mo")
        }
        other = parts.joined(separator: " · ")
        missingRate = summary.status.isBilling && parts.isEmpty ? "No \(summary.currency) exchange rate" : nil

        next = summary.nextFact(calendar: calendar).map {
            DateFormatting.absolute($0, today: today, calendar: calendar, locale: locale)
        } ?? "–"
        isNextSoon = summary.isNextFactSoon(today: today, calendar: calendar)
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
            missingRate ?? (other.isEmpty ? nil : other),
        ].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Payments

    /// "Mar 2025 · 14,99 € paid": by the month on trays, by the day otherwise.
    func text(_ item: DetailHistory.Item, calendar: Calendar, locale: Locale = .current) -> String {
        let when = kind == .yearTrays
            ? HomeText.monthAndYear(item.date, calendar: calendar, abbreviated: true, locale: locale)
            : DateFormatting.full(item.date, calendar: calendar, locale: locale)
        let state = switch item.state {
        case .paid: "paid"
        case .next: "due"
        case .toCome: "to come"
        }
        return "\(when) · \(MoneyFormatting.amount(item.amount, currency: item.currency, locale: locale)) \(state)"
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
