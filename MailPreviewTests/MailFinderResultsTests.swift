import Foundation
import OboloCore
import Testing

/// The redesigned results list and the Add sheet's FOUND IN, from synthetic candidates.
@Suite struct MailFinderResultsTests {
    typealias P = MailFinderPresentation
    typealias T = MailFinderPresentationTests
    static let locale = T.locale
    static let now = T.now

    static func candidate(_ id: String, confidence: SubscriptionCandidate.Confidence = .confirmed,
                          price: Decimal? = Decimal(string: "11.99"), cycle: BillingCycle? = .monthly, varies: Bool = false,
                          next: Date? = T.date(2026, 12, 14), evidence: [MailEvidence]? = nil) -> SubscriptionCandidate {
        T.candidate(id: id, confidence: confidence, price: price, cycle: cycle, varies: varies, next: next, evidence: evidence)
    }

    static func mail(_ date: Date, id: String, subject: String = "Your receipt", kind: MailEvidence.Kind = .charge,
                     amount: Decimal? = 5, cycle: BillingCycle? = nil, merchant: MerchantIdentity = T.merchant) -> MailEvidence {
        MailEvidence(messageID: id, date: date, channel: .direct, merchant: merchant, kind: kind, amount: amount,
                     currency: amount == nil ? nil : "EUR", statedCycle: cycle, subject: subject)
    }

    // MARK: Order

    @Test func readyRowsComeFirstBySoonestPaymentThenToCheckThenAdded() {
        let later = Self.candidate("later", next: T.date(2027, 2, 1))
        let soon = Self.candidate("soon", next: T.date(2026, 12, 5))
        let noDate = Self.candidate("noDate", next: nil)
        let check = Self.candidate("check", confidence: .review)
        let noPrice = Self.candidate("noPrice", price: nil, next: T.date(2026, 12, 4))
        let added = Self.candidate("added", next: T.date(2026, 12, 4))
        let ordered = P.ordered([check, later, added, noDate, noPrice, soon]) { $0.id == "added" }
        #expect(ordered.map(\.id) == ["soon", "later", "noDate", "check", "noPrice", "added"])
    }

    @Test func rowAddedThisVisitKeepsItsPlaceUntilImportIsOpenedAgain() {
        let soon = Self.candidate("soon", next: T.date(2026, 12, 5))
        let later = Self.candidate("later", next: T.date(2027, 2, 1))
        let check = Self.candidate("check", confidence: .review)
        let old = Self.candidate("old", next: T.date(2026, 12, 4))
        let rows = [check, later, old, soon]
        let added: Set = ["soon", "check", "old"]
        func order(thisVisit: Set<String>) -> [String] {
            P.ordered(rows) { P.sortsAsAdded(isAdded: added.contains($0.id),
                                             addedThisVisit: thisVisit.contains($0.id)) }.map(\.id)
        }
        // Just added: both rows stay where they were, ready and to check alike.
        #expect(order(thisVisit: ["soon", "check"]) == ["soon", "later", "check", "old"])
        // Import opened again: they sort with the added rows.
        #expect(order(thisVisit: []) == ["later", "check", "old", "soon"])
        #expect(!P.sortsAsAdded(isAdded: false, addedThisVisit: true))
    }

    @Test func rowStateFollowsWhatNeedsChecking() {
        #expect(P.rowState(Self.candidate("a"), isAdded: false) == .ready)
        #expect(P.rowState(Self.candidate("a", confidence: .review), isAdded: false) == .check)
        #expect(P.rowState(Self.candidate("a", price: nil), isAdded: false) == .check)
        #expect(P.rowState(Self.candidate("a", price: nil), isAdded: true) == .added)
    }

    // MARK: Meta line

    @Test func metaLineShowsCategoryAndNextPaymentOrWhatToCheck() {
        let ready = P.metaLine(Self.candidate("a"), state: .ready, now: Self.now, locale: Self.locale)
        #expect(ready == .init(category: nil, info: "Next 14 Dec", warning: nil))
        #expect(ready.trailing == "Next 14 Dec")

        let added = P.metaLine(Self.candidate("a"), state: .added, category: "Music", now: Self.now, locale: Self.locale)
        #expect(added == .init(category: "Music", info: "Next 14 Dec", warning: nil))
        #expect(added.accessibility == "Music, Next 14 Dec")

        let check = P.metaLine(Self.candidate("a", confidence: .review), state: .check, now: Self.now, locale: Self.locale)
        #expect(check == .init(category: nil, info: "", warning: "Check the price"))
        #expect(check.trailing == "Check the price")

        let noPrice = P.metaLine(Self.candidate("a", price: nil), state: .check, category: "Mobile", now: Self.now, locale: Self.locale)
        #expect(noPrice == .init(category: "Mobile", info: "", warning: "No price found"))
        #expect(noPrice.accessibility == "Mobile, No price found")

        #expect(P.metaLine(Self.candidate("a", cycle: nil), state: .check, now: Self.now, locale: Self.locale).warning == "Choose how often")
        #expect(P.metaLine(Self.candidate("a", varies: true), state: .check, now: Self.now, locale: Self.locale).warning == "Price varies")
    }

