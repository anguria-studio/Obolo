import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// The preview form's price card: rows newest first, their labels, removal, the buttons
/// and what "+ Earlier price" and "+ New price" do to the draft. Invented plans only.
@Suite struct PriceCardPresentationTests {
    typealias P = PriceCardPresentation

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func day(_ year: Int, _ month: Int, _ day: Int) -> BillingDay {
        BillingDay(isoDate: String(format: "%04d-%02d-%02d", year, month, day))!
    }

    static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// A price as the form writes it, whatever the machine's locale.
    static func eur(_ value: String) -> String {
        SubscriptionDraft.format(Decimal(string: value)!, currency: "EUR")
    }

    static let today = date(2026, 12, 4)

    /// A New subscription draft for an invented plan.
    static func newDraft(price: String? = nil, firstPayment: BillingDay? = nil) -> SubscriptionDraft {
        let template = Subscription(name: "Loomwise", categoryID: UUID(), price: 0, currency: "EUR", cycle: .monthly)
        var draft = SubscriptionDraft(template, isNew: true, calendar: calendar)
        if let price { draft.priceText = eur(price) }
        if let firstPayment {
            draft.hasAnchor = true
            draft.anchorDate = firstPayment
        }
        return draft
    }

    static func change(_ date: BillingDay, _ price: String) -> SubscriptionDraft.PriceChangeRow {
        SubscriptionDraft.PriceChangeRow(date: date, priceText: eur(price), currency: "EUR")
    }

    /// What a saved subscription says about its prices.
    struct Saved: Equatable {
        var price: Decimal
        var history: [PriceChange]
        var since: BillingDay?
        var firstPayment: BillingDay?

        init(_ subscription: Subscription) {
            price = subscription.price
            history = subscription.priceChanges
            since = subscription.currentPriceSince
            firstPayment = subscription.anchorDate
        }
    }

    // MARK: One price

