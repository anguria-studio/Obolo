import Foundation
import OboloCore
import Testing

@Suite("The form's rules")
struct FormRulesTests {
    private static let locale = Locale(identifier: "it_IT")
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func day(_ text: String) -> BillingDay { BillingDay(isoDate: text)! }
    private static let today = day("2026-11-30")
    private static let rates = RateTable(base: "EUR", rates: ["USD": Rate(value: 0.5, updatedAt: today.startOfDay(in: calendar))])

    /// Everything a subscription can hold.
    private static let full = Subscription(
        name: "Full", icon: .letter(.violet), tint: .accent, categoryID: Category.seeded[3].id, price: 12, currency: "EUR",
        priceChanges: [PriceChange(effectiveFrom: day("2025-01-10"), price: 9, currency: "EUR"), PriceChange(effectiveFrom: day("2025-07-10"), price: 11, currency: "USD")],
        currentPriceSince: day("2026-11-10"), cycle: .custom(months: 5), anchorDate: day("2025-01-10"), status: .trial,
        endsOn: day("2026-12-05"), isEstimate: true, reminderLeadDays: 5, paymentMethod: "Visa",
        manageURL: URL(string: "https://example.com/account"), website: "example.com", notes: "Note", createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    private func draft(_ subscription: Subscription = full) -> SubscriptionDraft {
        SubscriptionDraft(subscription, isNew: false, calendar: Self.calendar)
    }

    private func simple(changes: [(String, String)] = []) -> SubscriptionDraft {
        var draft = SubscriptionDraft(
            Subscription(name: "S", categoryID: Category.fallbackID, price: 9, currency: "EUR", cycle: .monthly, anchorDate: Self.day("2025-01-10")),
            isNew: false, calendar: Self.calendar
        )
        draft.priceChanges = changes.map { .init(date: Self.day($0.0), priceText: $0.1, currency: "EUR") }
        return draft
    }

    @Test("Opening and saving leaves every field as it was")
    func roundTrip() throws {
        let opened = draft()
        var saved = opened
        saved.cycle = try #require(FormCycle(opened.cycle).cycle)
        #expect(saved == opened && saved.subscription() == Self.full)
        // A field left untouched is tidied to what it already was.
        for target in [SubscriptionDraft.PriceTarget.starting] + opened.priceChanges.map({ .change($0.id) }) { saved.tidyPrice(at: target) }
        #expect(saved.subscription() == Self.full)
    }

    @Test("Each field reaches the subscription")
    func fields() throws {
        var edited = draft()
        edited.name = "  New name "
        edited.icon = .letter(.rose)
        edited.categoryID = Category.seeded[0].id
        edited.websiteText = "https://www.Netflix.com/browse"
        edited.manageURLText = "netflix.com/account"
        edited.notes = "Two\nlines"
        edited.isEstimate = false
        edited.reminderLeadDays = 7
        edited.anchorDate = Self.day("2025-02-10")
        edited.cycle = .quarterly
        edited.setCurrency("GBP")
        let saved = try #require(edited.subscription())
        #expect(saved.name == "New name" && saved.icon == .letter(.rose) && saved.categoryID == Category.seeded[0].id)
        #expect(saved.website == "netflix.com" && saved.manageURL?.absoluteString == "https://netflix.com/account")
        #expect(saved.notes == "Two\nlines" && !saved.isEstimate && saved.reminderLeadDays == 7)
        #expect(saved.anchorDate == Self.day("2025-02-10") && saved.cycle == .quarterly && saved.currency == "GBP")
        #expect(saved.id == Self.full.id && saved.paymentMethod == "Visa" && saved.createdAt == Self.full.createdAt)
        edited.hasAnchor = false
        #expect(edited.subscription()?.anchorDate == nil)
        edited.name = "  "
        #expect(edited.subscription() == nil)
    }

    // MARK: Today's price

    @Test("The amount is the price in force today: before, on and after a change")
    func todaysPrice() {
        #expect(simple().priceTarget(today: Self.today) == .starting)
        for (date, isChange) in [("2026-11-29", true), ("2026-11-30", true), ("2026-12-01", false)] {
            let draft = simple(changes: [(date, "11")])
            #expect(draft.priceTarget(today: Self.today) == (isChange ? .change(draft.priceChanges[0].id) : .starting))
        }
        // The latest that has begun, whatever the list's order; the last of two on a day.
        let several = simple(changes: [("2026-10-01", "13"), ("2025-07-01", "11"), ("2026-12-10", "15")])
        #expect(several.priceTarget(today: Self.today) == .change(several.priceChanges[0].id))
        let twice = simple(changes: [("2026-10-01", "13"), ("2026-10-01", "14")])
        #expect(twice.priceTarget(today: Self.today) == .change(twice.priceChanges[1].id))
        #expect(twice.subscription()?.price(on: Self.today.startOfDay(in: Self.calendar), calendar: Self.calendar).price == 14)
        // A row still without a price is not a price.
        #expect(simple(changes: [("2026-10-01", " ")]).priceTarget(today: Self.today) == .starting)
    }

    @Test("It edits that price and no other")
    func editsTodaysPrice() throws {
        var draft = simple(changes: [("2026-10-01", "13"), ("2026-12-10", "15")])
        let target = draft.priceTarget(today: Self.today)
        draft[priceAt: target] = "14,5"
        #expect(draft.priceText == SubscriptionDraft.format(9, currency: "EUR") && draft.priceChanges.map(\.priceText) == ["14,5", "15"])
        // A change that has gone is not written to.
        draft.priceChanges.removeAll()
        draft[priceAt: target] = "20"
        #expect(draft[priceAt: target] == "" && draft.priceText == SubscriptionDraft.format(9, currency: "EUR"))
        draft[priceAt: .starting] = "8"
        #expect(draft.subscription()?.price == 8)
    }

    @Test("A new change is on the next payment after the last date, in the same currency")
    func addsChange() {
        var draft = simple()
        let first = draft.addPriceChange(calendar: Self.calendar)
        #expect(draft.priceChanges.map(\.date) == [Self.day("2025-02-10")] && draft.priceChanges[0].id == first)
        // Yearly from a 10 January start, the next payment after 10 February is the next January's.
        draft.cycle = .yearly
        _ = draft.addPriceChange(calendar: Self.calendar)
        #expect(draft.priceChanges[1].date == Self.day("2026-01-10") && draft.priceChanges[1].currency == "EUR")
        // Without prices they are not saved, as on the Mac.
        #expect(draft.subscription()?.priceChanges.isEmpty == true)
        draft.priceChanges[0].priceText = "abc"
        #expect(draft.subscription() == nil)
    }

    // MARK: The line under the amount

    private func line(_ draft: SubscriptionDraft) -> SubscriptionDraft.PriceLine {
        let result = draft.priceLine(target: draft.priceTarget(today: Self.today), base: "EUR", rates: Self.rates, calendar: Self.calendar, locale: Self.locale)
        return .init(text: result.text.replacingOccurrences(of: "\u{a0}", with: " "), tone: result.tone)
    }

    @Test("The other period, in the base currency, or what is missing")
    func priceLine() {
        #expect(line(simple()) == .init(text: "108,00 € / yr", tone: .plain))
        var yearly = simple()
        yearly.cycle = .yearly
        #expect(line(yearly).text == "0,75 € / mo")
        var dollars = simple()
        dollars.setCurrency("USD")
        #expect(line(dollars).text == "4,50 € / mo · 54,00 € / yr")
        var francs = simple()
        francs.setCurrency("CHF")
        #expect(line(francs) == .init(text: "No CHF exchange rate", tone: .problem))
        var empty = simple()
        empty.priceText = ""
        #expect(line(empty) == .init(text: "Price is required", tone: .missing))
        #expect(line(simple(changes: [("2026-10-01", "x")])) == .init(text: "Price change needs a price", tone: .problem))
        var trial = simple()
        trial.select(.trial, today: Self.today.startOfDay(in: Self.calendar), calendar: Self.calendar)
        #expect(line(trial).text == "Free until 7 dic, then 108,00 € / yr")
        #expect(SubscriptionDraft.symbol(of: "EUR", locale: Self.locale) == "€" && SubscriptionDraft.symbol(of: "CHF", locale: Self.locale) == "CHF")
    }

    // MARK: Repeats

    @Test("Other folds onto the cycles with a name, and keeps what it opened on")
    func cycles() {
        for cycle in [BillingCycle.weekly, .monthly, .quarterly, .yearly, .everyTwoYears, .custom(months: 5), .custom(months: 36), .custom(months: 24), .custom(months: 5000)] {
            #expect(FormCycle(cycle).cycle == cycle)
        }
        func other(_ count: String, _ unit: FormCycle.Unit) -> BillingCycle? {
            var form = FormCycle(.monthly)
            form.pick(.other)
            form.countText = count
            form.unit = unit
            return form.cycle
        }
        #expect(other("1", .months) == .monthly && other("3", .months) == .quarterly && other("12", .months) == .yearly)
        #expect(other("1", .years) == .yearly && other("2", .years) == .everyTwoYears && other("24", .months) == .everyTwoYears)
        #expect(other("6", .months) == .custom(months: 6) && other("3", .years) == .custom(months: 36))
        for bad in ["", "0", "-1", "x", "1,5", "99999999999999999999"] { #expect(other(bad, .months) == nil) }
        #expect(other("1200", .months) != nil && other("101", .years) == nil)
        #expect(FormCycle(.everyTwoYears).choice == .other && FormCycle(.everyTwoYears).countText == "2" && FormCycle(.everyTwoYears).unit == .years)
        #expect(FormCycle(.custom(months: 6)).unit == .months)
    }

    // MARK: Options

    @Test("Trial asks for its end, and leaving cancelled clears the stop and the end")
    func status() {
        var draft = simple()
        let today = Self.today.startOfDay(in: Self.calendar)
        draft.select(.trial, today: today, calendar: Self.calendar)
        #expect(draft.hasEndDate && draft.endDate == Self.day("2026-12-07"))
        draft.endDate = Self.day("2026-12-20")
        draft.select(.active, today: today, calendar: Self.calendar)
        draft.select(.trial, today: today, calendar: Self.calendar)
        #expect(draft.endDate == Self.day("2026-12-20"))
        draft.status = .cancelled
        draft.hasBillingStop = true
        #expect(draft.endsText(calendar: Self.calendar, locale: Self.locale) == "Ends 20 dic")
        draft.select(.active, today: today, calendar: Self.calendar)
        #expect(!draft.hasBillingStop && !draft.hasEndDate && draft.subscription()?.endsOn == nil)
        #expect(draft.endsText(calendar: Self.calendar) == "Cancelled")
    }

    @Test("More options opens by itself when something in it is set")
    func moreOptions() {
        #expect(!simple().opensMoreOptions(defaultReminder: 2))
        func changed(_ change: (inout SubscriptionDraft) -> Void) -> Bool {
            var draft = simple()
            change(&draft)
            return draft.opensMoreOptions(defaultReminder: 2)
        }
        #expect(!changed { $0.reminderLeadDays = 2 } && changed { $0.reminderLeadDays = 1 } && changed { $0.reminderLeadDays = Subscription.noReminder })
        #expect(changed { $0.status = .trial } && changed { $0.notes = "x" } && changed { $0.manageURLText = "x" } && changed { $0.isEstimate = true })
        #expect(!changed { $0.notes = "  " })
    }

    // MARK: Dates

    @Test("Each date is read and set by its row; only a price's cannot be empty")
    func days() {
        var draft = simple(changes: [("2025-07-01", "11"), ("2026-01-01", "12")])
        let change = FormDay.change(draft.priceChanges[1].id)
        #expect(draft[day: .firstPayment] == Self.day("2025-01-10") && draft[day: change] == Self.day("2026-01-01") && draft[day: .trialEnds] == nil)
        draft[day: change] = Self.day("2026-02-01")
        #expect(draft.priceChanges.map(\.date) == [Self.day("2025-07-01"), Self.day("2026-02-01")])
        draft[day: change] = nil
        #expect(draft[day: change] == Self.day("2026-02-01"))
        draft[day: .firstPayment] = nil
        #expect(!draft.hasAnchor && draft.subscription()?.anchorDate == nil)
        draft[day: .firstPayment] = Self.today
        #expect(draft.subscription()?.anchorDate == Self.today)
        // A trial may have no end.
        draft.select(.trial, today: Self.today.startOfDay(in: Self.calendar), calendar: Self.calendar)
        draft[day: .trialEnds] = nil
        #expect(draft.subscription()?.status == .trial && draft.subscription()?.endsOn == nil)
        draft[day: .trialEnds] = Self.today
        #expect(draft.subscription()?.endsOn == Self.today)
        #expect(FormDay.firstPayment.isOptional && FormDay.trialEnds.isOptional && !change.isOptional)
        // A change that has gone.
        draft.priceChanges.removeAll()
        draft[day: change] = Self.today
        #expect(draft[day: change] == nil && draft.priceChanges.isEmpty)
    }

    @Test("Writing a date back as it was leaves the draft as it was")
    func untouchedDay() {
        for zone in ["Europe/Rome", "America/Los_Angeles", "Pacific/Auckland"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            var same = draft()
            for day in [FormDay.firstPayment, .trialEnds, .change(same.priceChanges[0].id)] {
                same[day: day] = same[day: day].map { BillingDay($0.startOfDay(in: calendar), calendar: calendar) }
            }
            #expect(same == draft() || same.subscription() == Self.full)
        }
    }

    // MARK: What is missing

    @Test("A rate is asked for only where there is none, and is read above zero")
    func rate() {
        var table = RateTable(base: "EUR")
        table.setRate(2, for: "USD", updatedAt: .distantPast)
        var rate = FormRate()
        #expect(!rate.isAsked("EUR", rates: table) && !rate.isAsked("usd", rates: table) && rate.isAsked("CHF", rates: table))
        #expect(rate.isEmpty && rate.value("CHF") == nil)
        rate["chf"] = " 1,05 "
        #expect(rate.value("CHF") == Decimal(string: "1.05") && !rate.isEmpty)
        #expect(rate.applied(to: table, currency: "CHF").rate(for: "CHF") == Decimal(string: "1.05"))
        // Edit keeps its row marked while it is one of these.
        for text in ["", "0", ",", "0,", "0,0", "0,00", "abc", "1.2.3", "-1", "1 2"] {
            rate["CHF"] = text
            #expect(rate.value("CHF") == nil && rate.applied(to: table, currency: "CHF") == table)
        }
        // Each currency has its own.
        rate["CHF"] = "1.1"
        #expect(rate["GBP"].isEmpty && rate.value("GBP") == nil)
        // One that arrives hides an empty row, and keeps a typed one.
        table.applyAutomatic(["CHF": 1, "GBP": 1], asOf: .distantPast)
        #expect(rate.isAsked("CHF", rates: table) && !rate.isAsked("GBP", rates: table))
    }

    @Test("A date is missing from what is billed, unless it is a trial with an end")
    func missingDate() {
        var draft = SubscriptionDraft(
            Subscription(name: "A", categoryID: Category.seeded[0].id, price: 5, currency: "EUR", cycle: .monthly), isNew: false
        )
        #expect(draft.lacksDate)
        draft.status = .trial
        #expect(draft.lacksDate)
        draft.hasEndDate = true
        #expect(!draft.lacksDate)
        draft.status = .cancelled
        #expect(!draft.lacksDate)
        draft.status = .active
        draft.hasAnchor = true
        #expect(!draft.lacksDate)
    }
}
