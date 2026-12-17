import Foundation
import OboloCore
import Testing

/// A pick follows its subscription or category when the library changes under it.
@Suite("Home picks follow the library")
struct HomePickTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static func subscription(_ name: String, _ price: String, _ category: String) -> Subscription {
        Subscription(
            name: name,
            categoryID: Category.seeded.first(named: category)?.id ?? Category.fallbackID,
            price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX"))!,
            currency: "EUR", cycle: .monthly,
            anchorDate: BillingDay(day(2025, 8, 3), calendar: calendar),
            createdAt: day(2025, 8, 1)
        )
    }

    /// In rail order: Software (E), Fitness & health (C, D), AI tools (A, B).
    private static let library = [
        subscription("A", "60", "AI tools"), subscription("B", "20", "AI tools"),
        subscription("C", "15", "Fitness & health"), subscription("D", "5", "Fitness & health"),
        subscription("E", "8", "Software"),
    ]

    private static func ledger(_ subscriptions: [Subscription]) -> Ledger {
        Ledger(
            document: StoreDocument(
                subscriptions: subscriptions, categories: Category.seeded,
                rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")
            ),
            today: day(2026, 11, 10), calendar: calendar
        )
    }

    private let before = ledger(library).homeBreakdown

    private func without(_ names: String...) -> [Subscription] { Self.library.filter { !names.contains($0.name) } }

    private func priced(_ name: String, _ price: Decimal) -> [Subscription] {
        Self.library.map { subscription in
            var changed = subscription
            if changed.name == name { changed.price = price }
            return changed
        }
    }

    /// The subscription picked on Subs, by name, before and after.
    private func tick(_ name: String, _ after: [Subscription]) -> String? {
        let new = Self.ledger(after).homeBreakdown.railItems
        let item = before.railItems.first { $0.name == name }!
        return HomePick.subscription(item.id).tick(in: new).map { new[$0].name }
    }

    /// The category picked by its arc and slab, and the lit piece's subscription.
    private func category(_ name: String, piece: String? = nil, _ after: [Subscription]) -> (arc: String?, slab: String?, piece: String?) {
        let new = Self.ledger(after).homeBreakdown
        let slice = before.slices.first { $0.category.name == name }!
        let lit = piece.flatMap { name in slice.items.first { $0.name == name } }.map { HomePick.Piece.subscription($0.id) }
        let arc = HomePick.arc(slice.id).arc(in: new).map { new.slices[$0].category.name }
        guard let place = HomePick.category(slice.id, piece: lit).category(in: new) else { return (arc, nil, nil) }
        let updated = new.slices[place.slab]
        return (arc, updated.category.name, place.piece.map { updated.items[$0].name })
    }

    @Test("The sample's rail order")
    func order() { #expect(before.railItems.map(\.name) == ["E", "C", "D", "A", "B"]) }

    @Test("A subscription removed before, at and after the picked one")
    func removed() {
        #expect(tick("A", without("E")) == "A")
        #expect(tick("A", without("A")) == nil)
        #expect(tick("A", without("B")) == "A")
        // The last tick of all, which would point past the end.
        #expect(tick("B", without("E")) == "B")
        #expect(tick("B", without("B")) == nil)
    }

    @Test("Cancelled, it is no longer counted")
    func cancelled() {
        let after = Self.library.map { subscription in
            var changed = subscription
            if changed.name == "B" { changed.status = .cancelled }
            return changed
        }
        #expect(tick("B", after) == nil)
        #expect(tick("A", after) == "A")
    }

    @Test("A category emptied, and one that loses a subscription")
    func emptied() {
        #expect(category("Software", without("E")) == (nil, nil, nil))
        #expect(category("AI tools", without("E")) == ("AI tools", "AI tools", nil))
        #expect(category("AI tools", without("B")) == ("AI tools", "AI tools", nil))
        // Its category has gone, and so has the lit piece.
        #expect(category("Software", piece: "E", without("E")) == (nil, nil, nil))
    }

    @Test("A lit piece stays lit wherever it is, or gives way to its category")
    func pieces() {
        #expect(category("AI tools", piece: "B", without("E")) == ("AI tools", "AI tools", "B"))
        #expect(category("AI tools", piece: "B", without("A")) == ("AI tools", "AI tools", "B"))
        #expect(category("AI tools", piece: "A", without("A")) == ("AI tools", "AI tools", nil))
        #expect(category("AI tools", piece: "A", priced("B", 70)) == ("AI tools", "AI tools", "A"))
    }

    @Test("A reorder after a price change, of subscriptions and of categories")
    func reordered() {
        for name in ["A", "B", "C", "D", "E"] { #expect(tick(name, priced("E", 500)) == name) }
        for name in ["A", "B", "C", "D", "E"] { #expect(tick(name, priced("D", 30)) == name) }
        for name in ["AI tools", "Fitness & health", "Software"] {
            #expect(category(name, priced("E", 500)) == (name, name, nil))
        }
        // Free: not drawn, so not picked.
        #expect(tick("E", priced("E", 0)) == nil)
    }

    @Test("A subscription moved to another category: it is still the one picked on Subs")
    func moved() {
        let after = Self.library.map { subscription in
            var changed = subscription
            if changed.name == "B" { changed.categoryID = Category.seeded.first(named: "Software")!.id }
            return changed
        }
        #expect(tick("B", after) == "B")
        #expect(category("AI tools", piece: "B", after) == ("AI tools", "AI tools", nil))
    }

    @Test("One added, before and after")
    func added() {
        let after = Self.library + [Self.subscription("F", "1", "Streaming"), Self.subscription("G", "90", "AI tools")]
        for name in ["A", "B", "C", "D", "E"] { #expect(tick(name, after) == name) }
        #expect(category("AI tools", piece: "B", after) == ("AI tools", "AI tools", "B"))
    }

    @Test("A removed pick stays cleared if its old drawing place is reused")
    func nothing() {
        let empty = Self.ledger([]).homeBreakdown
        let slice = before.slices.first!
        let item = slice.items[0]
        let picks: [HomePick] = [.none, .subscription(item.id), .arc(slice.id), .category(slice.id, piece: .subscription(item.id))]
        for pick in picks {
            #expect(pick.retained(in: empty) == .none)
            #expect(pick.retained(in: empty).retained(in: before) == .none)
        }
    }

    @Test("The rest of a crowded category stays the rest, while there is one")
    func rest() {
        let many = (0..<8).map { Self.subscription("S\($0)", "\(20 - $0)", "Streaming") }
        let old = Self.ledger(many).homeBreakdown
        let last = CategoryPiece.most - 1
        let slice = old.slices[0]
        let whole = HomePick.category(slice.id, piece: nil)
        func follow(_ piece: Int, _ after: [Subscription]) -> HomePick {
            HomePick.category(slice.id, piece: .init(piece, in: slice)).retained(in: Self.ledger(after).homeBreakdown)
        }
        #expect(follow(last, Array(many.dropLast())) == .category(slice.id, piece: .remaining))
        #expect(follow(last, Array(many.prefix(6))) == whole)
        // One that a dearer subscription pushes into the rest.
        #expect(follow(last - 1, many + [Self.subscription("T", "99", "Streaming")]) == whole)
    }

    @Test("The picked month stays selected even if the library is empty")
    func month() {
        let empty = Self.ledger([])
        let picked = Self.day(2025, 9, 1)
        let month = SharedMonth(picked, calendar: Self.calendar)
        #expect(HomePick.month(month).retained(in: empty.homeBreakdown) == .month(month))
        #expect(HomeFigures(ledger: empty, month: picked).month == picked)
        #expect(MonthsYear(ledger: empty, year: 2025).columns.count == MonthsGeometry.columns)
        #expect(MonthsYear(ledger: Self.ledger(Self.library), year: 2025).columns.count == MonthsGeometry.columns)
        _ = MonthPickerModel(ledger: empty, picked: picked)
    }

    @Test("A picked month keeps its column when the time zone crosses a month and year")
    func monthTimeZone() throws {
        let start = Self.day(2026, 1, 1)
        let picked = SharedMonth(start, calendar: Self.calendar)
        var west = Self.calendar
        west.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        #expect(SharedMonth(start, calendar: west) == SharedMonth(year: 2025, index: 11))

        let library = Ledger(document: Self.ledger(Self.library).document, today: start, calendar: west)
        let figures = HomeFigures(ledger: library, month: picked.start(in: west))
        let plot = MonthsYear(ledger: library, year: picked.year)
        let index = try #require(plot.columnIndex(for: picked))
        #expect(index == 0)
        #expect(plot.columns[index].start == figures.month)
        #expect(SharedMonth(figures.month, calendar: west) == picked)
        #expect(MonthsYear(ledger: library, year: 2025).columnIndex(for: picked) == nil)
    }

    @Test("The dropdown and card's month changes only when the user changes it")
    func homeMonths() {
        let december = SharedMonth(year: 2026, index: 11)
        let march = SharedMonth(year: 2026, index: 2)
        let august = SharedMonth(year: 2025, index: 7)
        let years = 2025...2027
        var months = HomeMonths()
        #expect(months.month(current: december) == december)

        // Chosen in the dropdown, on Category: clearing a pick there never touches it.
        months.choose(march, current: december, onMonths: false)
        #expect(months.month(current: december) == march)
        #expect(months.year(pick: .none, current: december) == 2026)

        // On Months a column tapped or scrubbed is the user's change too.
        months.light(august, current: december)
        #expect(months.month(current: december) == august)
        #expect(months.year(pick: .month(august), current: december) == 2025)
        // Tapping outside unlights it: the month and the year stay.
        #expect(months.month(current: december) == august)
        #expect(months.year(pick: .none, current: december) == 2025)

        // The year buttons change the year at rest; the month stays.
        #expect(months.stepYear(1, from: 2025, years: years) == 2026)
        #expect(months.stepYear(1, from: 2026, years: years) == 2027)
        #expect(months.month(current: december) == august)
        #expect(months.year(pick: .none, current: december) == 2027)

        // Leaving Home keeps the month; Months shows its year again.
        months.leaveHome()
        #expect(months.month(current: december) == august)
        #expect(months.year(pick: .none, current: december) == 2025)

        // "This month" in the dropdown returns to today, and then follows it.
        months.choose(december, current: december, onMonths: true)
        #expect(months.picked == nil)
        let january = SharedMonth(year: 2027, index: 0)
        #expect(months.month(current: january) == january)
        #expect(months.displayedPick(.month(december), current: january) == .month(january))
        #expect(months.year(pick: .month(december), current: january) == 2027)
        #expect(months.year(pick: .none, current: january) == 2027)
        #expect(months.stepYear(-1, from: 2027, years: 2025...2028) == 2026)
        #expect(months.year(pick: .none, current: january) == 2026)
    }
}
