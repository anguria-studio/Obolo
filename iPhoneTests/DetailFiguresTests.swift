import CoreGraphics
import Foundation
import OboloCore
import Testing

@Suite("Detail's figures")
struct DetailFiguresTests {
    private static let locale = Locale(identifier: "it_IT")
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }()

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static let today = day(2026, 11, 30)

    private static func plan(
        _ price: Decimal = 10, _ currency: String = "EUR", cycle: BillingCycle = .monthly, anchor: Date? = day(2025, 2, 10),
        status: Status = .active, stopped: Date? = nil, ends: Date? = nil, changes: [(Date, Decimal, String)] = [], since: Date? = nil
    ) -> Subscription {
        func billing(_ date: Date?) -> BillingDay? { date.map { BillingDay($0, calendar: calendar) } }
        return Subscription(
            name: "Plan", categoryID: Category.seeded.first(named: "AI tools")!.id, price: price, currency: currency,
            priceChanges: changes.map { PriceChange(effectiveFrom: billing($0.0)!, price: $0.1, currency: $0.2) },
            currentPriceSince: billing(since), cycle: cycle, anchorDate: billing(anchor), status: status,
            billingStoppedOn: billing(stopped), endsOn: billing(ends), createdAt: day(2025, 1, 1)
        )
    }

    private static func ledger(_ subscription: Subscription) -> Ledger {
        Ledger(
            document: StoreDocument(
                subscriptions: [subscription], categories: Category.seeded,
                rates: RateTable(base: "EUR", rates: ["USD": Rate(value: 0.5, updatedAt: today)]), settings: Settings(baseCurrency: "EUR")
            ),
            today: today, calendar: calendar
        )
    }

    private func figures(_ subscription: Subscription) -> DetailFigures {
        let ledger = Self.ledger(subscription)
        return DetailFigures(ledger.summary(id: subscription.id)!, ledger: ledger, locale: Self.locale)
    }

    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{a0}", with: " ") }

    /// The first fact's title and amount.
    private func other(_ figures: DetailFigures) -> String { "\(figures.otherTitle): \(plain(figures.otherAmount)!)" }

    @Test("The charge, its period, and the other period in the base currency")
    func readout() {
        let monthly = figures(Self.plan(Decimal(string: "21.96")!))
        #expect(plain(monthly.amount) == "21,96 €" && monthly.period == "/ mo" && other(monthly) == "A year: 263,52 €")
        #expect(monthly.baseCharge == nil && monthly.missingRate == nil && !monthly.isOtherMissing)
        #expect(plain(monthly.spoken)?.hasSuffix(", 263,52 € / yr") == true)
        let yearly = figures(Self.plan(120, cycle: .yearly))
        #expect(yearly.period == "/ yr" && other(yearly) == "A month: 10,00 €" && plain(yearly.spoken)?.hasSuffix(", 10,00 € / mo") == true)
        let quarterly = figures(Self.plan(30, cycle: .quarterly))
        #expect(quarterly.period == "/ 3 mo" && other(quarterly) == "A month: 10,00 €")
        #expect(figures(Self.plan(1, cycle: .everyTwoYears)).period == "/ 2 yr")
    }

    @Test("A foreign currency says its charge in the base one, or that it lacks a rate")
    func foreign() {
        let dollars = figures(Self.plan(200, "USD"))
        #expect(plain(dollars.amount) == "200,00 $" && plain(dollars.baseCharge) == "100,00 € / mo" && other(dollars) == "A year: 1200,00 €")
        #expect(plain(dollars.spoken)?.hasSuffix(", 100,00 € / mo, 1200,00 € / yr") == true)
        let yearly = figures(Self.plan(240, "USD", cycle: .yearly))
        #expect(plain(yearly.baseCharge) == "120,00 € / yr" && other(yearly) == "A month: 10,00 €")
        let francs = figures(Self.plan(9, "CHF"))
        #expect(francs.baseCharge == nil && francs.missingRate == "No CHF exchange rate" && other(francs) == "A year: –" && francs.isOtherMissing)
        #expect(francs.spoken.hasSuffix(", No CHF exchange rate"))
        // A cancelled one has nothing to add up, so nothing is missing.
        let ended = figures(Self.plan(9, "CHF", status: .cancelled, stopped: Self.day(2026, 11, 1)))
        #expect(other(ended) == "A year: –" && !ended.isOtherMissing && ended.missingRate == nil)
    }

    @Test("The status shows only when it is not active")
    func status() {
        #expect(figures(Self.plan()).status == nil)
        #expect(figures(Self.plan(anchor: Self.day(2026, 12, 5), status: .trial, ends: Self.day(2026, 12, 5))).status == "Trial · ends 5 dic")
        let left = Self.plan(status: .cancelled, stopped: Self.day(2026, 11, 1), ends: Self.day(2026, 12, 5))
        #expect(figures(left).status == "Cancelled · ends 5 dic" && figures(left).next == "5 dic" && !figures(left).isNextSoon)
        // An end that is today has passed.
        #expect(figures(Self.plan(status: .cancelled, stopped: Self.day(2026, 11, 1), ends: Self.today)).status == "Cancelled")
        // Nothing is added up for a cancelled plan, and nothing is said to be missing.
        #expect(other(figures(left)) == "A year: –" && !figures(left).isOtherMissing && figures(left).reminder == nil)
    }

    @Test("Next: the payment, or the end of a cancelled plan's access")
    func next() {
        #expect(figures(Self.plan(anchor: Self.day(2026, 12, 3))).spokenNext == "Next payment, 3 dicembre")
        let later = figures(Self.plan(anchor: Self.day(2026, 3, 1)))
        #expect(later.next == "1 dic" && later.isNextSoon)
        let yearly = figures(Self.plan(cycle: .yearly))
        #expect(yearly.next == "10 feb 2027" && yearly.spokenNext == "Next payment, 10 febbraio 2027" && !yearly.isNextSoon)
        let left = figures(Self.plan(status: .cancelled, stopped: Self.day(2026, 11, 1), ends: Self.day(2026, 12, 5)))
        #expect(left.next == "5 dic" && left.spokenNext == "Access ends, 5 dicembre")
        // No block stands for it.
        #expect(!left.history.items.contains { $0.state == .next })
        let nothing = [
            Self.plan(anchor: nil),
            Self.plan(status: .cancelled, stopped: Self.day(2026, 11, 1)),
            Self.plan(status: .cancelled, stopped: Self.day(2026, 9, 1), ends: Self.day(2026, 10, 1)),
        ]
        for plan in nothing { #expect(figures(plan).next == nil && figures(plan).spokenNext == nil) }
    }

    @Test("Next, total spent and since are the Mac's")
    func facts() {
        let plan = Self.plan(anchor: Self.day(2025, 2, 10))
        let facts = figures(plan), summary = Self.ledger(plan).summary(id: plan.id)!
        #expect(facts.next == "10 dic" && !facts.isNextSoon && facts.since == "feb 2025")
        #expect(plain(facts.spent) == "220,00 €" && summary.paidSoFar?.count == 22 && facts.history.paid.count == 22)
        #expect(figures(Self.plan(anchor: Self.day(2026, 12, 7))).isNextSoon)
        #expect(!figures(Self.plan(anchor: Self.day(2026, 12, 8))).isNextSoon)
        // In two currencies the two totals stay apart.
        let moved = Self.plan(
            20, "USD", anchor: Self.day(2026, 9, 10), changes: [(Self.day(2026, 9, 10), 10, "EUR")], since: Self.day(2026, 11, 1)
        )
        #expect(plain(figures(moved).spent) == "20,00 € + 20,00 $")
        let undated = figures(Self.plan(anchor: nil))
        #expect(undated.next == nil && [undated.spent, undated.since] == ["–", "–"] && undated.history.items.isEmpty)
        #expect(figures(Self.plan(anchor: Self.day(2026, 12, 20))).since == "–")
    }

    @Test("The drawing follows the Mac's rule")
    func kinds() {
        #expect(figures(Self.plan(anchor: Self.day(2026, 2, 1))).kind == .yearTrays)
        #expect(figures(Self.plan(anchor: Self.day(2023, 1, 1))).kind == .yearTrays)
        #expect(figures(Self.plan(anchor: Self.day(2022, 12, 1))).kind == .coinColumns)
        #expect(figures(Self.plan(cycle: .yearly)).kind == .yearStrip && figures(Self.plan(cycle: .everyTwoYears)).kind == .yearStrip)
        #expect(figures(Self.plan(cycle: .weekly)).kind == .coinColumns && figures(Self.plan(cycle: .quarterly)).kind == .coinColumns)
        #expect(figures(Self.plan(anchor: nil)).kind == .yearTrays)
    }

    @Test("Prices: oldest first, the first with its count, each later one with its move")
    func prices() {
        let plan = Self.plan(
            Decimal(string: "21.96")!, anchor: Self.day(2024, 7, 3),
            changes: [(Self.day(2024, 7, 3), Decimal(string: "21.96")!, "EUR"), (Self.day(2025, 12, 1), Decimal(string: "109.80")!, "EUR")],
            since: Self.day(2026, 9, 1)
        )
        let prices = figures(plan).prices
        #expect(prices.map(\.start) == ["Since lug 2024", "From dic 2025", "From set 2026"])
        #expect(prices.map { plain($0.amount) } == ["21,96 €", "109,80 €", "21,96 €"])
        #expect(prices.map { plain($0.note) } == ["17 ×", "↑ +87,84 €", "↓ −87,84 €"])
        #expect(prices.map(\.direction) == [0, 1, -1] && prices.map(\.isCurrent) == [false, false, true])
        #expect(figures(plan).onePrice == nil)
        // Another currency: no move to show, so its payments.
        let moved = Self.plan(
            20, "USD", anchor: Self.day(2026, 9, 10), changes: [(Self.day(2026, 9, 10), 10, "EUR")], since: Self.day(2026, 11, 1)
        )
        #expect(figures(moved).prices.map(\.note) == ["2 ×", "1 ×"])
        // The counts add up to what "Total spent" counts.
        let summary = Self.ledger(plan).summary(id: plan.id)!, payments = Self.ledger(plan).payments(for: plan.id)
        let counts = Subscription.PricePeriod.paymentCounts(
            plan.pricePeriods(today: Self.today, calendar: Self.calendar), paid: payments.filter { !$0.isNext }, calendar: Self.calendar
        )
        #expect(counts.reduce(0, +) == summary.paidSoFar?.count)
    }

    @Test("One price ever is one line")
    func onePrice() {
        let one = figures(Self.plan()).onePrice
        #expect(one?.text == "No price changes since feb 2025" && one?.payments == "22 payments")
        #expect(figures(Self.plan(anchor: Self.day(2026, 11, 10))).onePrice?.payments == "1 payment")
    }

    @Test("Two charges in one tray cell have distinct dates")
    func twoPaymentsInAMonth() throws {
        let start = Self.day(2026, 10, 3)
        let detail = figures(Self.plan(15, anchor: start, changes: [(start, 10, "EUR")], since: Self.day(2026, 10, 29)))
        let october = detail.history.items(year: 2026, month: 10)
        try #require(october.count == 2)
        #expect(detail.text(october[0], calendar: Self.calendar, locale: Self.locale).hasPrefix("3 ott 2026"))
        #expect(detail.text(october[1], calendar: Self.calendar, locale: Self.locale).hasPrefix("29 ott 2026"))
    }

    @Test("A picked payment is named by its month on trays, by its day otherwise")
    func payments() {
        let monthly = figures(Self.plan())
        #expect(plain(monthly.text(monthly.history.items[1], calendar: Self.calendar, locale: Self.locale)) == "mar 2025 · 10,00 € paid")
        let next = monthly.history.items.first { $0.state == .next }!
        #expect(plain(monthly.text(next, calendar: Self.calendar, locale: Self.locale)) == "dic 2026 · 10,00 € due")
        let yearly = figures(Self.plan(cycle: .yearly))
        #expect(plain(yearly.text(yearly.history.items[0], calendar: Self.calendar, locale: Self.locale)) == "10 feb 2025 · 10,00 € paid")
        #expect(monthly.spokenHistory(calendar: Self.calendar, locale: Self.locale) == "Payments by month: 22 payments made, next on 10 dic 2026")
    }

    @Test("Every block can be hit where it is drawn, in all three drawings")
    func hits() {
        let plans = [Self.plan(), Self.plan(cycle: .yearly, anchor: Self.day(2021, 3, 1)), Self.plan(anchor: Self.day(2020, 1, 10))]
        for plan in plans {
            let figures = figures(plan)
            let scene = switch figures.kind {
            case .yearTrays: IsoScene.yearTrays(figures.history)
            case .yearStrip: IsoScene.yearStrip(figures.history)
            case .coinColumns: IsoScene.coinColumns(figures.history, subscription: plan)
            }
            let fit = scene.fit(in: CGSize(width: 394, height: 150))
            for prism in scene.prisms where prism.id != nil && (figures.kind != .coinColumns || prism.id == scene.prisms.last { $0.id != nil }?.id) {
                let top = fit.apply(IsoScene.project(prism.x + prism.w / 2, prism.y + prism.d / 2, prism.z + prism.h))
                #expect(scene.hit(top, fit: fit) == prism.id)
            }
            #expect(scene.hit(CGPoint(x: 2, y: 2), fit: fit) == nil)
        }
    }
}