    // MARK: Price

    @Test func anEstimatedPriceIsWrittenWithATilde() {
        #expect(P.price(Self.candidate("a"), locale: Self.locale).text == "€11.99")
        #expect(P.price(Self.candidate("a", confidence: .review), locale: Self.locale).text == "~€11.99")
        #expect(P.price(Self.candidate("a", varies: true), locale: Self.locale).text == "~€11.99")
        // No price is a dash, never an estimate.
        #expect(P.price(Self.candidate("a", confidence: .review, price: nil), locale: Self.locale).text == "–")
    }

    // MARK: Message link

    @Test func theMessageLinkNeedsAMessageID() throws {
        let link = try #require(P.mailLink(messageID: "<receipt.42@mail.example>"))
        #expect(link.absoluteString == "message://%3Creceipt.42@mail.example%3E")
        let bare = try #require(P.mailLink(messageID: "receipt.42@mail.example"))
        #expect(bare == link)
        // Mail gave no Message-ID: the scan's local id opens nothing.
        #expect(P.mailLink(messageID: "local-7-12-3456") == nil)
        #expect(P.mailLink(messageID: "local-abc@mail.example") == nil)
        #expect(P.mailLink(messageID: "") == nil)
        #expect(P.mailLink(messageID: "not a message id") == nil)
    }

    @Test func theMessageLinkEscapesWhatAURLCannotHold() throws {
        let link = try #require(P.mailLink(messageID: "<a/b+c=d?e&f#g@mail.example>"))
        #expect(link.absoluteString == "message://%3Ca%2Fb%2Bc%3Dd%3Fe%26f%23g@mail.example%3E")
    }

    @Test func emailsHaveNoLinkToOpen() {
        // Email is read over IMAP: there is no app to open a message in, so no View link,
        // even for evidence kept from Apple Mail with its message:// link.
        var kept = Self.mail(T.date(2026, 9, 1), id: "kept@mail.example")
        kept.sourceURL = P.mailLink(messageID: "kept@mail.example")
        let lines = P.mailLines([Self.mail(T.date(2026, 11, 1), id: "one@mail.example"),
                                 Self.mail(T.date(2026, 10, 1), id: "local-1-2-3"), kept], now: Self.now, locale: Self.locale)
        #expect(lines.allSatisfy { $0.sourceURL == nil })
    }

    // MARK: Show more

    @Test func showMoreCountsWhatIsHidden() {
        #expect(P.showMore(total: 2, shown: 2) == nil)
        #expect(P.showMore(total: 1, shown: 2) == nil)
        #expect(P.showMore(total: 3, shown: 2) == "Show 1 more")
        #expect(P.showMore(total: 21, shown: 2) == "Show 19 more")
        #expect(P.moreMails(4) == nil)
        #expect(P.moreMails(7) == "Show 3 more")
    }

    // MARK: Not subscriptions

    static func dismissed(_ name: String, _ reason: DismissedMerchant.Reason, newest: Date,
                          evidence extra: [MailEvidence] = []) -> DismissedMerchant {
        let merchant = MerchantIdentity(name: name, key: name.lowercased(), domain: "\(name.lowercased()).example")
        return DismissedMerchant(merchant: merchant, reason: reason, basis: "Synthetic.",
                                 evidence: [mail(newest, id: "\(name)-1@mail.example", merchant: merchant)] + extra)
    }

    @Test func everyDismissalReasonLandsInOneOfThreeGroups() {
        #expect(P.notSubscriptionKind(.usage) == .usage)
        #expect(P.notSubscriptionKind(.oneOff) == .oneOff)
        #expect(P.notSubscriptionKind(.noBillingEvidence) == .noCharges)
        #expect(P.notSubscriptionKind(.ended) == .noCharges)
        #expect(P.notSubscriptionKind(.refunded) == .noCharges)
        #expect(P.NotSubscriptionKind.allCases.map(\.title) == ["Usage-based", "One-off", "No charges"])
        #expect(P.NotSubscriptionKind.allCases.allSatisfy { !$0.reason.isEmpty })
    }

