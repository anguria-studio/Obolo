import Foundation
import OboloCore
import Testing

@Suite("Calendar")
struct CalendarModelTests {
    private static let locale = Locale(identifier: "en_GB")

    private static func calendar(firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar().date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static func billing(_ date: Date) -> BillingDay { BillingDay(date, calendar: calendar()) }

    private static func plan(
        _ name: String, _ price: Decimal = 10, _ currency: String = "EUR", cycle: BillingCycle = .monthly, on anchor: Date,
        change: (inout Subscription) -> Void = { _ in }
    ) -> Subscription {
        var subscription = Subscription(
            name: name, categoryID: Category.seeded.first(named: "AI tools")!.id, price: price, currency: currency,
            cycle: cycle, anchorDate: billing(anchor), createdAt: day(2025, 1, 1)
        )
        change(&subscription)
        return subscription
    }

    private static func ledger(_ subscriptions: [Subscription], today: Date = day(2026, 11, 24)) -> Ledger {
        Ledger(
            document: StoreDocument(
                subscriptions: subscriptions, categories: Category.seeded,
                rates: RateTable(base: "EUR", rates: ["USD": Rate(value: 0.5, updatedAt: today)]), settings: Settings(baseCurrency: "EUR")
            ),
            today: today, calendar: calendar()
        )
    }

    private static func month(_ subscriptions: [Subscription], _ date: Date = day(2026, 11, 1)) -> CalendarMonth {
        CalendarMonth(month: date, ledger: ledger(subscriptions), locale: locale)
    }

    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{a0}", with: " ") }

    // MARK: Days

    @Test("Six weeks, from the locale's first weekday", arguments: [1, 2])
    func grid(firstWeekday: Int) {
        let calendar = Self.calendar(firstWeekday: firstWeekday)
        // 28 days (starting on both first weekdays), 29, 30 and 31.
        let months = [(2027, 2, 28), (2026, 2, 28), (2028, 2, 29), (2026, 11, 30), (2026, 8, 31), (2026, 3, 31), (2026, 10, 31)]
        for (year, number, length) in months {
            let days = CalendarMonth.dates(of: Self.day(year, number, 15), calendar: calendar)
            #expect(days.count == 42)
            #expect(calendar.component(.weekday, from: days[0]) == firstWeekday)
            let own = days.count { calendar.isDate($0, equalTo: Self.day(year, number, 1), toGranularity: .month) }
            #expect(own == length)
            // The month begins in the first week, and the days follow each other.
            #expect(days.prefix(7).contains(Self.day(year, number, 1)))
            let follow = zip(days, days.dropFirst()).allSatisfy { calendar.date(byAdding: .day, value: 1, to: $0) == $1 }
            #expect(follow)
        }
        #expect(CalendarMonth.weekdays(calendar).count == 7)
        #expect(CalendarMonth.weekdays(calendar).first == calendar.veryShortStandaloneWeekdaySymbols[firstWeekday - 1])
    }

    @Test("A clock change does not move a day")
    func clockChange() {
        let days = CalendarMonth.dates(of: Self.day(2026, 10, 1), calendar: Self.calendar())
        let starts = days.allSatisfy { $0 == Self.calendar().startOfDay(for: $0) }
        #expect(starts)
    }

    @Test("One or two logos, then the first and how many more", arguments: [0, 1, 2, 3, 12])
    func cell(count: Int) {
        let plans = (0..<count).map { Self.plan(String(UnicodeScalar(UInt8(65 + $0))), on: Self.day(2026, 1, 19)) }
        let month = Self.month(plans.reversed())
        let cell = month.day(Self.day(2026, 11, 19))!
        #expect(cell.payments.count == count)
        let names = cell.logos.map(\.name)
        switch count {
        case 0: #expect(names.isEmpty && cell.more == 0)
        // As the list: by name.
        case 1: #expect(names == ["A"] && cell.more == 0)
        case 2: #expect(names == ["A", "B"] && cell.more == 0)
        case 3: #expect(names == ["A"] && cell.more == 2)
        default: #expect(names == ["A"] && cell.more == 11)
        }
        let all = (0..<count).map { String(UnicodeScalar(UInt8(65 + $0))) }.joined(separator: " and ")
        #expect(cell.spoken == (count == 0 ? "19 November" : "19 November, \(all)"))
        #expect(month.count == count)
    }

    @Test("A square per cycle's group, however many charges")
    func squares() {
        let anchor = Self.day(2026, 11, 5)
        func squares(_ cycles: BillingCycle...) -> [Bool] {
            let plans = cycles.enumerated().map { Self.plan("\($0.offset)", cycle: $0.element, on: anchor) }
            let cell = Self.month(plans).day(anchor)!
            return [cell.hasMonthly, cell.hasLonger]
        }
        #expect(squares() == [false, false])
        #expect(squares(.weekly) == [true, false] && squares(.monthly) == [true, false] && squares(.weekly, .monthly, .monthly) == [true, false])
        #expect(squares(.quarterly) == [false, true] && squares(.yearly) == [false, true] && squares(.everyTwoYears) == [false, true])
        #expect(squares(.monthly, .yearly, .quarterly) == [true, true])
    }

    @Test("Outside the month a day has nothing, and nothing to pick")
    func outside() {
        let month = Self.month([Self.plan("A", on: Self.day(2026, 1, 1))])
        let first = month.days.last { $0.date == Self.day(2026, 12, 1) }!
        #expect(!first.isInMonth && first.payments.isEmpty && first.logos.isEmpty && !first.hasMonthly)
        #expect(month.day(Self.day(2026, 12, 1)) == nil && month.day(nil) == nil)
        let todays = month.days.filter(\.isToday).map(\.date)
        #expect(todays == [Self.day(2026, 11, 24)])
        // Today in another month's margin is not marked.
        let margin = Self.month([], Self.day(2026, 12, 1)).days.filter(\.isToday)
        #expect(margin.isEmpty)
        #expect(month.day(Self.day(2026, 11, 24))?.spoken == "24 November, today")
    }

    // MARK: Picking

    @Test("Opens on this month with today picked, and always has a day there")
    func opening() {
        var pick = CalendarPick(today: Self.day(2026, 11, 24).addingTimeInterval(40_000), calendar: Self.calendar())
        #expect(pick.month == Self.day(2026, 11, 1) && pick.day == Self.day(2026, 11, 24) && pick.isThisMonth)
        // The picked day again does nothing, and a day of another month neither.
        #expect(!pick.pick(Self.day(2026, 11, 24)) && !pick.pick(Self.day(2026, 12, 1)) && pick.day == Self.day(2026, 11, 24))
        #expect(pick.pick(Self.day(2026, 11, 25)) && pick.day == Self.day(2026, 11, 25))
    }

    @Test("Another month has nothing picked; coming back picks today")
    func leaving() {
        var pick = CalendarPick(today: Self.day(2026, 11, 24), calendar: Self.calendar())
        pick.pick(Self.day(2026, 11, 25))
        pick.show(Self.day(2026, 12, 9))
        #expect(pick.month == Self.day(2026, 12, 1) && pick.day == nil && !pick.isThisMonth)
        #expect(pick.pick(Self.day(2026, 12, 3)) && pick.day == Self.day(2026, 12, 3))
        // The same month again keeps it.
        pick.show(Self.day(2026, 12, 20))
        #expect(pick.day == Self.day(2026, 12, 3))
        pick.show(Self.day(2027, 1, 1))
        #expect(pick.day == nil)
        pick.show(Self.day(2026, 11, 2))
        #expect(pick.day == Self.day(2026, 11, 24))
        pick.show(Self.day(2030, 5, 1))
        pick.showToday()
        #expect(pick.month == Self.day(2026, 11, 1) && pick.day == Self.day(2026, 11, 24))
    }

    @Test("At midnight what was on today goes with it, and anything else stays")
    func midnight() {
        func pick(_ change: (inout CalendarPick) -> Void = { _ in }) -> CalendarPick {
            var pick = CalendarPick(today: Self.day(2026, 11, 30), calendar: Self.calendar())
            change(&pick)
            pick.advance(to: Self.day(2026, 12, 1).addingTimeInterval(5))
            return pick
        }
        let onToday = pick()
        #expect(onToday.month == Self.day(2026, 12, 1) && onToday.day == Self.day(2026, 12, 1))
        let elsewhere = pick { $0.pick(Self.day(2026, 11, 10)) }
        #expect(elsewhere.month == Self.day(2026, 11, 1) && elsewhere.day == Self.day(2026, 11, 10) && !elsewhere.isThisMonth)
        // The month on screen becomes this one.
        #expect(pick { $0.show(Self.day(2026, 12, 1)) }.day == Self.day(2026, 12, 1))
        let chosen = pick { $0.show(Self.day(2026, 12, 1)); $0.pick(Self.day(2026, 12, 9)) }
        #expect(chosen.day == Self.day(2026, 12, 9))
        let far = pick { $0.show(Self.day(2027, 3, 1)) }
        #expect(far.day == nil && far.month == Self.day(2027, 3, 1))
        // The same day again changes nothing.
        var same = CalendarPick(today: Self.day(2026, 11, 30), calendar: Self.calendar())
        same.pick(Self.day(2026, 11, 2))
        same.advance(to: Self.day(2026, 11, 30).addingTimeInterval(80_000))
        #expect(same.day == Self.day(2026, 11, 2))
    }

    // MARK: Changing month

    @Test("An ordinary swipe turns one month, a hard flick several, and a short one none")
    func paging() {
        func pages(_ offset: CGFloat, _ velocity: CGFloat) -> Int { CalendarPaging.pages(offset: offset, velocity: velocity, width: 402) }
        #expect(pages(0, 0) == 0 && pages(-120, 0) == 0 && pages(60, 0) == 0)
        // Past halfway, or carried there.
        #expect(pages(-210, 0) == 1 && pages(210, 0) == -1 && pages(-60, -500) == 1 && pages(60, 500) == -1)
        // As fast as a finger usually goes.
        #expect(pages(-150, -1200) == 1 && pages(-200, -2400) == 1 && pages(180, 2600) == -1)
        #expect(pages(-200, -4000) == 5 && pages(200, 4000) == -5)
        #expect(pages(-200, -40_000) == 12 && pages(200, 40_000) == -12)
        // Dragged past halfway, then taken back.
        #expect(pages(-260, 150) == 0 && pages(-380, 2000) == 0)
        #expect(CalendarPaging.pages(offset: -100, velocity: -900, width: 0) == 0)
    }

    @Test("Only the pages in view are drawn")
    func visiblePages() {
        #expect(CalendarPaging.visible(offset: 0, width: 402) == [0])
        #expect(CalendarPaging.visible(offset: -100, width: 402) == [0, 1] && CalendarPaging.visible(offset: 100, width: 402) == [-1, 0])
        #expect(CalendarPaging.visible(offset: 402, width: 402) == [-1] && CalendarPaging.visible(offset: 1300, width: 402) == [-4, -3])
    }

    @Test("The panel reaches five years ahead, and the shown month's year; Home's stays")
    func panel() {
        let ledger = Self.ledger([Self.plan("A", on: Self.day(2025, 8, 14))])
        #expect(MonthPickerModel(ledger: ledger, picked: nil).years == 2025...2027)
        let here = MonthPickerModel(ledger: ledger, picked: Self.day(2026, 11, 1), yearsAhead: 5)
        #expect(here.years == 2025...2031)
        let december = here.cells(year: 2027)[11]
        #expect(december.isAvailable && december.month == Self.day(2027, 12, 1))
        let before = here.cells(year: 2025).filter(\.isAvailable).map(\.month).first
        #expect(before == Self.day(2025, 8, 1))
        let far = MonthPickerModel(ledger: ledger, picked: Self.day(2040, 3, 1), yearsAhead: 5)
        #expect(far.years == 2025...2040 && far.openingYear == 2040 && far.canReturn)
        #expect(MonthPickerModel(ledger: ledger, picked: Self.day(2020, 3, 1), yearsAhead: 5).years == 2020...2031)
    }

    // MARK: The day's line

    private func line(_ date: Date, _ subscriptions: [Subscription] = []) -> CalendarDayText {
        let ledger = Self.ledger(subscriptions)
        let month = CalendarMonth(month: date, ledger: ledger, locale: Self.locale)
        return CalendarDayText(month.day(date)!, ledger: ledger, locale: Self.locale)
    }

    @Test("Today, tomorrow, within a week, and nothing otherwise")
    func dayLine() {
        #expect(line(Self.day(2026, 11, 24)).date == "Tue 24 Nov" && line(Self.day(2026, 11, 24)).when == .today)
        #expect(line(Self.day(2026, 11, 25)).when == .soon("tomorrow"))
        #expect(line(Self.day(2026, 11, 30)).when == .soon("in 6 days"))
        #expect(line(Self.day(2026, 12, 1)).when == .soon("in 7 days"))
        #expect(line(Self.day(2026, 12, 2)).when == .none)
        #expect(line(Self.day(2026, 11, 23)).when == .none && line(Self.day(2026, 11, 1)).when == .none)
        #expect(line(Self.day(2027, 2, 3)).date == "Wed 3 Feb 2027" && line(Self.day(2025, 2, 3)).date == "Mon 3 Feb 2025")
        #expect(line(Self.day(2026, 11, 24)).total == nil && line(Self.day(2026, 11, 24)).spoken == "Tue 24 Nov, today, no payments")
    }

    @Test("Totals leave out what has no rate, and say so")
    func totals() {
        let anchor = Self.day(2026, 1, 25), date = Self.day(2026, 11, 25)
        let euros = Self.plan("A", 10, on: anchor), dollars = Self.plan("B", 30, "USD", on: anchor), francs = Self.plan("C", 5, "CHF", on: anchor)
        func total(_ plans: Subscription...) -> CalendarTotal { line(date, plans).total! }
        #expect(plain(total(euros, dollars).amount) == "25.00 €" && total(euros, dollars).excluded == 0 && !total(euros, dollars).isUnknown)
        let some = total(euros, francs)
        #expect(plain(some.amount) == "10.00 €" && some.excluded == 1 && !some.isUnknown)
        let none = total(francs)
        #expect(none.amount == "–" && none.isUnknown)
        #expect(line(date, [francs]).spoken == "Wed 25 Nov, tomorrow, total unknown")
        #expect(line(date, [euros, francs]).spoken.hasPrefix("Wed 25 Nov, tomorrow, 1 without a rate, "))
        // The month's own, by the Mac's figure.
        let month = Self.month([euros, dollars, francs]), mac = Self.ledger([euros, dollars, francs]).monthTotal(containing: date)
        #expect(month.count == mac.count && month.sum.total == mac.charged && month.sum.excludedCount == mac.excludedCount)
        let empty = Self.month([euros], Self.day(2025, 1, 1))
        #expect(empty.count == 0 && empty.sum.total == 0)
    }

    // MARK: Cards

    private func card(_ plan: Subscription, _ date: Date) -> AllCardText {
        let ledger = Self.ledger([plan])
        let day = CalendarMonth(month: date, ledger: ledger, locale: Self.locale).day(date)!
        return AllCardText(day.payments[0], of: ledger.summary(id: plan.id)!, ledger: ledger, locale: Self.locale)
    }

    @Test("A card has the category, the charge with its cycle, and a foreign one in the base currency")
    func cards() {
        let date = Self.day(2026, 11, 25), anchor = Self.day(2026, 2, 25)
        let euros = card(Self.plan("A", 10, on: anchor), date)
        #expect(euros.date == "AI tools" && euros.dateTone == .plain && plain(euros.amount) == "10.00 €" && euros.period == "/mo")
        #expect(euros.note == nil && !euros.noteIsMissing && !euros.isEstimate)
        let yearly = card(Self.plan("A", 10, cycle: .yearly, on: Self.day(2025, 11, 25)), date)
        #expect(yearly.period == "/yr" && yearly.note == nil)
        let dollars = card(Self.plan("A", 30, "USD", on: anchor) { $0.isEstimate = true }, date)
        #expect(plain(dollars.note) == "15.00 €" && !dollars.noteIsMissing && dollars.isEstimate)
        #expect(dollars.spoken == "AI tools, about 30.00 US dollars a month, 15.00 euros")
        let francs = card(Self.plan("A", 5, "CHF", on: anchor), date)
        #expect(francs.note == nil && francs.noteIsMissing && francs.spoken.hasSuffix(", no exchange rate"))
    }

    @Test("A past day charges the price it had then")
    func pastPrice() {
        let plan = Self.plan("A", 20, on: Self.day(2026, 2, 25)) {
            $0.priceChanges = [PriceChange(effectiveFrom: Self.billing(Self.day(2026, 2, 25)), price: 10, currency: "USD")]
            $0.currentPriceSince = Self.billing(Self.day(2026, 8, 1))
        }
        let before = card(plan, Self.day(2026, 7, 25)), after = card(plan, Self.day(2026, 8, 25))
        #expect(before.amount == PhoneMoney.amount(10, currency: "USD", locale: Self.locale) && plain(before.note) == "5.00 €")
        #expect(plain(after.amount) == "20.00 €" && after.note == nil)
    }

    @Test("A cancelled plan's payments stay on the days they were made")
    func cancelled() {
        let plan = Self.plan("A", on: Self.day(2026, 2, 5)) {
            $0.status = .cancelled
            $0.billingStoppedOn = Self.billing(Self.day(2026, 10, 1))
        }
        #expect(Self.month([plan], Self.day(2026, 9, 1)).day(Self.day(2026, 9, 5))?.logos.first?.status == .cancelled)
        #expect(Self.month([plan], Self.day(2026, 10, 1)).count == 0)
    }
}
