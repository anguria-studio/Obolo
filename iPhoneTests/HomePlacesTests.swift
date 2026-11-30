import Foundation
import OboloCore
import Testing

/// A pick follows its subscription or category when the library changes under it.
@Suite("Home picks follow the library")
struct HomePlacesTests {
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
        let new = Self.ledger(after).homeBreakdown
        let place = before.railItems.firstIndex { $0.name == name }
        return HomePlaces(tick: place).followed(from: before, to: new).tick.map { new.railItems[$0].name }
    }

    /// The category picked by its arc and by its slab, and the lit piece's subscription.
    private func category(_ name: String, piece: String? = nil, _ after: [Subscription]) -> (arc: String?, slab: String?, piece: String?) {
        let new = Self.ledger(after).homeBreakdown
        let place = before.slices.firstIndex { $0.category.name == name }!
        let lit = piece.flatMap { piece in before.slices[place].items.firstIndex { $0.name == piece } }
        let next = HomePlaces(arc: place, slab: place, piece: lit).followed(from: before, to: new)
        return (
            next.arc.map { new.slices[$0].category.name },
            next.slab.map { new.slices[$0].category.name },
            next.slab.flatMap { slab in next.piece.map { new.slices[slab].items[$0].name } }
        )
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

    @Test("Everything removed, nothing picked, and places already past the end")
    func nothing() {
        #expect(tick("A", []) == nil)
        #expect(category("AI tools", piece: "A", []) == (nil, nil, nil))
        let empty = Self.ledger([]).homeBreakdown
        #expect(HomePlaces().followed(from: before, to: empty) == HomePlaces())
        let past = HomePlaces(tick: 99, arc: 99, slab: 99, piece: 99)
        #expect(past.followed(from: before, to: before) == HomePlaces())
        #expect(past.followed(from: empty, to: before) == HomePlaces())
        #expect(HomePlaces(slab: 0, piece: 99).followed(from: before, to: before) == HomePlaces(slab: 0))
    }

    @Test("The rest of a crowded category stays the rest, while there is one")
    func rest() {
        let many = (0..<8).map { Self.subscription("S\($0)", "\(20 - $0)", "Streaming") }
        let old = Self.ledger(many).homeBreakdown
        let last = CategoryPiece.most - 1
        func follow(_ piece: Int, _ after: [Subscription]) -> HomePlaces {
            HomePlaces(slab: 0, piece: piece).followed(from: old, to: Self.ledger(after).homeBreakdown)
        }
        #expect(follow(last, Array(many.dropLast())) == HomePlaces(slab: 0, piece: last))
        #expect(follow(last, Array(many.prefix(6))) == HomePlaces(slab: 0))
        // One that a dearer subscription pushes into the rest.
        #expect(follow(last - 1, many + [Self.subscription("T", "99", "Streaming")]) == HomePlaces(slab: 0))
    }

    @Test("The picked month is a date: it needs no following, even in an empty library")
    func month() {
        let empty = Self.ledger([])
        let picked = Self.day(2025, 9, 1)
        #expect(HomeFigures(ledger: empty, month: picked).month == picked)
        #expect(MonthsYear(ledger: empty, year: 2025).columns.count == MonthsGeometry.columns)
        #expect(MonthsYear(ledger: Self.ledger(Self.library), year: 2025).columns.count == MonthsGeometry.columns)
        _ = MonthPickerModel(ledger: empty, picked: picked)
    }
}