    @Test func groupsAreInOrderNewestFirstAndSkipEmptyOnes() {
        let groups = P.notSubscriptionGroups([
            Self.dismissed("Gamma", .noBillingEvidence, newest: T.date(2026, 6, 1)),
            Self.dismissed("Alpha", .usage, newest: T.date(2026, 9, 1)),
            Self.dismissed("Beta", .usage, newest: T.date(2026, 11, 1)),
            Self.dismissed("Delta", .ended, newest: T.date(2026, 10, 1)),
            Self.dismissed("Epsilon", .refunded, newest: T.date(2026, 2, 1))
        ])
        #expect(groups.map(\.kind) == [.usage, .noCharges])
        #expect(groups[0].items.map(\.merchant.name) == ["Beta", "Alpha"])
        #expect(groups[1].items.map(\.merchant.name) == ["Delta", "Gamma", "Epsilon"])
        #expect(P.showMore(total: groups[1].items.count, shown: P.notSubscriptionsShown) == "Show 1 more")
        #expect(P.notSubscriptionGroups([]).isEmpty)
    }

    @Test func dismissedRowsCountTheirEmails() {
        let one = Self.dismissed("Alpha", .oneOff, newest: T.date(2026, 12, 1))
        #expect(P.dismissedMeta(one, now: Self.now, locale: Self.locale) == "1 email · 1 Dec")
        let many = Self.dismissed("Beta", .usage, newest: T.date(2026, 12, 2),
                                  evidence: [Self.mail(T.date(2026, 11, 1), id: "b2"), Self.mail(T.date(2025, 3, 1), id: "b3")])
        #expect(P.dismissedMeta(many, now: Self.now, locale: Self.locale) == "3 emails · last 2 Dec")
        let ended = Self.dismissed("Gamma", .ended, newest: T.date(2025, 4, 9))
        #expect(P.dismissedMeta(ended, now: Self.now, locale: Self.locale) == "Ended · 1 email · 9 Apr 2025")
        let refunded = Self.dismissed("Delta", .refunded, newest: T.date(2026, 12, 1))
        #expect(P.dismissedMeta(refunded, now: Self.now, locale: Self.locale) == "Refunded · 1 email · 1 Dec")
    }

    @Test func addAnywayFillsInWhatTheEmailsSay() {
        let merchant = MerchantIdentity(name: "Alpha Rides", key: "alpha rides", domain: "alpharides.example")
        let item = DismissedMerchant(merchant: merchant, reason: .usage, basis: "Synthetic.", evidence: [
            Self.mail(T.date(2026, 11, 2), id: "a1", amount: Decimal(string: "7.40"), merchant: merchant),
            Self.mail(T.date(2026, 11, 20), id: "a2", amount: Decimal(string: "12.90"), merchant: merchant),
            Self.mail(T.date(2026, 11, 25), id: "a3", kind: .other, amount: nil, merchant: merchant)
        ])
        let prefill = P.prefill(item)
        #expect(prefill.name == "Alpha Rides")
        #expect(prefill.website == "alpharides.example")
        #expect(prefill.price == Decimal(string: "12.90"))
        #expect(prefill.currency == "EUR")
        #expect(prefill.cycle == nil)
        #expect(prefill.requiresCycleSelection)
        #expect(prefill.anchorDate == nil)
        #expect(P.warning(prefill) == "Choose how often")

        let noPrice = DismissedMerchant(merchant: T.merchant, reason: .noBillingEvidence, basis: "",
                                        evidence: [Self.mail(T.date(2026, 11, 1), id: "n", kind: .other, amount: nil)])
        #expect(P.prefill(noPrice).price == nil)
        #expect(P.warning(P.prefill(noPrice)) == "No price found")
    }

    // MARK: Found in

    @Test func foundInNamesTheNewestEmailAndHowManyWereFound() throws {
        let evidence = [
            Self.mail(T.date(2026, 7, 20), id: "<renewal@mail.example>", subject: "Your policy renewal notice"),
            Self.mail(T.date(2026, 3, 2), id: "local-1-2-3", subject: "Your documents are ready"),
            Self.mail(T.date(2025, 7, 20), id: "old@mail.example", subject: "Welcome")
        ]
        let candidate = Self.candidate("a", confidence: .review, evidence: evidence)
        let found = try #require(P.foundIn(candidate, now: Self.now, locale: Self.locale))
        #expect(found.subject == "Your policy renewal notice")
        #expect(found.source == "20 Jul 2026 · Email · 1 of 3 found")
        #expect(found.check == "Check the price")
        #expect(found.link == nil)
        #expect(found.summary == "From email · 20 Jul")
    }

