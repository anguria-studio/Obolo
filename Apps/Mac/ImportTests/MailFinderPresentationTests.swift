import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// The Import screen's texts and decisions, from synthetic candidates.
@Suite struct MailFinderPresentationTests {
    typealias P = MailFinderPresentation
    static let locale = Locale(identifier: "en_GB")

    static var calendar: Calendar { P.calendar }
    /// 3 Dec 2026, midday GMT.
    static let now = date(2026, 12, 3, hour: 12)

    static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    static let merchant = MerchantIdentity(name: "Tinfoil Radio", key: "tinfoil radio", domain: "tinfoil.example")

    static func mail(_ date: Date, _ kind: MailEvidence.Kind, amount: Decimal? = nil, next: Date? = nil, ends: Date? = nil,
                     inferred: Bool = false, intro: Bool = false, id: String = UUID().uuidString) -> MailEvidence {
        MailEvidence(messageID: id, date: date, channel: .direct, merchant: merchant, kind: kind,
                     certainty: inferred ? .inferred : .stated, amount: amount, isIntroductoryAmount: intro,
                     currency: amount == nil ? nil : "EUR", nextChargeDate: next, accessEnds: ends,
                     excerpt: "Thanks for your payment", subject: "Your receipt", sender: "billing@tinfoil.example")
    }

    static func candidate(id: String = "tinfoil", merchant: MerchantIdentity = merchant, product: String? = nil,
                          status: SubscriptionCandidate.Status = .active, confidence: SubscriptionCandidate.Confidence = .confirmed,
                          price: Decimal? = Decimal(string: "11.99"), cycle: BillingCycle? = .monthly, varies: Bool = false,
                          last: Date? = date(2026, 11, 14), next: Date? = date(2026, 12, 14), ends: Date? = nil,
                          evidence: [MailEvidence]? = nil) -> SubscriptionCandidate {
        SubscriptionCandidate(
            id: id, merchant: merchant, product: product, status: status, confidence: confidence,
            price: price, currency: price == nil ? nil : "EUR", cycle: cycle, priceVaries: varies,
            lastCharge: last, nextCharge: next, accessEnds: ends, basis: "Synthetic basis.",
            evidence: evidence ?? [mail(date(2026, 11, 14), .charge, amount: price)]
        )
    }

    // MARK: Label line

    @Test func labelLineStatesStatusAndNextDate() {
        #expect(P.labelLine(Self.candidate(), now: Self.now, locale: Self.locale) == .init(info: "Next 14 Dec", warning: nil))
        let nextYear = Self.candidate(next: Self.date(2027, 3, 3))
        #expect(P.labelLine(nextYear, now: Self.now, locale: Self.locale).info == "Next 3 Mar 2027")
        let trial = Self.candidate(status: .trial, confidence: .likely, next: Self.date(2026, 12, 18))
        #expect(P.labelLine(trial, now: Self.now, locale: Self.locale).info == "Trial · ends 18 Dec")
        let cancelled = Self.candidate(status: .cancelledWithAccess, confidence: .likely, next: nil, ends: Self.date(2027, 7, 19))
        #expect(P.labelLine(cancelled, now: Self.now, locale: Self.locale).info == "Cancelled · access until 19 Jul 2027")
        let problem = Self.candidate(status: .paymentProblem, next: nil)
        #expect(P.labelLine(problem, now: Self.now, locale: Self.locale).info == "Payment problem")
    }

    @Test func labelLineNamesAnUnnamedIntermediary() {
        let unnamed = MerchantIdentity(name: "PayPal", key: "via:paypal|sketch", domain: nil)
        let line = P.labelLine(Self.candidate(merchant: unnamed, product: "Sketchbook Pro"), now: Self.now, locale: Self.locale)
        #expect(line.info == "Paid via PayPal · Next 14 Dec")
    }

    @Test func labelLineWarnsWhatNeedsChecking() {
        #expect(P.warning(Self.candidate(confidence: .review, price: nil)) == "No price found")
        #expect(P.warning(Self.candidate(confidence: .review, cycle: nil)) == "Choose how often")
        #expect(P.warning(Self.candidate(confidence: .review, varies: true)) == "Price varies")
        #expect(P.warning(Self.candidate(confidence: .review)) == "Check the price")
        #expect(P.warning(Self.candidate()) == nil)
        let line = P.labelLine(Self.candidate(confidence: .review, price: nil), now: Self.now, locale: Self.locale)
        #expect(line.accessibility == "Next 14 Dec, No price found")
    }

