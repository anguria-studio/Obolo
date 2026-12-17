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
        status: Status = .active, stopped: Date? = nil, ends: Date? = nil, changes: [(Date, Decimal, String)] = [], since: Date? = nil,
        estimate: Bool = false, reminder: Int? = nil, method: String = "", notes: String = ""
    ) -> Subscription {
        func billing(_ date: Date?) -> BillingDay? { date.map { BillingDay($0, calendar: calendar) } }
        return Subscription(
            name: "Plan", categoryID: Category.seeded.first(named: "AI tools")!.id, price: price, currency: currency,
            priceChanges: changes.map { PriceChange(effectiveFrom: billing($0.0)!, price: $0.1, currency: $0.2) },
            currentPriceSince: billing(since), cycle: cycle, anchorDate: billing(anchor), status: status,
            billingStoppedOn: billing(stopped), endsOn: billing(ends), isEstimate: estimate, reminderLeadDays: reminder,
            paymentMethod: method, notes: notes, createdAt: day(2025, 1, 1)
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
        #expect(other(figures(left)) == "A year: –" && !figures(left).isOtherMissing && value(figures(left), "Reminder") == "Off")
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

    // MARK: The card

    private func labels(_ figures: DetailFigures) -> [String] { figures.card.map(\.label) }

    private func value(_ figures: DetailFigures, _ label: String) -> String? {
        plain(figures.card.first { $0.label == label }?.value)
    }

    private static let card = "Visa ··4242"

    @Test("A monthly gym with four years of payments and nothing else set: a row a year, then the reminder")
    func cardFourYears() {
        let gym = figures(Self.plan(anchor: Self.day(2023, 1, 10)))
        #expect(labels(gym) == ["2026", "2025", "2024", "2023", "Reminder"])
        #expect(gym.card[0].style == .year(isCurrent: true) && gym.card[1].style == .year(isCurrent: false))
        #expect(gym.card[0].note == "11 payments so far" && gym.card[1].note == "12 payments")
        #expect(plain(gym.card[0].value) == "110,00 €" && plain(gym.card[1].value) == "120,00 €")
        #expect(value(gym, "Reminder") == "2 days before" && gym.card.last?.style == .pair)
    }

    @Test("Two years and a payment method: the years, then billing and the method")
    func cardTwoYears() {
        let plan = figures(Self.plan(anchor: Self.day(2025, 2, 10), method: Self.card))
        #expect(labels(plan) == ["2026", "2025", "Billing", "Paid with", "Reminder"])
        #expect(value(plan, "Billing") == "Monthly · day 10" && value(plan, "Paid with") == Self.card)
    }

    @Test("A first year only has no year rows, and nothing fills in for them")
    func cardFirstYear() {
        let plan = figures(Self.plan(anchor: Self.day(2026, 2, 10), method: Self.card))
        #expect(labels(plan) == ["Billing", "Paid with", "Reminder"])
    }

    @Test("A price change is no row: three years leave room for the method only")
    func cardPriceChanged() {
        let plan = Self.plan(
            Decimal(string: "21.96")!, anchor: Self.day(2024, 7, 3),
            changes: [(Self.day(2024, 7, 3), Decimal(string: "21.96")!, "EUR"), (Self.day(2025, 12, 1), Decimal(string: "109.80")!, "EUR")],
            since: Self.day(2026, 9, 1), method: Self.card
        )
        #expect(labels(figures(plan)) == ["2026", "2025", "2024", "Paid with", "Reminder"])
    }

    @Test("In dollars, ending: the end and the charge in euros take the last rows, the method does not fit")
    func cardForeignEnding() {
        let plan = figures(Self.plan(Decimal(string: "36.84")!, "USD", anchor: Self.day(2025, 2, 10), ends: Self.day(2027, 2, 14), method: Self.card))
        #expect(labels(plan) == ["2026", "2025", "Ends", "In euros", "Reminder"])
        let ends = plan.card.first { $0.label == "Ends" }, euros = plan.card.first { $0.label == "In euros" }
        #expect(value(plan, "Ends") == "14 feb 2027" && ends?.isWarning == true)
        #expect(value(plan, "In euros") == "≈ 18,42 € / mo" && euros?.isWarning == false)
        #expect(plain(plan.card[0].value) == "405,24 $" && plan.card[0].note == "11 payments so far")
        // Without a rate, a warning dash.
        let francs = figures(Self.plan(9, "CHF", anchor: Self.day(2026, 2, 10)))
        #expect(value(francs, "In euros") == "–" && francs.card.first { $0.label == "In euros" }?.isWarning == true)
    }

    @Test("Years that do not fit fold into one Earlier row, the oldest first to go")
    func cardEarlier() {
        let old = figures(Self.plan(anchor: Self.day(2019, 3, 1)))
        #expect(labels(old) == ["2026", "2025", "2024", "Earlier", "Reminder"])
        let earlier = old.card[3]
        #expect(earlier.note == "2019–2023" && plain(earlier.value) == "580,00 €" && earlier.style == .year(isCurrent: false))
        // Both alerts leave room for one year and the rest.
        let alerts = figures(Self.plan(anchor: Self.day(2019, 3, 1), ends: Self.day(2027, 1, 31), estimate: true))
        #expect(labels(alerts) == ["2026", "Earlier", "Ends", "Price", "Reminder"])
        #expect(alerts.card[1].note == "2019–2025" && value(alerts, "Price") == "Estimate")
    }

    @Test("A yearly plan has no year rows: the chart already shows a block a year")
    func cardYearly() {
        let yearly = figures(Self.plan(cycle: .yearly, anchor: Self.day(2021, 3, 1)))
        #expect(labels(yearly) == ["Billing", "Reminder"] && value(yearly, "Billing") == "Yearly · 1 mar")
        let weekly = figures(Self.plan(cycle: .weekly, anchor: Self.day(2026, 11, 3)))
        #expect(value(weekly, "Billing") == "Weekly · martedì")
    }

    @Test("Only whole-year cycles repeat in the anchor month")
    func cardCustomBilling() {
        let start = Self.day(2026, 2, 12)
        let alternating = figures(Self.plan(cycle: .custom(months: 18), anchor: start))
        #expect(alternating.next == "12 ago 2027")
        #expect(value(alternating, "Billing") == "Every 18 months · day 12")
        let threeYears = figures(Self.plan(cycle: .custom(months: 36), anchor: start))
        #expect(value(threeYears, "Billing") == "Every 36 months · 12 feb")
    }

    @Test("Shared currency symbols use codes consistently across years and Total spent")
    func cardSharedSymbols() {
        let start = Self.day(2025, 1, 10)
        let plan = figures(Self.plan(
            20, "USD", anchor: start, changes: [(start, 10, "CAD")], since: Self.day(2026, 7, 10)
        ))
        #expect(value(plan, "2025") == "120,00 CAD")
        #expect(value(plan, "2026") == "60,00 CAD + 100,00 USD")
        #expect(plain(plan.spent) == "180,00 CAD + 100,00 USD")
    }

    @Test("Earlier keeps each currency separate and retains unambiguous symbols")
    func cardEarlierCurrencies() {
        let start = Self.day(2021, 1, 10)
        let plan = figures(Self.plan(
            20, "USD", anchor: start,
            changes: [(start, 10, "CAD"), (Self.day(2022, 1, 10), 15, "EUR")], since: Self.day(2023, 1, 10)
        ))
        #expect(value(plan, "Earlier") == "120,00 CAD + 180,00 € + 240,00 USD")
        #expect(value(plan, "2026") == "220,00 USD")
    }

    @Test("Fill rows in order while there is room; the reminder says Off when none comes")
    func cardFill() {
        let full = figures(Self.plan(9, "USD", anchor: Self.day(2026, 2, 10), reminder: Subscription.noReminder, method: Self.card, notes: "Family plan\nshared"))
        #expect(labels(full) == ["In euros", "Billing", "Paid with", "Notes", "Reminder"])
        #expect(value(full, "Notes") == "Family plan shared" && value(full, "Reminder") == "Off")
        #expect(value(figures(Self.plan(reminder: 7)), "Reminder") == "1 week before")
    }

    @Test("The rule picks by priority and shows in a fixed order")
    func cardRule() {
        typealias Card = DetailCard
        let year = { (year: Int) in Card.Year(year: year, count: 12, totals: ["EUR": 120]) }
        var facts = Card.Facts(years: [year(2026)], hasEnds: true, isEstimate: true, hasInBase: true, hasPaidWith: true, hasBilling: true, hasNotes: true)
        #expect(Card.rows(facts) == [.ends, .estimate, .inBase, .paidWith, .reminder])
        facts.years = [2023, 2026, 2024, 2025].map(year)
        #expect(Card.rows(facts) == [.year(year(2026)), .earlier([year(2025), year(2024), year(2023)]), .ends, .estimate, .reminder])
        facts.billsMoreThanYearly = false
        #expect(Card.rows(facts) == [.ends, .estimate, .inBase, .paidWith, .reminder])
        #expect(Card.rows(Card.Facts(hasBilling: false)) == [.reminder])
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
