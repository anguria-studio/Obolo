import Foundation
import OboloCore
import Testing

@Suite("All's list")
struct AllModelTests {
    private static let locale = Locale(identifier: "it_IT")
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static func one(
        _ name: String, _ category: String, _ price: String, _ currency: String = "EUR", cycle: BillingCycle = .monthly,
        next: Date? = day(2026, 12, 20), status: Status = .active, ends: Date? = nil, isEstimate: Bool = false
    ) -> Subscription {
        Subscription(
            name: name, categoryID: Category.seeded.first(named: category)!.id,
            price: Decimal(string: price, locale: Locale(identifier: "en_US_POSIX"))!, currency: currency, cycle: cycle,
            anchorDate: next.map { BillingDay($0, calendar: calendar) }, status: status,
            billingStoppedOn: status.isBilling ? nil : BillingDay(day(2026, 11, 1), calendar: calendar),
            endsOn: ends.map { BillingDay($0, calendar: calendar) }, isEstimate: isEstimate, createdAt: day(2026, 1, 1)
        )
    }

    private static func ledger(_ subscriptions: [Subscription]) -> Ledger {
        Ledger(
            document: StoreDocument(
                subscriptions: subscriptions, categories: Category.seeded,
                rates: RateTable(base: "EUR", rates: ["USD": Rate(value: 0.5, updatedAt: day(2026, 11, 1))]),
                settings: Settings(baseCurrency: "EUR")
            ),
            today: day(2026, 11, 30), calendar: calendar
        )
    }

    private static let library = ledger([
        one("Basic-Fit", "Fitness & health", "15", next: day(2026, 12, 1)),
        one("ChatGPT", "AI tools", "200", "USD", next: day(2026, 12, 7)),
        one("Claude", "AI tools", "20", next: day(2026, 12, 8)),
        one("Apple", "Software", "99", cycle: .yearly, next: day(2027, 8, 14)),
        one("Undated", "Music", "10", next: nil),
        one("Francs", "Music", "9", "CHF", next: day(2026, 12, 3)),
        one("Old", "Streaming", "5", status: .cancelled, ends: day(2026, 12, 20)),
        one("Gone", "AI tools", "6", status: .cancelled, ends: day(2026, 11, 30)),
    ])

    private func names(_ sort: AllSort, reversed: Bool = false, _ filter: PhoneAllFilter = .active, query: String = "") -> [String] {
        AllContents(ledger: Self.library, filter: filter, sorting: AllSorting(sort, reversed: reversed), query: query)
            .groups.flatMap { $0.rows.map(\.name) }
    }

    private func text(_ name: String, _ sort: AllSort = .nextPayment, in ledger: Ledger = library) -> AllCardText {
        AllCardText(ledger.summaries.first { $0.name == name }!, sort: sort, ledger: ledger, locale: Self.locale)
    }

    // MARK: Sorts

    @Test("Next payment both ways, without a date last")
    func nextPayment() {
        #expect(names(.nextPayment) == ["Basic-Fit", "Francs", "ChatGPT", "Claude", "Apple", "Undated"])
        // Turned around, Later comes first, still ending with what has no date.
        #expect(names(.nextPayment, reversed: true) == ["Apple", "Claude", "Undated", "ChatGPT", "Francs", "Basic-Fit"])
    }