    // MARK: Price

    @Test func priceShowsAmountCycleAndFlag() {
        let plain = P.price(Self.candidate(), locale: Self.locale)
        #expect(plain.amount == "€11.99")
        #expect(plain.suffix == "/ mo")
        #expect(!plain.flagged)
        #expect(P.price(Self.candidate(cycle: .yearly), locale: Self.locale).suffix == "/ yr")
        #expect(P.price(Self.candidate(varies: true), locale: Self.locale).flagged)
        #expect(P.price(Self.candidate(confidence: .review), locale: Self.locale).flagged)
        let none = P.price(Self.candidate(price: nil), locale: Self.locale)
        #expect(none.amount == "–")
        #expect(!none.flagged)
        #expect(P.price(Self.candidate(cycle: nil), locale: Self.locale).suffix.isEmpty)
    }

    @Test func titleKeepsADifferentProduct() {
        let title = P.title(Self.candidate(product: "Premium"))
        #expect(title.name == "Tinfoil Radio")
        #expect(title.product == "Premium")
        #expect(P.title(Self.candidate(product: "tinfoil radio")).product == nil)
    }

    // MARK: Adding through the main window's dialog

    @Test func everyRowHasOneAddWhateverItsConfidence() {
        #expect(P.action(isAdded: false) == .add)
        #expect(P.action(isAdded: true) == .added)
    }

    // MARK: The Add sheet

    @Test func aSavedSheetLinksTheRowItStored() {
        let sheet = UUID(), stored = UUID()
        let pending = P.PendingAdd(candidateID: "tinfoil", sheetID: sheet)
        #expect(P.outcome(of: pending, savedBy: sheet, saved: stored) == .added(candidateID: "tinfoil", subscription: stored))
    }

    @Test func anotherSheetsSaveIsNotLinked() {
        let sheet = UUID(), other = UUID(), stored = UUID()
        let pending = P.PendingAdd(candidateID: "tinfoil", sheetID: sheet)
        // New subscription opened from Add ▾ or ⌘N while nothing from Import is pending.
        #expect(P.outcome(of: nil, savedBy: other, saved: stored) == .unrelated)
        // A different sheet than the one Add opened.
        #expect(P.outcome(of: pending, savedBy: other, saved: stored) == .unrelated)
    }

    @Test func aSheetClosedWithoutSavingIsCancelled() {
        let sheet = UUID()
        let pending = P.PendingAdd(candidateID: "tinfoil", sheetID: sheet)
        // Still open: nothing is decided yet.
        #expect(P.outcome(of: pending, openSheet: sheet) == .unrelated)
        // Closed (Cancel, Esc), or replaced by another sheet.
        #expect(P.outcome(of: pending, openSheet: nil) == .cancelled)
        #expect(P.outcome(of: pending, openSheet: UUID()) == .cancelled)
        #expect(P.outcome(of: nil, openSheet: nil) == .unrelated)
    }

    // MARK: Route

    @Test func importOpensTheStartScreenOnlyWithNothingInMemory() {
        #expect(P.screen(.connect) == .start)
        #expect(P.screen(.connecting) == .start)
        for phase in [MailFinder.Phase.scanning, .finished, .stopped, .incomplete] {
            #expect(P.screen(phase) == .results)
        }
    }

    @Test func rowsLeftToCheckSkipAddedOnes() {
        let flagged = Self.candidate(id: "a", confidence: .review)
        let clean = Self.candidate(id: "b")
        let addedFlagged = Self.candidate(id: "c", price: nil)
        #expect(P.toCheck([flagged, clean, addedFlagged]) { $0.id == "c" } == 1)
        #expect(P.toCheck([flagged, clean, addedFlagged]) { _ in false } == 2)
    }