    @Test func onePriceIsTheBigRowLabelledPriceSince() {
        let draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 3, 10))
        #expect(P.rows(draft) == [P.Row(source: .first, label: "Price since", isCurrent: true, isRemovable: false)])
        #expect(P.priceText(.first, in: draft) == Self.eur("9.99"))
        #expect(P.isDatePicked(.first, in: draft, earlierUnpicked: false))
        #expect(P.blocker(draft, earlierUnpicked: false) == nil)
    }

    @Test func buttonsWaitForThePriceAndItsDate() {
        #expect(P.buttons(Self.newDraft(), earlierUnpicked: false, kind: .add) == nil)
        #expect(P.buttons(Self.newDraft(price: "9.99"), earlierUnpicked: false, kind: .add) == nil)
        #expect(P.buttons(Self.newDraft(firstPayment: Self.day(2026, 3, 10)), earlierUnpicked: false, kind: .add) == nil)
        let filled = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 3, 10))
        #expect(P.buttons(filled, earlierUnpicked: false, kind: .add) == P.Buttons(pill: .earlierPrice, quiet: nil))
        #expect(P.buttons(filled, earlierUnpicked: false, kind: .edit) == P.Buttons(pill: .newPrice, quiet: .earlierPrice))
        #expect(P.Action.earlierPrice.title == "Earlier price" && P.Action.newPrice.title == "New price")

        // A price of nothing is not a price.
        #expect(P.buttons(Self.newDraft(price: "0", firstPayment: Self.day(2026, 3, 10)), earlierUnpicked: false, kind: .add) == nil)
    }

    @Test func anEmptyPriceIsRequired() {
        #expect(P.blocker(Self.newDraft(firstPayment: Self.day(2026, 3, 10)), earlierUnpicked: false) == "Price is required")
    }

    @Test func aNewOldestPriceMustPredateEveryChange() {
        let original = Self.newDraft(price: "15", firstPayment: Self.day(2026, 7, 12))
        var draft = P.addingEarlierPrice(to: original).draft
        draft.priceText = Self.eur("10")
        for day in [Self.day(2026, 10, 12), Self.day(2026, 7, 12)] {
            draft.anchorDate = day
            #expect(P.blocker(draft, earlierUnpicked: false) == P.dateOutOfOrder)
            #expect(P.buttons(draft, earlierUnpicked: false, kind: .add) == nil)
        }
        draft.anchorDate = Self.day(2026, 6, 12)
        #expect(P.blocker(draft, earlierUnpicked: false) == nil)
        #expect(draft.subscription()?.currentPriceSince == Self.day(2026, 7, 12))
        #expect(draft.subscription()?.priceChanges.first?.effectiveFrom == Self.day(2026, 6, 12))
    }

    @Test func anUnchangedHistoryBeforeTrackingStartedStillAllowsEditing() {
        let saved = Subscription(name: "Plan", categoryID: UUID(), price: 15, currency: "EUR",
                                 priceChanges: [PriceChange(effectiveFrom: Self.day(2026, 1, 1), price: 10, currency: "EUR")],
                                 currentPriceSince: Self.day(2026, 4, 1), cycle: .monthly, anchorDate: Self.day(2026, 5, 1))
        var draft = SubscriptionDraft(saved, isNew: false, calendar: Self.calendar)
        draft.notes = "Keep the old dates"
        #expect(P.blocker(draft, earlierUnpicked: false, original: saved) == nil)
        draft.anchorDate = Self.day(2026, 6, 1)
        #expect(P.blocker(draft, earlierUnpicked: false, original: saved) == P.dateOutOfOrder)
    }

    // MARK: Several prices

    @Test func severalPricesListNewestFirstInEveryOrderOfEntry() throws {
        let march = Self.change(Self.day(2026, 3, 10), "11.99")
        let june = Self.change(Self.day(2026, 6, 10), "12.99")
        let september = Self.change(Self.day(2026, 9, 10), "13.99")
        let orders = [[march, june, september], [march, september, june], [june, march, september],
                      [june, september, march], [september, march, june], [september, june, march]]
        var saved: [Saved] = []
        for order in orders {
            var draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 1, 10))
            draft.priceChanges = order
            let rows = P.rows(draft)
            #expect(rows.map(\.source) == [.change(september.id), .change(june.id), .change(march.id), .first])
            #expect(rows.map(\.label) == ["Since", "From", "From", "From"])
            #expect(rows.map(\.isCurrent) == [true, false, false, false])
            #expect(P.priceText(rows[0].source, in: draft) == Self.eur("13.99"))
            #expect(P.ordered(draft.priceChanges).map(\.id) == [march.id, june.id, september.id])
            saved.append(Saved(try #require(draft.subscription())))
        }
        // Whatever the order of entry, the same subscription.
        #expect(Set(saved.map { "\($0)" }).count == 1)
        let first = try #require(saved.first)
        #expect(first.price == Decimal(string: "13.99"))
        #expect(first.since == Self.day(2026, 9, 10))
        #expect(first.firstPayment == Self.day(2026, 1, 10))
        #expect(first.history.map(\.effectiveFrom) == [Self.day(2026, 1, 10), Self.day(2026, 3, 10), Self.day(2026, 6, 10)])
    }

    @Test func everyRowCanGoOnceThereAreTwoPrices() {
        var draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 1, 10))
        // Alone, the price cannot be removed.
        #expect(P.rows(draft).map(\.isRemovable) == [false])
        let (same, unpicked, _) = P.removing(.first, from: draft, earlierUnpicked: false)
        #expect(same == draft && !unpicked)
        draft.priceChanges = [Self.change(Self.day(2026, 6, 10), "12.99")]
        #expect(P.rows(draft).map(\.isRemovable) == [true, true])
        draft.priceChanges.append(Self.change(Self.day(2026, 9, 10), "13.99"))
        #expect(P.rows(draft).map(\.isRemovable) == [true, true, true])
    }

    @Test func removingTheOldestPriceKeepsTheFirstPaymentAndTheBillingDay() throws {
        let march = Self.change(Self.day(2026, 3, 20), "11.99")
        var draft = Self.newDraft(price: "10.99", firstPayment: Self.day(2025, 6, 23))
        draft.priceChanges = [march]
        let before = try #require(draft.subscription())

        let (after, unpicked, _) = P.removing(.first, from: draft, earlierUnpicked: false)
        #expect(!unpicked)
        // One price left, the newer one, since the first payment.
        #expect(P.rows(after) == [P.Row(source: .first, label: "Price since", isCurrent: true, isRemovable: false)])
        #expect(after.priceText == Self.eur("11.99"))
        #expect(after.hasAnchor && after.anchorDate == Self.day(2025, 6, 23))
        let saved = try #require(after.subscription())
        #expect(saved.price == Decimal(string: "11.99") && saved.priceChanges.isEmpty)
        #expect(saved.anchorDate == before.anchorDate)
        // The billing day did not move: the next payment is the same as before.
        let next = { (plan: Subscription) in
            RenewalSchedule.nextPayment(anchor: try #require(plan.anchorDate).startOfDay(in: Self.calendar),
                                        cycle: plan.cycle, today: Self.today, calendar: Self.calendar)
        }
        #expect(try next(saved) == next(before))

        // With three prices, the middle one takes the oldest's date and the top one keeps its own.
        let september = Self.change(Self.day(2026, 9, 20), "13.99")
        draft.priceChanges = [march, september]
        let (three, _, _) = P.removing(.first, from: draft, earlierUnpicked: false)
        #expect(P.rows(three).map(\.source) == [.change(september.id), .first])
        #expect(three.priceText == Self.eur("11.99") && three.anchorDate == Self.day(2025, 6, 23))
        #expect(three.priceChanges.map(\.date) == [Self.day(2026, 9, 20)])
    }

    @Test func removingAnUndatedOldestPriceLetsTheNextKeepItsOwnDate() {
        let june = Self.change(Self.day(2026, 6, 10), "12.99")
        var draft = Self.newDraft(price: "9.99")
        draft.priceChanges = [june]
        let (after, _, _) = P.removing(.first, from: draft, earlierUnpicked: false)
        #expect(after.priceChanges.isEmpty && after.priceText == Self.eur("12.99"))
        #expect(after.hasAnchor && after.anchorDate == Self.day(2026, 6, 10))
    }

    @Test func removingAMiddlePriceKeepsTheOthers() throws {
        let march = Self.change(Self.day(2026, 3, 10), "11.99")
        let june = Self.change(Self.day(2026, 6, 10), "12.99")
        let september = Self.change(Self.day(2026, 9, 10), "13.99")
        var draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 1, 10))
        draft.priceChanges = [march, june, september]

        let (after, unpicked, _) = P.removing(.change(june.id), from: draft, earlierUnpicked: false)
        #expect(!unpicked)
        #expect(P.rows(after).map(\.source) == [.change(september.id), .change(march.id), .first])
        #expect(P.rows(after).map(\.label) == ["Since", "From", "From"])
        let saved = Saved(try #require(after.subscription()))
        #expect(saved.price == Decimal(string: "13.99") && saved.since == Self.day(2026, 9, 10))
        #expect(saved.history.map(\.effectiveFrom) == [Self.day(2026, 1, 10), Self.day(2026, 3, 10)])
        #expect(saved.history.map(\.price) == [Decimal(string: "9.99"), Decimal(string: "11.99")])
    }

    @Test func removingTheCurrentPriceMakesTheNextOneCurrent() {
        let june = Self.change(Self.day(2026, 6, 10), "12.99")
        var draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 1, 10))
        draft.priceChanges = [june]
        let (after, _, _) = P.removing(.change(june.id), from: draft, earlierUnpicked: false)
        #expect(P.rows(after) == [P.Row(source: .first, label: "Price since", isCurrent: true, isRemovable: false)])
    }

    // MARK: + Earlier price

    @Test func earlierPriceKeepsTheCurrentPriceAndItsDateAndAsksForTheEarlierOne() throws {
        let draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 3, 10))
        let change = P.addingEarlierPrice(to: draft)
        let moved = try #require(change.draft.priceChanges.first)

        // The typed price stays the price in force, SINCE the date it already had.
        #expect(change.draft.priceChanges.count == 1)
        #expect(moved.priceText == Self.eur("9.99"))
        #expect(moved.date == Self.day(2026, 3, 10))
        #expect(P.rows(change.draft).map(\.source) == [.change(moved.id), .first])
        #expect(P.rows(change.draft).map(\.label) == ["Since", "From"])
        #expect(P.isDatePicked(.change(moved.id), in: change.draft, earlierUnpicked: change.earlierUnpicked))
        // Below it, an empty row whose date is still to pick, and the cursor goes there.
        #expect(change.draft.priceText.isEmpty)
        #expect(change.earlierUnpicked)
        #expect(!P.isDatePicked(.first, in: change.draft, earlierUnpicked: change.earlierUnpicked))
        #expect(change.focus == .first)

        // No more buttons, and no saving, until the new row has a price and a date.
        #expect(P.buttons(change.draft, earlierUnpicked: true, kind: .add) == nil)
        #expect(P.buttons(change.draft, earlierUnpicked: true, kind: .edit) == nil)
        #expect(P.blocker(change.draft, earlierUnpicked: true) == "Price is required")
        var draftAfter = change.draft
        draftAfter.priceText = Self.eur("7.99")
        #expect(P.blocker(draftAfter, earlierUnpicked: true) == "Earlier price needs a date")
        // Picking the date: the earlier price starts on the new first payment.
        draftAfter.anchorDate = Self.day(2025, 11, 10)
        #expect(P.blocker(draftAfter, earlierUnpicked: false) == nil)
        #expect(P.buttons(draftAfter, earlierUnpicked: false, kind: .add) == P.Buttons(pill: .earlierPrice, quiet: nil))

        let saved = Saved(try #require(draftAfter.subscription()))
        #expect(saved.price == Decimal(string: "9.99"))
        #expect(saved.since == Self.day(2026, 3, 10))
        #expect(saved.firstPayment == Self.day(2025, 11, 10))
        #expect(saved.history == [PriceChange(effectiveFrom: Self.day(2025, 11, 10), price: Decimal(string: "7.99")!, currency: "EUR")])

        // The same subscription as the old card's "Add price change" with the same prices and dates.
        var old = Self.newDraft(price: "7.99", firstPayment: Self.day(2025, 11, 10))
        old.priceChanges = [Self.change(Self.day(2026, 3, 10), "9.99")]
        #expect(Saved(try #require(old.subscription())) == saved)
    }

    @Test func anEarlierPriceJustAddedCanBeTakenAwayAgain() throws {
        let draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 3, 10))
        let change = P.addingEarlierPrice(to: draft)
        // Both rows have the ⊖.
        #expect(P.rows(change.draft).map(\.isRemovable) == [true, true])

        // Removing it puts the sheet back as it was: one price, on its date.
        let (back, unpicked, left) = P.removing(.first, from: change.draft, earlierUnpicked: true,
                                                 added: change.earlierAdded)
        #expect(!unpicked && left.isEmpty)
        #expect(back.priceChanges.isEmpty)
        #expect(back.priceText == Self.eur("9.99"))
        #expect(back.hasAnchor && back.anchorDate == Self.day(2026, 3, 10))
        #expect(Saved(try #require(back.subscription())) == Saved(try #require(draft.subscription())))

        // Removing the price above it instead leaves the empty row as the only price, undated.
        let moved = try #require(change.draft.priceChanges.first)
        let (alone, still, _) = P.removing(.change(moved.id), from: change.draft, earlierUnpicked: true)
        #expect(!still && alone.priceChanges.isEmpty && !alone.hasAnchor && alone.priceText.isEmpty)
    }

    @Test func removingADatedEarlierPriceOfThisSheetGivesTheOldStartDateBack() throws {
        let march = Self.change(Self.day(2026, 3, 20), "11.99")
        var draft = Self.newDraft(price: "10.99", firstPayment: Self.day(2025, 6, 23))
        draft.priceChanges = [march]
        let before = Saved(try #require(draft.subscription()))

        // + Earlier price, then its date and its price.
        let change = P.addingEarlierPrice(to: draft)
        #expect(change.earlierAdded.map(\.start) == [Self.day(2025, 6, 23)])
        var earlier = change.draft
        earlier.anchorDate = Self.day(2025, 1, 1)
        earlier.priceText = Self.eur("9.99")
        #expect(Saved(try #require(earlier.subscription())).firstPayment == Self.day(2025, 1, 1))

        // ⊖ on it: the sheet is as it was, first payment and all.
        let (back, unpicked, left) = P.removing(.first, from: earlier, earlierUnpicked: false, added: change.earlierAdded)
        #expect(!unpicked && left.isEmpty)
        #expect(P.rows(back).map(\.label) == ["Since", "From"])
        #expect(back.priceText == Self.eur("10.99"))
        #expect(back.hasAnchor && back.anchorDate == Self.day(2025, 6, 23))
        #expect(back.priceChanges.map(\.date) == [Self.day(2026, 3, 20)])
        #expect(Saved(try #require(back.subscription())) == before)

        // The same row once saved is history: the next price takes over its date.
        let (saved, _, _) = P.removing(.first, from: earlier, earlierUnpicked: false)
        #expect(saved.priceText == Self.eur("10.99") && saved.anchorDate == Self.day(2025, 1, 1))
    }

    @Test func twoEarlierPricesInOneSheetAreUndoneNewestFirst() throws {
        let draft = Self.newDraft(price: "10.99", firstPayment: Self.day(2025, 6, 23))
        let before = Saved(try #require(draft.subscription()))
        var first = P.addingEarlierPrice(to: draft)
        first.draft.anchorDate = Self.day(2025, 1, 1)
        first.draft.priceText = Self.eur("9.99")
        var second = P.addingEarlierPrice(to: first.draft, added: first.earlierAdded)
        second.draft.anchorDate = Self.day(2024, 1, 1)
        second.draft.priceText = Self.eur("8.99")
        #expect(second.earlierAdded.map(\.start) == [Self.day(2025, 6, 23), Self.day(2025, 1, 1)])

        // The newest one goes first: back to 9,99 since 1 Jan 2025 under 10,99.
        let (one, _, afterOne) = P.removing(.first, from: second.draft, earlierUnpicked: false, added: second.earlierAdded)
        #expect(one.priceText == Self.eur("9.99") && one.anchorDate == Self.day(2025, 1, 1))
        #expect(one.priceChanges.map(\.date) == [Self.day(2025, 6, 23)])
        #expect(afterOne == first.earlierAdded)
        // Then the other: the sheet is as it was.
        let (none, _, afterBoth) = P.removing(.first, from: one, earlierUnpicked: false, added: afterOne)
        #expect(afterBoth.isEmpty && none.priceChanges.isEmpty)
        #expect(Saved(try #require(none.subscription())) == before)

        // Removing the middle one by its own ⊖ undoes that one: the oldest then goes back
        // to the price there was at the start, on its date.
        let middle = try #require(second.earlierAdded.last?.changeID)
        let (skipped, _, afterMiddle) = P.removing(.change(middle), from: second.draft, earlierUnpicked: false,
                                                   added: second.earlierAdded)
        #expect(afterMiddle == first.earlierAdded)
        let (start, _, _) = P.removing(.first, from: skipped, earlierUnpicked: false, added: afterMiddle)
        #expect(Saved(try #require(start.subscription())) == before)
    }

    @Test func theStartDateComesBackEvenIfThePriceItBelongedToWasRemovedFirst() throws {
        let march = Self.change(Self.day(2026, 3, 20), "11.99")
        var draft = Self.newDraft(price: "10.99", firstPayment: Self.day(2025, 6, 23))
        draft.priceChanges = [march]
        var change = P.addingEarlierPrice(to: draft)
        change.draft.anchorDate = Self.day(2025, 1, 1)
        change.draft.priceText = Self.eur("9.99")
        // 10,99 goes by its own ⊖, then the earlier price: 11,99 since the old start,
        // the same as removing 10,99 with no earlier price in between.
        let old = try #require(change.earlierAdded.first?.changeID)
        let (without, _, added) = P.removing(.change(old), from: change.draft, earlierUnpicked: false,
                                             added: change.earlierAdded)
        let (end, _, _) = P.removing(.first, from: without, earlierUnpicked: false, added: added)
        let (direct, _, _) = P.removing(.first, from: draft, earlierUnpicked: false)
        #expect(end.priceText == Self.eur("11.99") && end.anchorDate == Self.day(2025, 6, 23))
        #expect(Saved(try #require(end.subscription())) == Saved(try #require(direct.subscription())))
    }

    @Test func earlierPriceNeedsADateToBeEarlierThan() {
        // No first payment: nothing to be earlier than, so no button and no change.
        let undated = Self.newDraft(price: "9.99")
        #expect(P.buttons(undated, earlierUnpicked: false, kind: .add) == nil)
        let change = P.addingEarlierPrice(to: undated)
        #expect(change.draft == undated && !change.earlierUnpicked)
    }

    @Test func earlierPriceWithAHistoryGoesBelowTheOtherChanges() throws {
        let june = Self.change(Self.day(2026, 6, 10), "12.99")
        var draft = Self.newDraft(price: "9.99", firstPayment: Self.day(2026, 3, 10))
        draft.priceChanges = [june]
        let change = P.addingEarlierPrice(to: draft)
        let moved = try #require(change.draft.priceChanges.first { $0.id != june.id })
        #expect(P.rows(change.draft).map(\.source) == [.change(june.id), .change(moved.id), .first])
        #expect(P.rows(change.draft).map(\.label) == ["Since", "From", "From"])
        #expect(moved.priceText == Self.eur("9.99"))
        // Every price kept its date; only the new oldest row waits for one.
        #expect(moved.date == Self.day(2026, 3, 10))
        #expect(change.earlierUnpicked)
    }

    // MARK: + New price

    @Test func newPriceInEditEmptiesTheBigFieldFromTheNextCharge() throws {
        let plan = Subscription(name: "Quillbox", categoryID: UUID(), price: 12, currency: "EUR", cycle: .monthly,
                                anchorDate: Self.day(2025, 1, 15))
        let draft = SubscriptionDraft(plan, isNew: false, calendar: Self.calendar)
        #expect(P.buttons(draft, earlierUnpicked: false, kind: .edit) == P.Buttons(pill: .newPrice, quiet: .earlierPrice))

        let change = P.addingNewPrice(to: draft, earlierUnpicked: false, today: Self.today, calendar: Self.calendar)
        let added = try #require(change.draft.priceChanges.first)
        #expect(added.date == Self.day(2026, 12, 15))
        #expect(added.priceText.isEmpty)
        #expect(change.focus == .change(added.id))
        #expect(!change.earlierUnpicked)
        // The old price moved down, FROM the first payment.
        #expect(P.rows(change.draft).map(\.source) == [.change(added.id), .first])
        #expect(P.rows(change.draft).map(\.label) == ["Since", "From"])
        #expect(P.priceText(.first, in: change.draft) == Self.eur("12"))
        #expect(P.blocker(change.draft, earlierUnpicked: false) == "Price is required")
        #expect(P.buttons(change.draft, earlierUnpicked: false, kind: .edit) == nil)

        var filled = change.draft
        filled.priceChanges[0].priceText = Self.eur("14")
        let saved = Saved(try #require(filled.subscription()))
        #expect(saved.price == 14)
        #expect(saved.since == Self.day(2026, 12, 15))
        #expect(saved.firstPayment == Self.day(2025, 1, 15))
        #expect(saved.history.map(\.price) == [12])
    }

    @Test func anEmptyNewPriceCanBeRemovedAndTheSheetSavesAgain() throws {
        let plan = Subscription(name: "Quillbox", categoryID: UUID(), price: 12, currency: "EUR", cycle: .monthly,
                                anchorDate: Self.day(2025, 1, 15))
        let draft = SubscriptionDraft(plan, isNew: false, calendar: Self.calendar)
        let change = P.addingNewPrice(to: draft, earlierUnpicked: false, today: Self.today, calendar: Self.calendar)
        // Both rows have the ⊖.
        #expect(P.rows(change.draft).map(\.isRemovable) == [true, true])
        #expect(P.blocker(change.draft, earlierUnpicked: false) == "Price is required")

        let (back, unpicked, _) = P.removing(change.focus, from: change.draft, earlierUnpicked: false)
        #expect(!unpicked)
        #expect(P.blocker(back, earlierUnpicked: false) == nil)
        // The old price is current again, on its own date.
        #expect(P.rows(back) == [P.Row(source: .first, label: "Price since", isCurrent: true, isRemovable: false)])
        #expect(Saved(try #require(back.subscription())) == Saved(try #require(draft.subscription())))
    }

    @Test func aNewPriceGoesAfterTheLatestDateOnFile() {
        #expect(P.newPriceDate(anchor: Self.day(2025, 1, 15), cycle: .monthly, latest: Self.day(2027, 1, 15),
                               today: Self.today, calendar: Self.calendar) == Self.day(2027, 2, 15))
        #expect(P.newPriceDate(anchor: Self.day(2025, 1, 31), cycle: .monthly, latest: nil,
                               today: Self.date(2027, 2, 2), calendar: Self.calendar) == Self.day(2027, 2, 28))
        // A charge today is the next charge.
        #expect(P.newPriceDate(anchor: Self.day(2025, 12, 4), cycle: .yearly, latest: Self.day(2025, 12, 4),
                               today: Self.today, calendar: Self.calendar) == Self.day(2026, 12, 4))
    }

    @Test func newPriceAfterAnEditedHistoryKeepsTheOrder() throws {
        let plan = Subscription(name: "Quillbox", categoryID: UUID(), price: 14, currency: "EUR",
                                priceChanges: [PriceChange(effectiveFrom: Self.day(2025, 1, 15), price: 12, currency: "EUR")],
                                currentPriceSince: Self.day(2026, 2, 15), cycle: .monthly, anchorDate: Self.day(2025, 1, 15))
        let draft = SubscriptionDraft(plan, isNew: false, calendar: Self.calendar)
        let unchanged = try #require(draft.subscription())
        #expect(unchanged.priceChanges == plan.priceChanges && unchanged.currentPriceSince == plan.currentPriceSince)

        var change = P.addingNewPrice(to: draft, earlierUnpicked: false, today: Self.today, calendar: Self.calendar)
        let rows = P.rows(change.draft)
        #expect(rows.map(\.label) == ["Since", "From", "From"])
        guard case .change(let id) = rows[0].source,
              let index = change.draft.priceChanges.firstIndex(where: { $0.id == id }) else {
            Issue.record("The new price is not on top")
            return
        }
        change.draft.priceChanges[index].priceText = Self.eur("16")
        let saved = Saved(try #require(change.draft.subscription()))
        #expect(saved.price == 16 && saved.since == Self.day(2026, 12, 15))
        #expect(saved.history.map(\.price) == [12, 14])
        #expect(saved.history.map(\.effectiveFrom) == [Self.day(2025, 1, 15), Self.day(2026, 2, 15)])
    }

    // MARK: Every

    @Test func everyPillNamesTheCycleOrAsksToChoose() {
        #expect(P.everyPill(.monthly).title == "Monthly")
        #expect(P.everyPill(.fourWeeks).title == "4 weeks")
        #expect(P.everyPill(.other).title == "Other")
        #expect(P.everyPill(.other).isChosen)
        #expect(P.everyPill(nil).title == "Choose")
        #expect(!P.everyPill(nil).isChosen)
    }

    @Test func everyMenuListsTheCyclesThenOtherAfterADivider() {
        #expect(P.everyMenu.map { $0.map(\.menuTitle) }
                == [["Weekly", "4 weeks", "Monthly", "Quarterly", "Yearly"], ["Other…"]])
        #expect(Set(P.everyMenu.flatMap { $0 }) == Set(P.Every.allCases))
    }

    // MARK: Date pills

    @Test func aOneDigitDayIsPaddedWithASpaceNeverAZero() {
        let british = Locale(identifier: "en_GB"), american = Locale(identifier: "en_US")
        #expect(P.pillDate(Self.date(2024, 7, 3), calendar: Self.calendar, locale: british) == " 3 Jul 2024")
        #expect(P.pillDate(Self.date(2024, 7, 13), calendar: Self.calendar, locale: british) == "13 Jul 2024")
        #expect(P.pillDate(Self.date(2024, 7, 3), calendar: Self.calendar, locale: american) == "Jul  3, 2024")
        #expect(P.pillDate(Self.date(2024, 7, 13), calendar: Self.calendar, locale: american) == "Jul 13, 2024")
    }

    @Test func everyDayOfAMonthIsTheSameWidthAndOnlyTheSpaceIsAdded() {
        for identifier in ["en_GB", "en_US", "it_IT", "de_DE", "fr_FR", "ja_JP"] {
            let locale = Locale(identifier: identifier)
            let texts = (1...31).map { P.pillDate(Self.date(2024, 7, $0), calendar: Self.calendar, locale: locale) }
            #expect(Set(texts.map(\.count)).count == 1, "\(identifier)")
            for day in 1...31 {
                let date = Self.date(2024, 7, day)
                let full = DateFormatting.full(date, calendar: Self.calendar, locale: locale)
                let pill = P.pillDate(date, calendar: Self.calendar, locale: locale)
                // The pill is the form's date with at most one space added before the day.
                #expect(pill == full || pill.count == full.count + 1, "\(identifier) \(day)")
                #expect(pill.filter { $0 != " " } == full.filter { $0 != " " }, "\(identifier) \(day)")
            }
        }
    }

    @Test func aMonthWrittenAsANumberIsNotTakenForTheDay() {
        // 7 July in Japanese: "2024年7月7日". Only the day gets the space.
        let japanese = Locale(identifier: "ja_JP")
        let seventh = P.pillDate(Self.date(2024, 7, 7), calendar: Self.calendar, locale: japanese)
        let seventeenth = P.pillDate(Self.date(2024, 7, 17), calendar: Self.calendar, locale: japanese)
        #expect(seventh.count == seventeenth.count)
        #expect(seventh.contains("7月 7"))
    }

    @Test func thePillIsAsWideAsTheLongestDateOfTheLocale() {
        let today = Self.date(2026, 12, 5)
        // Months abbreviate to different lengths ("mai", "janv." in French): the widest wins.
        let french = Locale(identifier: "fr_FR")
        let may = P.pillDate(Self.date(2026, 5, 28), calendar: Self.calendar, locale: french)
        #expect(P.widestPillDate(today: today, calendar: Self.calendar, locale: french).count > may.count)
        for identifier in ["en_GB", "en_US", "it_IT", "de_DE", "fr_FR", "ja_JP"] {
            let locale = Locale(identifier: identifier)
            let widest = P.widestPillDate(today: today, calendar: Self.calendar, locale: locale).count
            #expect(widest >= P.pickDate.count)
            // It is one of the year's dates, not a made-up length.
            let year = (1...12).map { P.pillDate(Self.date(2026, $0, 28), calendar: Self.calendar, locale: locale).count }
            #expect(widest == max(year.max() ?? 0, P.pickDate.count), "\(identifier)")
            for month in 1...12 {
                for day in [1, 9, 10, 28] {
                    let text = P.pillDate(Self.date(2026, month, day), calendar: Self.calendar, locale: locale)
                    #expect(text.count <= widest, "\(identifier) \(month)/\(day)")
                }
            }
        }
    }

    @Test func removingOldPricePreservesSurvivingRowsCurrency() throws {
        var draft = Self.newDraft(price: "10.00", firstPayment: Self.day(2026, 1, 10))
        let usdChange = SubscriptionDraft.PriceChangeRow(
            date: Self.day(2026, 6, 10),
            priceText: SubscriptionDraft.format(Decimal(string: "20.00")!, currency: "USD"),
            currency: "USD"
        )
        draft.priceChanges = [usdChange]

        let currentRow = try #require(P.rows(draft).first)
        #expect(currentRow.source == .change(usdChange.id))
        #expect(P.currency(currentRow.source, in: draft) == "USD")

        // "+ New price" inherits the current row's currency, not the oldest row's.
        let added = P.addingNewPrice(to: draft, earlierUnpicked: false, today: Self.today, calendar: Self.calendar)
        #expect(P.currency(added.focus, in: added.draft) == "USD")

        // Switching current currency from USD -> EUR -> GBP must never bulk-rewrite historical €10.
        var edited = draft
        P.setCurrency("EUR", for: currentRow.source, in: &edited)
        P.setCurrency("GBP", for: currentRow.source, in: &edited)
        #expect(P.currency(currentRow.source, in: edited) == "GBP")
        #expect(P.currency(.first, in: edited) == "EUR")
        let savedEdited = try #require(edited.subscription())
        #expect(savedEdited.currency == "GBP")
        #expect(savedEdited.priceChanges.first?.currency == "EUR")
        #expect(savedEdited.priceChanges.first?.price == Decimal(string: "10.00"))

        // Removing the older €10 row promotes US$20 with both its amount and USD currency intact.
        let (afterRemove, _, _) = P.removing(.first, from: draft, earlierUnpicked: false)
        #expect(afterRemove.currency == "USD")
        let saved = try #require(afterRemove.subscription())
        #expect(saved.price == Decimal(string: "20.00"))
        #expect(saved.currency == "USD")
        #expect(saved.priceChanges.isEmpty)
    }
}
