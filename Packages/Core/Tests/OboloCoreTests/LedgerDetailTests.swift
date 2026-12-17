import Foundation
import Testing
@testable import OboloCore

@Suite("Detail queries")
struct LedgerDetailTests {

    private func plan(rose: Bool) -> Subscription {
        var plan = Subscription(
            name: "Plan", categoryID: Category.fallbackID,
            price: Fixed.money("12"), currency: "EUR", cycle: .monthly,
            anchorDate: Fixed.billingDay(2026, 3, 10), createdAt: Fixed.day(2026, 3, 1)
        )
        if rose {
            plan.priceChanges = [PriceChange(effectiveFrom: Fixed.billingDay(2026, 3, 10), price: Fixed.money("10"), currency: "EUR")]
            plan.currentPriceSince = Fixed.billingDay(2026, 6, 10)
        }
        return plan
    }

    @Test("Payments run from the first payment to the next, with the change marked once")
    func paymentsTimeline() {
        let subscription = plan(rose: true)
        let ledger = Ledger(document: Fixed.document([subscription]), today: Fixed.today, calendar: Fixed.calendar)
        let payments = ledger.payments(for: subscription.id)

        // 10 Mar … 10 Aug paid (six), 10 Sep next.
        #expect(payments.count == 7)
        #expect(payments.first?.date == Fixed.day(2026, 3, 10))
        #expect(payments.last?.isNext == true)
        #expect(payments.last?.date == Fixed.day(2026, 9, 10))
        #expect(payments.filter { !$0.isNext }.count == ledger.summary(id: subscription.id)?.paidSoFar?.count)
        #expect(payments.compactMap(\.change) == [Fixed.money("2")])
        #expect(payments.first { $0.change != nil }?.date == Fixed.day(2026, 6, 10))
    }

    @Test("Next payment, paid totals, history, and spending share the billing-date changes")
    func billingDateChanges() {
        var subscription = Fixed.subscription("Plan", price: "14", currency: "USD", anchor: Fixed.day(2026, 1, 5))
        subscription.priceChanges = [
            PriceChange(effectiveFrom: Fixed.billingDay(2026, 1, 5), price: 10, currency: "EUR"),
            PriceChange(effectiveFrom: Fixed.billingDay(2026, 3, 31), price: 12, currency: "GBP"),
            PriceChange(effectiveFrom: Fixed.billingDay(2026, 10, 1), price: 13, currency: "GBP")
        ]
        subscription.currentPriceSince = Fixed.billingDay(2026, 11, 1)

        let today = Fixed.day(2026, 10, 1)
        let yearStart = Fixed.day(2026, 1, 1)
        let yearEnd = Fixed.day(2027, 1, 1)
        let rates = ["GBP": Decimal(1), "USD": Decimal(1)]
        let ledger = Fixed.ledger([subscription], rates: rates, today: today)
        let summary = ledger.summary(id: subscription.id)
        let payments = ledger.payments(for: subscription.id)
        let history = DetailHistory(subscription: subscription, payments: payments, today: today, calendar: Fixed.calendar)
        let expectedDates = [
            Fixed.day(2026, 1, 5), Fixed.day(2026, 2, 5), Fixed.day(2026, 3, 5), Fixed.day(2026, 3, 31),
            Fixed.day(2026, 4, 30), Fixed.day(2026, 5, 31), Fixed.day(2026, 6, 30),
            Fixed.day(2026, 7, 31), Fixed.day(2026, 8, 31), Fixed.day(2026, 9, 30),
            today, Fixed.day(2026, 11, 1), Fixed.day(2026, 12, 1)
        ]

        #expect(summary?.nextPayment == today)
        #expect(summary?.nextCharge == PricePoint(price: 13, currency: "GBP"))
        #expect(summary?.paidSoFar == PaidHistory(count: 10, totalsByCurrency: ["EUR": 30, "GBP": 84]))
        #expect(ledger.upcoming(within: 0).map(\.nextPayment) == [today])
        #expect(payments.map(\.date) == Array(expectedDates.dropLast(2)))
        #expect(history.items.map(\.date) == expectedDates)
        #expect(history.items.suffix(3).map(\.state) == [.next, .toCome, .toCome])
        #expect(history.items.suffix(3).map(\.amount) == [13, 14, 14])
        #expect(ledger.occurrences(from: yearStart, to: yearEnd).map(\.date) == expectedDates)
        #expect(ledger.monthTotal(containing: Fixed.day(2026, 11, 5)).count == 1)
        #expect(ledger.timeline(from: yearStart, to: yearEnd, interval: .month).charged == 155)

        let nextDay = Fixed.ledger([subscription], rates: rates, today: Fixed.day(2026, 10, 2))
        #expect(nextDay.summary(id: subscription.id)?.nextPayment == Fixed.day(2026, 11, 1))
        #expect(nextDay.summary(id: subscription.id)?.nextCharge == PricePoint(price: 14, currency: "USD"))

        subscription.status = .cancelled
        subscription.billingStoppedOn = Fixed.billingDay(2026, 10, 1)
        let stopped = Fixed.ledger([subscription], rates: rates, today: yearEnd)
        #expect(stopped.summary(id: subscription.id)?.nextPayment == nil)
        #expect(stopped.summary(id: subscription.id)?.paidSoFar == summary?.paidSoFar)
        #expect(stopped.payments(for: subscription.id).map(\.date) == Array(expectedDates.dropLast(3)))
        #expect(stopped.occurrences(from: yearStart, to: yearEnd).map(\.date) == Array(expectedDates.dropLast(3)))
    }