    @Test("Due soon and Later: only by next payment, for Active, when something is due")
    func dueSoon() {
        func groups(_ ledger: Ledger, _ sort: AllSort = .nextPayment, reversed: Bool = false, _ filter: PhoneAllFilter = .active, query: String = "") -> [AllContents.Group] {
            AllContents(ledger: ledger, filter: filter, sorting: AllSorting(sort, reversed: reversed), query: query).groups
        }
        let both = groups(Self.library)
        #expect(both.map(\.label) == [.dueSoon, .later])
        #expect(both[0].rows.map(\.name) == ["Basic-Fit", "Francs", "ChatGPT"])
        #expect(both[1].rows.map(\.name) == ["Claude", "Apple", "Undated"])
        // The charges, converted; the one without a rate is left out, as the Mac does.
        #expect(both[0].due?.total == 115 && both[0].due?.excludedCount == 1 && both[1].due == nil)
        #expect(groups(Self.library, reversed: true).map(\.label) == [.later, .dueSoon])
        for sort in [AllSort.price, .name] { #expect(groups(Self.library, sort).map(\.label) == [nil]) }
        #expect(groups(Self.library, .nextPayment, reversed: false, .inactive).map(\.label) == [nil])
        #expect(groups(Self.library, query: "a").map(\.label) == [nil])
        // Nothing due, everything due, and only a charge that cannot be converted.
        #expect(groups(Self.ledger([Self.one("A", "Music", "1")])).map(\.label) == [nil])
        let soon = Self.day(2026, 12, 1)
        #expect(groups(Self.ledger([Self.one("A", "Music", "1", next: soon)])).map(\.label) == [.dueSoon])
        let francs = groups(Self.ledger([Self.one("A", "Music", "1", "CHF", next: soon)]))
        #expect(francs[0].due != nil && francs[0].due?.total == nil)
        // A yearly one counts with its whole charge.
        #expect(groups(Self.ledger([Self.one("A", "Music", "120", cycle: .yearly, next: soon)]))[0].due?.total == 120)
        for group in both { for row in group.rows { #expect((text(row.name).dateTone == .soon) == (group.label == .dueSoon)) } }
    }

    @Test("Price is the monthly cost in the base currency, unknown last")
    func price() {
        #expect(names(.price) == ["ChatGPT", "Claude", "Basic-Fit", "Undated", "Apple", "Francs"])
        #expect(names(.price, reversed: true) == ["Apple", "Undated", "Basic-Fit", "Claude", "ChatGPT", "Francs"])
    }

    @Test("Name both ways")
    func name() {
        let forward = ["Apple", "Basic-Fit", "ChatGPT", "Claude", "Francs", "Undated"]
        #expect(names(.name) == forward)
        #expect(names(.name, reversed: true) == forward.reversed())
    }

    @Test("Category: biggest total first, as Home, and inside each the biggest first")
    func category() {
        let contents = AllContents(ledger: Self.library, filter: .active, sorting: AllSorting(.category))
        #expect(contents.groups.map { $0.category!.name } == Self.library.homeBreakdown.slices.map(\.category.name))
        #expect(contents.groups.map { $0.rows.map(\.name) } == [["ChatGPT", "Claude"], ["Basic-Fit"], ["Undated", "Francs"], ["Apple"]])
        // A row without a rate is left out of its group's total.
        #expect(contents.groups.map(\.total) == [120, 15, 10, Decimal(string: "8.25")])
        for (group, slice) in zip(contents.groups, Self.library.homeBreakdown.slices) {
            #expect(group.total == slice.monthly && abs(group.share! - slice.share) < 0.000_1)
        }
        #expect(names(.category, reversed: true) == ["Apple", "Undated", "Francs", "Basic-Fit", "Claude", "ChatGPT"])
    }

    @Test("Cancelled: by end date, the latest first, and no date last")
    func endDates() {
        let ledger = Self.ledger([
            Self.one("None", "Music", "1", status: .cancelled), Self.one("Also none", "Music", "1", status: .cancelled),
            Self.one("Past", "Music", "1", status: .cancelled, ends: Self.day(2025, 9, 5)),
            Self.one("Left", "Music", "1", status: .cancelled, ends: Self.day(2026, 12, 25)),
            Self.one("Left too", "Music", "1", status: .cancelled, ends: Self.day(2026, 12, 25)),
            Self.one("Active", "Music", "1"),
        ])
        func names(reversed: Bool) -> [String] {
            AllContents(ledger: ledger, filter: .inactive, sorting: AllSorting(.nextPayment, reversed: reversed)).groups.flatMap { $0.rows.map(\.name) }
        }
        #expect(names(reversed: false) == ["Left", "Left too", "Past", "Also none", "None"])
        #expect(names(reversed: true) == ["Past", "Left", "Left too", "Also none", "None"])
        // A search spans both lists, and keeps All's own order.
        let found = AllContents(ledger: ledger, filter: .inactive, sorting: AllSorting(), query: "a").groups.flatMap { $0.rows.map(\.name) }
        #expect(found.first == "Active")
    }

    @Test("Category for Cancelled: the categories' own order, without totals")
    func inactive() {
        for reversed in [false, true] {
            let contents = AllContents(ledger: Self.library, filter: .inactive, sorting: AllSorting(.category, reversed: reversed))
            let order = contents.groups.map { $0.category!.sortOrder }
            #expect(order == (reversed ? order.sorted(by: >) : order.sorted()))
            #expect(contents.groups.allSatisfy { $0.total == nil && $0.share == nil && $0.rows.count == 1 })
            #expect(contents.groups.count == 2)
        }
        #expect(names(.name, .inactive) == ["Gone", "Old"])
    }

    @Test("A group whose only rows have no rate comes last, without a figure")
    func unknownGroup() {
        let ledger = Self.ledger([Self.one("Francs", "Music", "900", "CHF"), Self.one("One", "Other", "1")])
        for reversed in [false, true] {
            let contents = AllContents(ledger: ledger, filter: .active, sorting: AllSorting(.category, reversed: reversed))
            #expect(contents.groups.map { $0.category!.name } == ["Other", "Music"])
            #expect(contents.groups[1].total == nil && contents.groups[1].share == nil)
        }
    }

    @Test("Picking the current sort turns it around, another starts its own way, and it is kept")
    func picking() {
        var sorting = AllSorting()
        #expect(sorting.sort == .nextPayment && !sorting.reversed)
        sorting = sorting.picking(.price)
        #expect(sorting == AllSorting(.price))
        sorting = sorting.picking(.price)
        #expect(sorting == AllSorting(.price, reversed: true))
        #expect(AllSorting(rawValue: sorting.rawValue) == sorting)
        #expect(sorting.picking(.price) == AllSorting(.price) && sorting.picking(.name) == AllSorting(.name))
        #expect(AllSorting(rawValue: "nonsense") == nil)
        #expect(AllSort.allCases.map { $0.word(reversed: false) } == ["soonest", "highest", "biggest", "A–Z"])
        #expect(AllSort.allCases.map { $0.word(reversed: true) } == ["latest", "lowest", "smallest", "Z–A"])
        // In Cancelled only the first one is another, by the same kept sort.
        #expect(AllSort.allCases.map { $0.title(cancelled: true) } == ["End date", "Price", "Category", "Name"])
        #expect(AllSort.allCases.map { $0.title(cancelled: false) } == ["Next payment", "Price", "Category", "Name"])
        #expect(AllSort.allCases.map { $0.word(reversed: false, cancelled: true) } == ["latest", "highest", "biggest", "A–Z"])
        #expect(AllSort.allCases.map { $0.word(reversed: true, cancelled: true) } == ["earliest", "lowest", "smallest", "Z–A"])
    }

    // MARK: Search and total

    @Test("Search spans both filters, by name")
    func search() {
        #expect(names(.name, query: "o") == ["Gone", "Old"])
        #expect(names(.name, .inactive, query: " CLAUDE ") == ["Claude"])
        #expect(AllContents(ledger: Self.library, filter: .active, sorting: AllSorting(), query: "zzz").isEmpty)
        #expect(names(.name, query: "  ").count == 6)
    }

    @Test("The total and the counts are the Mac's")
    func totals() {
        let contents = AllContents(ledger: Self.library, filter: .active, sorting: AllSorting())
        #expect(contents.monthly.total == Self.library.monthlyTotal && contents.monthly.excludedCount == 1)
        #expect(contents.activeCount == 6 && contents.inactiveCount == 2)
        #expect(AllContents(ledger: Self.library, filter: .inactive, sorting: AllSorting()).monthly.total == 0)
        let empty = AllContents(ledger: Self.ledger([]), filter: .active, sorting: AllSorting())
        #expect(empty.isEmpty && empty.activeCount == 0)
        let francs = Self.ledger([Self.one("Francs", "Music", "9", "CHF")])
        #expect(AllContents(ledger: francs, filter: .active, sorting: AllSorting()).monthly.total == nil)
    }

    // MARK: Cards

    @Test("Dates: relative within a week, absolute after it, and what stands in for one")
    func dates() {
        #expect(text("Basic-Fit").date == "Tomorrow" && text("Basic-Fit").dateTone == .soon)
        #expect(text("ChatGPT").date == "In 7 days" && text("ChatGPT").dateTone == .soon)
        #expect(text("Claude").date == "8 dic" && text("Claude").dateTone == .plain)
        #expect(text("Apple").date == "14 ago 2027")
        #expect(text("Undated").date == "–" && text("Undated").dateTone == .missing)
        // Without a rate it still has its date.
        #expect(text("Francs").date == "In 3 days")
        #expect(text("Old").date == "Ends 20 dic" && text("Old").dateTone == .ended)
        // An end that is today has passed.
        #expect(text("Gone").date == "Ended 30 nov" && text("Gone").dateTone == .ended)
        let ledger = Self.ledger([
            Self.one("P", "Music", "1", status: .cancelled, ends: Self.day(2025, 9, 5)),
            Self.one("N", "Music", "1", status: .cancelled),
            Self.one("T", "Music", "1", next: Self.day(2026, 12, 5), status: .trial),
            Self.one("U", "Music", "1", next: nil, status: .trial),
        ])
        #expect(text("T", in: ledger).date == "Trial · In 5 days" && text("T", in: ledger).dateTone == .soon)
        #expect(text("U", in: ledger).date == "–")
        #expect(text("P", in: ledger).date == "Ended 5 set 2025" && text("P", in: ledger).dateTone == .ended)
        #expect(text("N", in: ledger).date == "Cancelled" && text("N", in: ledger).dateTone == .ended)
    }

    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{a0}", with: " ") }

    @Test("The charge, with the monthly cost under it when that is something else")
    func amounts() {
        #expect(plain(text("Basic-Fit").amount) == "15,00 €" && text("Basic-Fit").period == "/mo" && text("Basic-Fit").note == nil)
        #expect(plain(text("ChatGPT").amount) == "200,00 $" && plain(text("ChatGPT").note) == "100,00 € / mo")
        #expect(text("Apple").period == "/yr" && plain(text("Apple").note) == "8,25 € / mo")
        #expect(text("Francs").note == nil && text("Francs").noteIsMissing)
        #expect(text("Old").note == nil && !text("Old").noteIsMissing)
    }

    @Test("By price it is the other way round")
    func priceAmounts() {
        #expect(plain(text("ChatGPT", .price).amount) == "100,00 €" && plain(text("ChatGPT", .price).note) == "200,00 $ / mo")
        #expect(text("Apple", .price).period == "/mo" && plain(text("Apple", .price).note) == "99,00 € / yr")
        #expect(text("Basic-Fit", .price).note == nil)
        #expect(text("Francs", .price).amount == nil && text("Francs", .price).note != nil)
        #expect(plain(text("Old", .price).amount) == "5,00 €")
    }

    @Test("What VoiceOver reads")
    func spoken() {
        #expect(plain(text("ChatGPT").spoken) == "AI tools, In 7 days, 200,00 dollari statunitensi a month, 100,00 euro a month")
        #expect(text("Undated").spoken.contains("no payment date"))
        #expect(text("Francs").spoken.hasSuffix("no exchange rate"))
        let ledger = Self.ledger([Self.one("E", "Music", "3", cycle: .quarterly, isEstimate: true)])
        #expect(text("E", in: ledger).spoken.contains("about 3,00 euro every 3 months"))
    }

    @Test("A card on its way out is left out of the list, its totals and its counts")
    func hiding() {
        let claude = Self.library.summaries.first { $0.name == "Claude" }!.id
        let old = Self.library.summaries.first { $0.name == "Old" }!.id
        let shown = AllContents(ledger: Self.library, filter: .active, sorting: AllSorting(.name))
        let hidden = AllContents(ledger: Self.library, filter: .active, sorting: AllSorting(.name), hiding: [claude, old])
        #expect(hidden.groups.flatMap { $0.rows.map(\.name) } == ["Apple", "Basic-Fit", "ChatGPT", "Francs", "Undated"])
        #expect(hidden.activeCount == shown.activeCount - 1 && hidden.inactiveCount == shown.inactiveCount - 1)
        #expect(hidden.monthly.total == shown.monthly.total.map { $0 - 20 })
        // In a search too.
        let found = AllContents(ledger: Self.library, filter: .active, sorting: AllSorting(.name), query: "cl", hiding: [claude])
        #expect(found.isEmpty)
    }
}
