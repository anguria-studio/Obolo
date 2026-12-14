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

    @Test("With no price in the base currency it says why, not that there is nothing")
    func unrated() {
        func text(_ count: Int, base: String, rated: Bool = false) -> String? {
            var rates = RateTable(base: base)
            if rated { rates.setRate(98, for: "EUR", updatedAt: Self.today) }
            let document = StoreDocument(
                subscriptions: Array(Self.ledger.document.subscriptions.prefix(count)), categories: Category.seeded,
                rates: rates, settings: Settings(baseCurrency: base)
            )
            return HomeFigures(ledger: Ledger(document: document, today: Self.today, calendar: Self.calendar)).unratedText
        }
        #expect(text(4, base: "ALL") == "The prices of your 4 subscriptions have no exchange rate to ALL.")
        #expect(text(1, base: "ALL") == "Your subscription’s price has no exchange rate to ALL.")
        #expect(text(4, base: "ALL", rated: true) == nil && text(4, base: "EUR") == nil && text(0, base: "ALL") == nil)
    }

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

    /// A category with subscriptions at these prices.
    private static func slice(_ prices: [String]) throws -> HomeBreakdown.Slice {
        let document = StoreDocument(
            subscriptions: prices.enumerated().map { subscription("Plan \($0 + 1)", $1, anchor: day(2026, 1, 3), category: "Streaming") },
            categories: Category.seeded, rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")
        )
        return try #require(Ledger(document: document, today: today, calendar: calendar).homeBreakdown.slices.first)
    }

    @Test("An open category shows six pieces at most, biggest first, and they add up", arguments: [1, 2, 6, 7, 8, 20])
    func pieces(_ count: Int) throws {
        let slice = try Self.slice((0..<count).map { "\(30 - $0).99" })
        let pieces = slice.pieces
        #expect(pieces.count == min(6, count))
        #expect(pieces.reduce(Decimal.zero) { $0 + $1.amount } == slice.monthly)
        #expect(pieces.reduce(0) { $0 + $1.count } == count)
        // Every one is a subscription of its own, but the last of more than six.
        #expect(pieces.prefix(5).allSatisfy { $0.name != nil && $0.count == 1 })
        #expect(zip(pieces.prefix(5), pieces.prefix(5).dropFirst()).allSatisfy { $0.amount > $1.amount })
        if count > 6 {
            #expect(pieces.last?.name == nil)
            #expect(pieces.last?.count == count - 5)
        } else {
            #expect(pieces.map(\.name) == slice.items.map(\.name))
        }
        // Drawn, they fill the slab's side.
        let widths = CubeGeometry.pieces(pieces.map { NSDecimalNumber(decimal: $0.amount).doubleValue })
        #expect(abs((widths.last?.u1 ?? 0) - CubeGeometry.side) < 0.001)
    }

    @Test("The readout's line: how many, the lit piece, the others, or the only one")
    func lines() throws {
        let italian = Locale(identifier: "it_IT")
        func line(_ prices: [String], _ piece: Int?) throws -> String {
            let words = try Self.slice(prices).line(piece: piece, currency: "EUR", locale: italian)
            return (words.name + words.rest).replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let eight = ["24.99", "17.99", "13.99", "7.99", "7.49", "6.99", "5.99", "7.12"]
        #expect(try line(eight, nil) == "8 subscriptions")
        #expect(try line(eight, 0) == "↳ Plan 1 · 24,99 €")
        #expect(try line(eight, 5) == "↳ 3 others · 20,10 €")
        #expect(try line(["7.99", "5.99"], nil) == "2 subscriptions")
        #expect(try line(["10.99"], nil) == "↳ Plan 1 · 10,99 €")
        #expect(try line(["10.99"], 0) == "↳ Plan 1 · 10,99 €")
        // A piece that is not there is the category.
        #expect(try line(["7.99", "5.99"], 4) == "2 subscriptions")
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

    @Test("A picked month moves the card only: the average, cube and ring stay today's")
    func pickedMonth() {
        let today = HomeFigures(ledger: Self.ledger)
        let august = HomeFigures(ledger: Self.ledger, month: Self.day(2026, 8, 5))
        #expect(august.month == Self.day(2026, 8, 1))
        #expect(!august.isCurrentMonth && today.isCurrentMonth)
        #expect(august.average == today.average)
        #expect(august.breakdown == today.breakdown)
        #expect(august.previousMonth == today.previousMonth)
        // A past month is all paid…
        #expect(august.progress.payments.contains { $0.name == "Apple Developer" })
        #expect(august.progress.toCome == 0)
        #expect(august.progress.paid == august.progress.total)
        // …and a future one all to come.
        let january = HomeFigures(ledger: Self.ledger, month: Self.day(2027, 1, 1))
        #expect(january.progress.paid == 0)
        #expect(january.progress.toCome == january.progress.total)
        #expect(january.isOtherYear && !august.isOtherYear)
    }

    @Test("The shared month maps to and from a column")
    func sharedMonth() {
        let calendar = Self.calendar
        #expect(SharedMonth.index(of: Self.day(2026, 11, 29), calendar: calendar) == 10)
        #expect(SharedMonth.month(year: 2025, index: 10, calendar: calendar) == Self.day(2025, 11, 1))
        #expect(SharedMonth.month(year: 2025, index: 40, calendar: calendar) == Self.day(2025, 12, 1))
    }

    @Test("A year of columns names each month's biggest charge")
    func year() {
        let year = MonthsYear(ledger: Self.ledger, year: 2026)
        #expect(year.columns.count == 12)
        let august = year.columns[7]
        #expect(august.largest?.name == "ChatGPT Plus")
        #expect(year.columns[10].phase == .current)
        #expect(year.columns[11].phase == .future)
        #expect(MonthsYear.years(ledger: Self.ledger) == 2025...2027)
    }

    @Test("Months' year buttons reach from the first year with payments to next year's forecast")
    func yearSteps() {
        let years = MonthsYear.years(ledger: Self.ledger)
        #expect(MonthsShownYear.canStep(-1, from: 2026, years: years))
        #expect(!MonthsShownYear.canStep(-1, from: 2025, years: years))
        // In December, the next year is still there to see; only from it is next off.
        #expect(MonthsShownYear.canStep(1, from: 2026, years: years))
        #expect(MonthsShownYear.canStep(-1, from: 2027, years: years))
        #expect(!MonthsShownYear.canStep(1, from: 2027, years: years))
        // Next year is drawn from the projected payments, every month still to come.
        let next = MonthsYear(ledger: Self.ledger, year: 2027)
        #expect(next.columns.allSatisfy { $0.phase == .future })
        #expect(next.columns.contains { $0.charged > 0 })
    }

    @Test("Months' axis is the same for every year the buttons reach")
    func sharedAxis() throws {
        let last = MonthsYear(ledger: Self.ledger, year: 2025), this = MonthsYear(ledger: Self.ledger, year: 2026)
        // 2025 has only August's 99; 2026's tallest month adds the monthly plans to it.
        #expect(last.maximum == 99)
        #expect(this.maximum == Decimal(string: "240.75"))
        // On their own the two years would have different axes…
        let own = [last, this].map { MonthsGeometry.scale(maximum: NSDecimalNumber(decimal: max($0.maximum, $0.average)).doubleValue) }
        #expect(own[0].top != own[1].top)
        // …but the axis is scaled to the tallest of them all, so it stays put.
        let axis = try MonthsYear.Axis(ledger: Self.ledger).maximum
        #expect(axis == this.maximum)
        let scale = MonthsGeometry.scale(maximum: NSDecimalNumber(decimal: axis).doubleValue)
        #expect(scale.guides == [50, 100, 150])
        // The average line too: the same y in every year, as each year's average is the Mac's.
        let y = MonthsYear.years(ledger: Self.ledger).map {
            MonthsGeometry.y(NSDecimalNumber(decimal: MonthsYear(ledger: Self.ledger, year: $0).average).doubleValue, top: scale.top)
        }
        #expect(Set(y).count == 1)
    }

    @Test("The shared scale includes a past peak and survives paging to the forecast")
    func pastPeak() async throws {
        var old = Self.subscription("Old plan", "750", anchor: Self.day(2016, 1, 1), category: "Software")
        old.status = .cancelled
        old.billingStoppedOn = BillingDay(Self.day(2016, 2, 1), calendar: Self.calendar)
        var document = Self.ledger.document
        document.upsert(old)
        let ledger = Ledger(document: document, today: Self.today, calendar: Self.calendar)
        let (axis, year) = try await MonthsYear.load(ledger: ledger, year: 2026, cachedAxis: nil)
        #expect(axis.maximum == 750)
        #expect(year.average == ledger.plottedMonths.average)
        let (reused, forecast) = try await MonthsYear.load(ledger: ledger, year: 2027, cachedAxis: axis)
        #expect(reused.maximum == axis.maximum)
        #expect(forecast.average == year.average)
        #expect(forecast.year == 2027)
    }

    @Test("A year button shows that year at rest, and clearing a pick keeps it")
    func shownYear() {
        let years = 2025...2027
        let august = SharedMonth(year: 2025, index: 7)
        var shown = MonthsShownYear()
        // At first Months follows the shared month.
        #expect(shown.year(pick: .none, shared: 2026) == 2026)
        // A lit month shows its own year, and holds it once the pick is cleared.
        shown.lit(august)
        #expect(shown.year(pick: .month(august), shared: 2026) == 2025)
        #expect(shown.year(pick: .none, shared: 2026) == 2025)
        // Buttons step from the shown year, at rest: no month comes with them.
        #expect(shown.step(1, from: 2025, years: years) == 2026)
        #expect(shown.step(1, from: 2026, years: years) == 2027)
        #expect(shown.year(pick: .none, shared: 2026) == 2027)
        #expect(shown.step(1, from: 2027, years: years) == nil)
        #expect(shown.year(pick: .none, shared: 2026) == 2027)
        #expect(shown.step(-1, from: 2025, years: years) == nil)
        // Leaving Home, or a month chosen on another chart, follows the shared month again.
        shown.follow()
        #expect(shown.year(pick: .none, shared: 2026) == 2026)
    }

    @Test("Months uses the Mac’s plotted average and peak marks, whichever year is shown")
    func peaks() {
        // A yearly charge leaves peaks outside the Mac’s window as well.
        let document = StoreDocument(
            subscriptions: [
                Self.subscription("Plan", "20.00", anchor: Self.day(2023, 1, 5), category: "AI tools"),
                Self.subscription("Yearly", "300.00", cycle: .yearly, anchor: Self.day(2023, 6, 5), category: "Software"),
            ],
            categories: Category.seeded, rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")
        )
        let ledger = Ledger(document: document, today: Self.today, calendar: Self.calendar)
        let mac = ledger.plottedMonths
        let years = MonthsYear.years(ledger: ledger).map { MonthsYear(ledger: ledger, year: $0) }
        #expect(mac.average != ledger.monthlyTotal)
        #expect(years.allSatisfy { $0.average == mac.average })
        let phone = years.flatMap(\.columns)
        for bucket in mac.timeline.buckets {
            guard let column = phone.first(where: { $0.start == bucket.start }) else { continue }
            #expect(column.isPeak == mac.isPeak(bucket), "\(bucket.start)")
            #expect(column.charged == bucket.charged)
        }
        let marked = phone.filter(\.isPeak).map(\.start)
        #expect(marked == (2023...2027).map { Self.day($0, 6, 1) })
        // Before the record there is none.
        let before = MonthsYear(ledger: ledger, year: 2022).columns.contains { $0.isPeak }
        #expect(!before)
    }

    @Test("What needs fixing: a date or a rate, of what is billed, by name; not estimates or ends")
    func attention() {
        func one(_ name: String, _ currency: String = "EUR", anchor: Date? = Self.day(2026, 1, 5), change: (inout Subscription) -> Void = { _ in }) -> Subscription {
            var result = Subscription(
                name: name, categoryID: Category.seeded[0].id, price: 5, currency: currency, cycle: .monthly,
                anchorDate: anchor.map { BillingDay($0, calendar: Self.calendar) }
            )
            change(&result)
            return result
        }
        let end = BillingDay(Self.day(2026, 12, 5), calendar: Self.calendar)
        let ledger = Ledger(
            document: StoreDocument(
                subscriptions: [
                    one("item 10", "usd"), one("Item 2", anchor: nil), one("Both", "CHF", anchor: nil), one("Fine"),
                    one("Estimate") { $0.isEstimate = true },
                    one("Trial", anchor: nil) { $0.status = .trial; $0.endsOn = end },
                    one("Ending") { $0.endsOn = end },
                    one("Gone", "CHF", anchor: nil) { $0.status = .cancelled },
                ],
                categories: Category.seeded, rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")
            ),
            today: Self.today, calendar: Self.calendar
        )
        #expect(ledger.issueRows.map(\.name) == ["Both", "Item 2", "item 10"])
        #expect(ledger.issueRows.map { $0.issue?.words } == ["No CHF rate", "No payment date", "No USD rate"])
        #expect(HomeFigures(ledger: ledger).attentionCount == 3 && ledger.fixableCount == 3)
    }

    // MARK: Month panel

    @Test("The panel offers the years Months reaches, from the record's first month")
    func panelBounds() {
        let model = MonthPickerModel(ledger: Self.ledger, picked: nil)
        #expect(model.years == 2025...2027)
        #expect(model.openingYear == 2026)
        #expect(model.hasYear(before: 2026) && model.hasYear(after: 2026))
        #expect(!model.hasYear(before: 2025) && !model.hasYear(after: 2027))
        // The record begins on 14 August 2025.
        let first = model.cells(year: 2025)
        #expect(first.count == 12)
        let closed = first.filter { !$0.isAvailable }.map(\.month)
        #expect(closed == (1...7).map { Self.day(2025, $0, 1) })
        let allOpen = model.cells(year: 2027).allSatisfy { $0.isAvailable }
        #expect(allOpen)
        // With no record there is still this month and what follows.
        let empty = Ledger(
            document: StoreDocument(subscriptions: [], categories: Category.seeded, rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")),
            today: Self.today, calendar: Self.calendar
        )
        let none = MonthPickerModel(ledger: empty, picked: nil)
        #expect(none.years == 2026...2027)
        let start = none.cells(year: 2026).first { $0.isAvailable }
        #expect(start?.month == Self.day(2026, 11, 1))
    }

    @Test("The panel marks this month and the picked one, and opens on the picked year")
    func panelStates() {
        let here = MonthPickerModel(ledger: Self.ledger, picked: nil)
        #expect(!here.canReturn)
        let november = here.cells(year: 2026)[10]
        #expect(november.isCurrent && november.isPicked && november.isAvailable)

        let away = MonthPickerModel(ledger: Self.ledger, picked: Self.day(2025, 9, 20))
        #expect(away.canReturn)
        #expect(away.openingYear == 2025)
        let picked = away.cells(year: 2025).filter { $0.isPicked }.map(\.month)
        #expect(picked == [Self.day(2025, 9, 1)])
        let current = away.cells(year: 2026).filter { $0.isCurrent }.map(\.month)
        #expect(current == [Self.day(2026, 11, 1)])
        let pickedElsewhere = away.cells(year: 2026).contains { $0.isPicked }
        #expect(!pickedElsewhere)
    }
}
