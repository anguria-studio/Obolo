import Foundation
import OboloCore
import Testing

/// Home's figures come from the library through OboloCore.
@Suite("iPhone Home figures")
struct HomeFiguresTests {

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome") ?? .gmt
        return calendar
    }()

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static func subscription(_ name: String, _ price: String, cycle: BillingCycle = .monthly, anchor: Date, category: String) -> Subscription {
        Subscription(
            name: name,
            categoryID: Category.seeded.first(named: category)?.id ?? Category.fallbackID,
            price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX"))!,
            currency: "EUR",
            cycle: cycle,
            anchorDate: BillingDay(anchor, calendar: calendar),
            createdAt: day(2026, 1, 1)
        )
    }

    private static let today = day(2026, 11, 10)

    private static let ledger: Ledger = {
        let document = StoreDocument(
            subscriptions: [
                subscription("ChatGPT Plus", "104.80", anchor: day(2026, 1, 3), category: "AI tools"),
                subscription("Claude Max", "21.96", anchor: day(2026, 1, 20), category: "AI tools"),
                subscription("Basic-Fit", "14.99", anchor: day(2026, 1, 1), category: "Fitness & health"),
                subscription("Apple Developer", "99.00", cycle: .yearly, anchor: day(2025, 8, 14), category: "Software"),
            ],
            categories: Category.seeded,
            rates: RateTable(base: "EUR"),
            settings: Settings(baseCurrency: "EUR")
        )
        return Ledger(document: document, today: today, calendar: calendar)
    }()

    @Test("The readout's figures are the ledger's")
    func readout() {
        let figures = HomeFigures(ledger: Self.ledger)
        #expect(figures.average == Self.ledger.monthlyTotal)
        #expect(figures.yearly == Self.ledger.yearlyTotal)
        #expect(figures.month == Self.day(2026, 11, 1))
        #expect(figures.previousMonth == Self.day(2026, 10, 10))
    }

    @Test("Rail ticks map to slabs (from the bottom) and pieces")
    func railMapping() throws {
        let figures = HomeFigures(ledger: Self.ledger)
        // Smallest category on top: Software, then Fitness, then AI tools.
        #expect(figures.railItems.map(\.name) == ["Apple Developer", "Basic-Fit", "ChatGPT Plus", "Claude Max"])
        #expect(figures.railClusters == [2, 1, 0, 0])
        let last = try #require(figures.slabAndPiece(ofTick: 3))
        #expect(last.slab == 0 && last.piece == 1)
        #expect(figures.slabAndPiece(ofTick: 9) == nil)
    }

    @Test("Tapping a slab picks its biggest subscription; a piece picks itself")
    func tapToTick() {
        let figures = HomeFigures(ledger: Self.ledger)
        // AI tools is the bottom slab: ChatGPT Plus first, Claude Max second.
        #expect(figures.tick(slab: 0, piece: nil) == 2)
        #expect(figures.tick(slab: 0, piece: 1) == 3)
        #expect(figures.tick(slab: 2, piece: nil) == 0)
        #expect(figures.tick(slab: 0, piece: 5) == nil)
        #expect(figures.tick(slab: 7, piece: nil) == nil)
    }

    @Test("The card is this month's charges, split around today, in 48 ticks")
    func card() {
        let figures = HomeFigures(ledger: Self.ledger)
        #expect(figures.progress.payments.count == 3)
        #expect(figures.progress.paid == Decimal(string: "119.79"))
        #expect(figures.progress.toCome == Decimal(string: "21.96"))
        let owners = figures.cardOwners
        #expect(owners.count == HomeFigures.cardTicks)
        #expect(owners.first == 0)
    }

    @Test("Another month reads its own payments")
    func pickedMonth() {
        let august = HomeFigures(ledger: Self.ledger, month: Self.day(2026, 8, 5))
        #expect(august.month == Self.day(2026, 8, 1))
        #expect(august.progress.payments.contains { $0.name == "Apple Developer" })
        #expect(august.progress.toCome == 0)
    }

    @Test("A year of columns names each month's biggest charge and marks big renewals")
    func year() {
        let year = MonthsYear(ledger: Self.ledger, year: 2026)
        #expect(year.columns.count == 12)
        let august = year.columns[7]
        #expect(august.largest?.name == "ChatGPT Plus")
        #expect(!august.hasLargeRenewal)
        #expect(year.columns[10].phase == .current)
        #expect(year.columns[11].phase == .future)
        #expect(MonthsYear.years(ledger: Self.ledger) == 2025...2027)
    }
}