    @Test("A From date establishes a schedule even when the original first payment is unknown")
    func datedChangeWithNoOriginalPayment() throws {
        var subscription = Fixed.subscription("Plan", price: "15")
        subscription.priceChanges = [
            PriceChange(effectiveFrom: Fixed.billingDay(2026, 1, 1), price: 10, currency: "EUR"),
            PriceChange(effectiveFrom: Fixed.billingDay(2026, 6, 14), price: 12, currency: "EUR")
        ]
        subscription.currentPriceSince = Fixed.billingDay(2026, 8, 5)
        let ledger = Fixed.ledger([subscription])
        let summary = try #require(ledger.summary(id: subscription.id))
        #expect(summary.subscription.anchorDate == nil)
        #expect(summary.attention != .noDate)
        #expect(summary.paidSoFar == PaidHistory(count: 3, totalsByCurrency: ["EUR": 39]))
        #expect(ledger.recordBegins == Fixed.day(2026, 6, 14))
        #expect(ledger.payments(for: subscription.id).map(\.date) == [
            Fixed.day(2026, 6, 14), Fixed.day(2026, 7, 14), Fixed.day(2026, 8, 5), Fixed.day(2026, 9, 5)
        ])
    }

    @Test("Plans billed once a year or less often get the year strip; the rest keep trays or columns")
    func chartKindRule() {
        func kind(_ cycle: BillingCycle, anchor: Date = Fixed.day(2025, 3, 10), status: Status = .active, paid: Int = 3) -> DetailChartKind {
            var subscription = Subscription(
                name: "Plan", categoryID: Category.fallbackID,
                price: Fixed.money("12"), currency: "EUR", cycle: cycle,
                anchorDate: BillingDay(anchor, calendar: Fixed.calendar), createdAt: anchor
            )
            subscription.status = status
            return DetailChartKind.for(subscription, paidCount: paid, today: Fixed.today, calendar: Fixed.calendar)
        }
        #expect(kind(.yearly) == .yearStrip)
        #expect(kind(.everyTwoYears) == .yearStrip)
        #expect(kind(.custom(months: 12)) == .yearStrip)
        #expect(kind(.custom(months: 18)) == .yearStrip)

        #expect(kind(.weekly) == .coinColumns)
        #expect(kind(.quarterly) == .coinColumns)
        #expect(kind(.custom(months: 6)) == .coinColumns)

        // Monthly: trays within four calendar years, columns for a longer history.
        #expect(kind(.monthly) == .yearTrays)
        #expect(kind(.monthly, anchor: Fixed.day(2019, 3, 10)) == .coinColumns)

        // A trial with nothing paid yet keeps its one tray, whatever the cycle.
        #expect(kind(.yearly, status: .trial, paid: 0) == .yearTrays)
    }

    @Test("A payment due today is the next one: orange, not yet paid, and December still to come")
    func dueToday() {
        let today = Fixed.day(2026, 11, 25)
        let subscription = Subscription(
            name: "Gym", categoryID: Category.fallbackID,
            price: Fixed.money("14.99"), currency: "EUR", cycle: .monthly,
            anchorDate: Fixed.billingDay(2025, 8, 25), createdAt: Fixed.day(2025, 8, 1)
        )
        let ledger = Ledger(document: Fixed.document([subscription]), today: today, calendar: Fixed.calendar)
        let payments = ledger.payments(for: subscription.id)
        let summary = ledger.summary(id: subscription.id)

        // 25 Aug 2025 … 25 Oct 2026 paid (15), 25 Nov 2026 next.
        #expect(summary?.nextPayment == today)
        #expect(payments.last?.date == today)
        #expect(payments.last?.isNext == true)
        #expect(payments.filter { !$0.isNext }.count == 15)
        #expect(payments.filter { !$0.isNext }.count == summary?.paidSoFar?.count)

        let history = DetailHistory(subscription: subscription, payments: payments, today: today, calendar: Fixed.calendar)
        #expect(history.paid.count == 15)
        #expect(history.item(year: 2026, month: 11)?.state == .next)
        #expect(history.item(year: 2026, month: 12)?.state == .toCome)
        #expect(history.items.filter { $0.state == .next }.count == 1)
    }

    @Test("No first payment, no bars")
    func noAnchor() {
        var subscription = plan(rose: false)
        subscription.anchorDate = nil
        let ledger = Ledger(document: Fixed.document([subscription]), today: Fixed.today, calendar: Fixed.calendar)
        #expect(ledger.payments(for: subscription.id).isEmpty)
    }

    @Test("Price periods start at the first payment and mark the price in force")
    func periods() {
        let periods = plan(rose: true).pricePeriods(today: Fixed.today, calendar: Fixed.calendar)
        #expect(periods.map(\.price) == [Fixed.money("10"), Fixed.money("12")])
        #expect(periods.map(\.start) == [Fixed.day(2026, 3, 10), Fixed.day(2026, 6, 10)])
        #expect(periods.map(\.change) == [nil, Fixed.money("2")])
        #expect(periods.map(\.isCurrent) == [false, true])

        let single = plan(rose: false).pricePeriods(today: Fixed.today, calendar: Fixed.calendar)
        #expect(single.count == 1)
        #expect(single[0].isCurrent)
    }

    @Test("A price set before the first payment counts from that payment; older ones drop")
    func periodsBeforeFirstPayment() {
        var subscription = plan(rose: true)
        subscription.priceChanges = [
            PriceChange(effectiveFrom: Fixed.billingDay(2025, 1, 1), price: Fixed.money("8"), currency: "EUR"),
            PriceChange(effectiveFrom: Fixed.billingDay(2025, 6, 1), price: Fixed.money("10"), currency: "EUR"),
        ]
        let periods = subscription.pricePeriods(today: Fixed.today, calendar: Fixed.calendar)
        #expect(periods.map(\.price) == [Fixed.money("10"), Fixed.money("12")])
        #expect(periods.first?.start == Fixed.day(2026, 3, 10))
        #expect(periods.first?.change == nil)
    }
}