    @Test func aDeletedRowOpensTheSuggestionAgain() {
        let stored = Subscription(name: "Tinfoil Radio", categoryID: UUID(), price: 11.99, currency: "EUR", cycle: .monthly)
        let added = ["tinfoil": stored.id]
        #expect(P.addedSubscription(for: Self.candidate(), added: added, library: [stored]) == stored.id)
        // Deleted in the main window.
        #expect(P.addedSubscription(for: Self.candidate(), added: added, library: []) == nil)
        #expect(P.addedSubscription(for: Self.candidate(id: "tinfoil-2"), added: added, library: []) == nil)
        #expect(P.groups([Self.candidate()], library: [], addedHere: Set(added.values)).main.map(\.id) == ["tinfoil"])
    }

    // MARK: Paying since

    static func billingDay(_ year: Int, _ month: Int, _ day: Int) -> BillingDay {
        BillingDay(date(year, month, day), calendar: calendar)
    }

    @Test func payingSinceNeedsAFirstCharge() {
        #expect(P.payingSince(firstCharge: nil, anchor: Self.billingDay(2025, 11, 30), locale: Self.locale) == nil)
        #expect(P.payingSince(Self.candidate(), locale: Self.locale) == nil)
    }

    @Test func payingSinceAloneWithoutAnAnchorOrOnTheSameDay() {
        let first = Self.date(2025, 11, 3)
        #expect(P.payingSince(firstCharge: first, anchor: nil, locale: Self.locale) == "Paying since 3 Nov 2025")
        #expect(P.payingSince(firstCharge: first, anchor: Self.billingDay(2025, 11, 3), locale: Self.locale) == "Paying since 3 Nov 2025")
        // A single payment in the month of the first evidence: no special case.
        var single = Self.candidate(evidence: [Self.mail(first, .charge, amount: 5)])
        single.firstCharge = first
        #expect(P.payingSince(single, locale: Self.locale)?.hasPrefix("Paying since 3 Nov 2025") == true)
    }