    @Test func foundInForOneEmailWithoutAMessageIDOrAnythingToCheck() throws {
        let candidate = Self.candidate("a", evidence: [Self.mail(T.date(2026, 1, 7), id: "local-9-9-9", subject: "")])
        let found = try #require(P.foundIn(candidate, now: Self.now, locale: Self.locale))
        #expect(found.subject == "(no subject)")
        #expect(found.source == "7 Jan 2026 · Email · 1 email")
        #expect(found.check == nil)
        #expect(found.link == nil)
        #expect(P.foundIn(Self.candidate("b", evidence: []), now: Self.now, locale: Self.locale) == nil)
    }

    @Test func foundInJoinsWhatToCheck() throws {
        let evidence = [Self.mail(T.date(2025, 7, 20), id: "a@mail.example")]
        let found = try #require(P.foundIn(evidence, check: ["Check the price", "The date is a guess"], now: Self.now, locale: Self.locale))
        #expect(found.check == "Check the price · The date is a guess")
        #expect(found.summary == "From email · 20 Jul 2025")
    }

    @Test func theDrawerSummaryPutsTheSourceInFront() throws {
        // No FOUND IN: the sheet's own summary, whatever it is.
        #expect(P.drawerSummary("Active · Remind 1 week", status: .active, reminder: "Remind 1 week", foundIn: nil)
            == "Active · Remind 1 week")
        #expect(P.drawerSummary("Cancelled", status: .cancelled, reminder: nil, foundIn: nil) == "Cancelled")
        let found = try #require(P.foundIn([Self.mail(T.date(2026, 7, 20), id: "a@mail.example")], check: [],
                                           now: Self.now, locale: Self.locale))
        // The default status is left out; any other stays.
        #expect(P.drawerSummary("Active · Remind 1 week", status: .active, reminder: "Remind 1 week", foundIn: found)
            == "From email · 20 Jul · Remind 1 week")
        #expect(P.drawerSummary("Trial · Remind 1 week", status: .trial, reminder: "Remind 1 week", foundIn: found)
            == "From email · 20 Jul · Trial · Remind 1 week")
        #expect(P.drawerSummary("Cancelled", status: .cancelled, reminder: nil, foundIn: found)
            == "From email · 20 Jul · Cancelled")
    }

    @Test func theFooterSaysHowManyMessagesWereNotRead() {
        #expect(P.footer(.init(state: .scanning, skipped: 2)) == "Keeps reading if you leave · 2 not read")
        #expect(P.footer(.init(state: .scanning, skipped: 1, skippedAccounts: 1))
            == "Keeps reading if you leave · 1 not read · 1 account skipped")
        #expect(P.footer(.init(state: .finished, checked: 141, inferred: 23, skipped: 3, elapsed: 742, skippedAccounts: 2))
            == "141 messages read on this Mac in 12 min · 23 matched · 3 not read · 2 accounts skipped")
        #expect(P.footer(.init(state: .incomplete, skipped: 4)) == "No messages read · 4 not read")
        // None skipped: nothing added.
        #expect(P.footer(.init(state: .finished, checked: 141, elapsed: 742)) == "141 messages read on this Mac in 12 min")
    }

    @Test func foundInBelongsToTheSheetImportOpened() throws {
        let sheet = UUID()
        let found = try #require(P.foundIn([Self.mail(T.date(2026, 7, 20), id: "a@mail.example")], check: [],
                                           now: Self.now, locale: Self.locale))
        let kept = P.SheetFoundIn(sheetID: sheet, foundIn: found)
        // Only that sheet shows it: a manual Add or an edit opens another sheet.
        #expect(P.foundIn(kept, forSheet: sheet) == found)
        #expect(P.foundIn(kept, forSheet: UUID()) == nil)
        #expect(P.foundIn(nil, forSheet: sheet) == nil)
        // Cleared once the sheet closes or another takes its place.
        #expect(P.kept(kept, openSheet: sheet) == kept)
        #expect(P.kept(kept, openSheet: nil) == nil)
        #expect(P.kept(kept, openSheet: UUID()) == nil)
    }
}