    @Test func payingSinceNamesAMovedBillingDay() {
        #expect(P.payingSince(firstCharge: Self.date(2025, 11, 3), anchor: Self.billingDay(2025, 11, 30), locale: Self.locale)
                == "Paying since 3 Nov 2025 · billed on the current day since 30 Nov 2025")
    }

    // MARK: Logos

    static func dismissed(_ merchant: MerchantIdentity, _ reason: DismissedMerchant.Reason = .oneOff) -> DismissedMerchant {
        DismissedMerchant(merchant: merchant, reason: reason, basis: "Synthetic.", evidence: [mail(date(2026, 10, 1), .charge, amount: 5)])
    }

    @Test func logoRequestsAreRealMerchantSitesOnce() {
        let unnamed = MerchantIdentity(name: "PayPal", key: "via:paypal|sketch", domain: "paypal.example")
        let noSite = MerchantIdentity(name: "Paper Lantern", key: "paper lantern", domain: nil)
        let www = MerchantIdentity(name: "Tinfoil Radio", key: "tinfoil radio", domain: "https://www.Tinfoil.example/account")
        let other = MerchantIdentity(name: "Moss Cloud", key: "moss cloud", domain: "moss.example")
        let candidates = [
            Self.candidate(id: "a"), Self.candidate(id: "b", merchant: www), Self.candidate(id: "c", merchant: unnamed, product: "Sketch"),
            Self.candidate(id: "d", merchant: noSite), Self.candidate(id: "e", merchant: other)
        ]
        #expect(P.logoRequests(suggestions: candidates, dismissed: []) == .init(first: ["tinfoil.example", "moss.example"]))
        #expect(P.logoRequests(suggestions: candidates, dismissed: [], done: ["tinfoil.example"]).first == ["moss.example"])
        #expect(P.logoDomain(unnamed) == nil)
        #expect(P.logoRequests(suggestions: [], dismissed: [Self.dismissed(unnamed)]).isEmpty)
    }

    @Test func dismissedMerchantsAreFetchedAfterSuggestionsAndOnce() {
        let bakery = MerchantIdentity(name: "Crumb Corner", key: "crumb corner", domain: "crumb.example")
        let shared = MerchantIdentity(name: "Moss Cloud", key: "moss cloud", domain: "moss.example")
        let requests = P.logoRequests(suggestions: [Self.candidate(), Self.candidate(id: "m", merchant: shared)],
                                      dismissed: [Self.dismissed(bakery), Self.dismissed(shared, .usage)])
        #expect(requests.first == ["tinfoil.example", "moss.example"])
        #expect(requests.later == ["crumb.example"])
    }

    @Test func aDomainThatAppearsLaterIsPickedUp() {
        // First pass: the merchant has no website yet; its logo is not asked for.
        let early = MerchantIdentity(name: "Fern Post", key: "fern post", domain: nil)
        let first = P.logoRequests(suggestions: [Self.candidate()], dismissed: [Self.dismissed(early)])
        #expect(first == .init(first: ["tinfoil.example"]))
        // More mail gives it one while the first fetch is in flight.
        let later = MerchantIdentity(name: "Fern Post", key: "fern post", domain: "fernpost.example")
        let second = P.logoRequests(suggestions: [Self.candidate()], dismissed: [Self.dismissed(later)], done: ["tinfoil.example"])
        #expect(second == .init(later: ["fernpost.example"]))
        // Promoted to a suggestion: it moves to the first queue.
        let promoted = P.logoRequests(suggestions: [Self.candidate(), Self.candidate(id: "f", merchant: later)], dismissed: [],
                                      done: ["tinfoil.example"])
        #expect(promoted == .init(first: ["fernpost.example"]))
    }

    // MARK: Grouping

    @Test func libraryMatchesMoveOutOfTheMainList() {
        let existing = Subscription(name: "Tinfoil Radio", categoryID: UUID(), price: 11.99, currency: "EUR", cycle: .monthly)
        let other = Self.candidate(id: "other", merchant: MerchantIdentity(name: "Paper Lantern", key: "paper lantern", domain: nil))
        let groups = P.groups([Self.candidate(), other], library: [existing], addedHere: [])
        #expect(groups.main.map(\.id) == ["other"])
        #expect(groups.inLibrary.map(\.id) == ["tinfoil"])
        #expect(groups.inLibrary.first?.matches.map(\.id) == [existing.id])
    }

    @Test func rowsAddedHereStayAddedThroughANewCandidateID() {
        let stored = Subscription(name: "Tinfoil Radio", categoryID: UUID(), price: 11.99, currency: "EUR", cycle: .monthly)
        let added = ["tinfoil": stored.id]
        let groups = P.groups([Self.candidate()], library: [stored], addedHere: Set(added.values))
        #expect(groups.main.map(\.id) == ["tinfoil"])
        #expect(groups.inLibrary.isEmpty)
        // The scan renamed the candidate after more mail was read.
        let renamed = Self.candidate(id: "tinfoil-2")
        #expect(P.addedSubscription(for: renamed, added: added, library: [stored]) == stored.id)
        #expect(P.addedSubscription(for: renamed, added: [:], library: [stored]) == nil)
    }

    // MARK: Opened row

    @Test func monthStripMarksMonthsWithAPayment() {
        let evidence = [
            Self.mail(Self.date(2026, 11, 14), .charge, amount: 5),
            Self.mail(Self.date(2026, 11, 2), .charge, amount: 5, inferred: true),
            Self.mail(Self.date(2025, 1, 10), .charge, amount: 5),
            Self.mail(Self.date(2026, 6, 1), .priceChange, amount: 6),
            Self.mail(Self.date(2024, 11, 30), .charge, amount: 5)
        ]
        let strip = P.monthStrip(evidence, now: Self.now, locale: Self.locale)
        #expect(strip.paid.count == 24)
        #expect(strip.paid.last == false)
        #expect(strip.paid[22])
        #expect(strip.paid[0])
        #expect(strip.paid.filter { $0 }.count == 2)
        #expect(strip.range == "Jan 2025 – Dec 2026")
        #expect(strip.accessibility == "Payments in 2 months of the last 24")
    }

    @Test func mailLinesAreNewestFirstWithWhatTheyTell() {
        let evidence = [
            Self.mail(Self.date(2026, 10, 14), .charge, amount: 2, intro: true, id: "a"),
            Self.mail(Self.date(2026, 11, 14), .charge, amount: Decimal(string: "11.99"), next: Self.date(2026, 12, 14), inferred: true, id: "b"),
            Self.mail(Self.date(2026, 9, 1), .priceChange, id: "c")
        ]
        let lines = P.mailLines(evidence, now: Self.now, locale: Self.locale)
        #expect(lines.map(\.date) == ["14 Nov", "14 Oct", "1 Sept"] || lines.map(\.date) == ["14 Nov", "14 Oct", "1 Sep"])
        #expect(lines[0].inferred)
        #expect(lines[0].amount == "€11.99")
        #expect(lines[0].details.contains("Next charge 14 Dec 2026"))
        #expect(lines[0].details.contains("Not opened · matched to similar emails from this sender"))
        #expect(lines[1].details.contains("Introductory price"))
        #expect(lines[2].notable)
        #expect(lines[2].amount == nil)
        #expect(P.moreMails(4) == nil)
        #expect(P.moreMails(5) == "Show 1 more")
        #expect(P.moreMails(19) == "Show 15 more")
    }

    @Test func showMoreDescribesTheHiddenRowsRatherThanCountingTheirFiles() {
        let payments = (1...6).map { day in
            var item = Self.mail(Self.date(2026, 11, day), .charge, amount: 12, id: "file:history#\(day)")
            item.file = FileSource(name: "history.png", kind: .image, row: day)
            return item
        }
        let lines = P.mailLines(payments, now: Self.now)
        #expect(P.moreEvidence(Array(lines.prefix(4))) == nil)
        let one = P.moreEvidence(Array(lines.prefix(5)))
        #expect(one?.title == "Show 1 more")
        #expect(one?.accessibilityLabel == "Show 1 more payment")
        #expect(P.moreEvidence(lines)?.accessibilityLabel == "Show 2 more payments")

        let refund = Self.mail(Self.date(2026, 10, 1), .refund)
        let mixed = P.mailLines([refund] + payments.prefix(5), now: Self.now)
        #expect(P.moreEvidence(mixed)?.accessibilityLabel == "Show 2 more entries")
    }

    @Test func kindNamesTheChannel() {
        var item = Self.mail(Self.now, .charge)
        #expect(P.kind(item) == "Payment")
        item = MailEvidence(messageID: "x", date: Self.now, channel: .googlePlay, merchant: Self.merchant, kind: .refund)
        #expect(P.kind(item) == "Refund · via Google Play")
    }

    // MARK: Scan state

    @Test func progressTicksNeedAPlan() {
        #expect(P.litTicks(.init(state: .scanning, total: 300, checked: 10, planned: 0)) == nil)
        #expect(P.litTicks(.init(state: .scanning, total: 300, checked: 87, planned: 141)) == 37)
        #expect(P.litTicks(.init(state: .scanning, total: 300, checked: 200, planned: 141)) == 60)
        #expect(P.litTicks(.init(state: .finished, checked: 141, planned: 141)) == nil)
    }

    @Test func statusLineFollowsTheState() {
        #expect(P.status(.init(state: .scanning), found: 0, toCheck: 0, added: 0) == "Searching your email")
        #expect(P.status(.init(state: .scanning, total: 412), found: 2, toCheck: 0, added: 0) == "Searching · 412 billing emails · 2 found")
        #expect(P.status(.init(state: .scanning, total: 1), found: 0, toCheck: 0, added: 0) == "Searching · 1 billing email · 0 found")
        #expect(P.status(.init(state: .finished), found: 6, toCheck: 2, added: 1) == "6 found · 2 to check · 1 added")
        #expect(P.status(.init(state: .stopped), found: 1, toCheck: 0, added: 0) == "Stopped · 1 found · 0 to check · 0 added")
        #expect(P.status(.init(state: .incomplete), found: 1, toCheck: 0, added: 0).hasPrefix("Incomplete · "))
    }

    @Test func statusLineSaysTheStepBeforeTheMessageCountIsKnown() {
        #expect(P.status(.init(state: .scanning, total: 412, step: .headers(done: 87, of: 412)), found: 0, toCheck: 0, added: 0)
                == "Sorting · 87 of 412 emails · 0 found")
        #expect(P.status(.init(state: .scanning, total: 412, step: .reading), found: 0, toCheck: 0, added: 0) == "Reading · 0 found")
        #expect(P.status(.init(state: .scanning, total: 412, checked: 87, planned: 141, step: .reading), found: 2, toCheck: 1, added: 0)
                == "Reading · 87 of 141 emails · 2 found")
        // A plan the reads outgrew never reads "150 of 141".
        #expect(P.status(.init(state: .scanning, checked: 150, planned: 141, step: .reading), found: 2, toCheck: 0, added: 0)
                == "Reading · 141 of 141 emails · 2 found")
        #expect(P.status(.init(state: .scanning, checked: 141, planned: 141, step: .lookingBack(3)), found: 5, toCheck: 0, added: 0)
                == "Looking further back · 5 found")
        #expect(P.status(.init(state: .scanning, checked: 141, planned: 141, step: .completing), found: 5, toCheck: 0, added: 0)
                == "Completing payment history · 5 found")
        #expect(P.sourceDetail(accounts: 1) == "· 1 account")
        #expect(P.sourceDetail(accounts: 3) == "· 3 accounts")
    }

    @Test func interruptedScansSayWhatIsMissing() throws {
        #expect(P.interruption(.init(state: .finished)) == nil)
        #expect(P.interruption(.init(state: .scanning)) == nil)
        let stopped = try #require(P.interruption(.init(state: .stopped, total: 412, checked: 64, remainingSeries: 7)))
        #expect(stopped.title == "Scan stopped")
        #expect(stopped.lines.contains("412 billing matches · 64 emails read on this Mac"))
        #expect(stopped.lines.contains("7 series of emails not checked. The least likely subscriptions are checked last."))
        let one = try #require(P.interruption(.init(state: .stopped, total: 1, checked: 1, remainingSeries: 1)))
        #expect(one.lines.contains("1 billing match · 1 email read on this Mac"))
        #expect(one.lines.contains("1 series of emails not checked. The least likely subscriptions are checked last."))
        #expect(P.interruption(.init(state: .incomplete))?.title == "Scan incomplete")
        #expect(stopped.lines.first == "The suggestions below come from the emails read before you stopped.")
        // Stopped before any email was read, over suggestions from files read earlier: the
        // notice never says they come from emails.
        let early = try #require(P.interruption(.init(state: .stopped, total: 187, checked: 0, files: 1)))
        #expect(early.lines == ["No email was read before you stopped. The suggestions below come from your files.",
                                "187 billing matches · none read · 1 file read"])
        let nothing = try #require(P.interruption(.init(state: .incomplete, total: 187, checked: 0)))
        #expect(nothing.lines == ["No email was read before the error.", "187 billing matches · none read"])
        let both = try #require(P.interruption(.init(state: .stopped, total: 187, checked: 12, files: 2)))
        #expect(both.lines == ["The suggestions below come from the emails read before you stopped, and from your files.",
                               "187 billing matches · 12 emails read on this Mac · 2 files read"])
        // A read of files alone never talks about emails.
        let files = try #require(P.interruption(.init(state: .incomplete, files: 2, mail: false)))
        #expect(files.title == "Reading incomplete")
        #expect(files.lines == ["The suggestions below come from the files read before the error.", "2 files read on this Mac"])
        #expect(P.emptyList(finished: false, mail: true) == "No suggestions from the emails read.")
        #expect(P.emptyList(finished: false, mail: false) == "No suggestions from the files read.")
    }

    @Test func footerKeepsTheElapsedTotal() {
        #expect(P.footer(.init(state: .scanning)) == "Keeps reading until you quit Obolo")
        #expect(P.footer(.init(state: .scanning, modelAvailable: false)) == "Keeps reading until you quit Obolo")
        #expect(P.footer(.init(state: .scanning, skipped: 2)) == "Keeps reading until you quit Obolo · 2 not read")
        #expect(P.footer(.init(state: .finished, checked: 141, elapsed: 742)) == "141 emails · 12 min")
        #expect(P.footer(.init(state: .stopped, checked: 1, inferred: 3, elapsed: 40)) == "1 email · 40 s")
        #expect(P.footer(.init(state: .incomplete)) == "No emails read")
        // An account whose folders Mail could not list is said on the source row, not here.
        #expect(P.footer(.init(state: .scanning, skippedAccounts: 1)) == "Keeps reading until you quit Obolo")
        #expect(P.mailSourceDescription == "Every email account you add, all received mail of the last 2 years, read-only over IMAP: Obolo can’t send, delete, move or mark anything as read.")
        #expect(P.clock(247) == "4:07")
        #expect(P.clock(0) == "0:00")
        #expect(P.duration(3_900) == "1 h 5 min")
        #expect(P.duration(7_200) == "2 h")
    }
}
